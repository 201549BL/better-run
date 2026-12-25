import CryptoKit
import Foundation

/// The runner's atproto sign-in. The tokens and DPoP key stay on this device. Better Run's server
/// only signs the client assertions that sign-in and each refresh need.
/// https://atproto.com/specs/oauth
public actor AtprotoSession {
    /// Opens the authorization page and returns the callback the host redirects to.
    public typealias Browser = @Sendable (_ page: URL, _ callback: URL) async throws -> URL

    private struct Client: Decodable {
        let client_id: String
        let redirect_uris: [URL]
        let scope: String
    }

    private struct Tokens: Decodable {
        let access_token: String
        let token_type: String
        let refresh_token: String
        let expires_in: Int
        let scope: String
        let sub: String
    }

    private struct State: Codable {
        let did: String
        let pds: URL
        let issuer: String
        let tokenEndpoint: URL
        let revocationEndpoint: URL?
        let clientID: String
        let key: DPoPKey.Stored
        var accessToken: String
        var refreshToken: String
        var expiresAt: Date
    }

    private let origin: URL
    private let store: any AtprotoSessionStore
    private let transport: any AtprotoTransport
    private let identity: AtprotoIdentity
    private let makeKey: @Sendable () throws -> DPoPKey
    private var state: State?
    private var loaded = false
    private var nonces: [String: String] = [:]
    private var refreshing: Task<State, any Error>?

    /// `origin` is the Better Run server that signs client assertions.
    public init(origin: URL, store: any AtprotoSessionStore, transport: any AtprotoTransport = URLSessionAtprotoTransport(),
                makeKey: @escaping @Sendable () throws -> DPoPKey = { try DPoPKey.make() }) {
        self.makeKey = makeKey
        self.origin = origin
        self.store = store
        self.transport = transport
        identity = AtprotoIdentity(transport: transport)
    }

    /// The public HTTPS origin in a build setting, or nil if it can't be a client's address.
    public static func origin(_ value: String) -> URL? { AtprotoIdentity.publicOrigin(value) }

    /// The signed-in account's DID.
    public func account() throws -> String? { try current()?.did }

    /// Better Run's OAuth client ID, which records name as their author.
    public func clientID() throws -> String {
        guard let state = try current() else { throw AtprotoError.signedOut }
        return state.clientID
    }

    // ── Sign in and out ──

    @discardableResult
    public func signIn(handle: String, browser: Browser) async throws -> String {
        let account = try await identity.account(handle: handle)
        let server = try await identity.authorizationServer(pds: account.pds)
        let client = try await client()
        guard let callback = client.redirect_uris.first else { throw AtprotoError.invalidResponse }
        let key = try makeKey()
        let verifier = randomToken()
        let nonce = randomToken()

        struct Pushed: Decodable { let request_uri: String }
        let pushed = try await post(server.pushed_authorization_request_endpoint, issuer: server.issuer, key: key, form: [
            "response_type": "code",
            "redirect_uri": callback.absoluteString,
            "scope": client.scope,
            "state": nonce,
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL,
            "code_challenge_method": "S256",
            "login_hint": account.did,
        ]).decoded(as: Pushed.self)

        guard var page = URLComponents(url: server.authorization_endpoint, resolvingAgainstBaseURL: false) else { throw AtprotoError.invalidResponse }
        page.queryItems = (page.queryItems ?? []) + [
            URLQueryItem(name: "client_id", value: client.client_id), URLQueryItem(name: "request_uri", value: pushed.request_uri),
        ]
        guard let url = page.url else { throw AtprotoError.invalidResponse }
        let code = try Self.code(from: try await browser(url, callback), callback: callback, state: nonce, issuer: server.issuer)

        let tokens = try await tokens(server.token_endpoint, issuer: server.issuer, key: key, form: [
            "grant_type": "authorization_code",
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": callback.absoluteString,
        ])
        // The issuer was found through this account's own DID, so it may speak for this account only.
        guard tokens.sub == account.did, tokens.scope.split(separator: " ").contains("atproto") else { throw AtprotoError.denied }

        refreshing?.cancel()
        refreshing = nil
        try save(State(
            did: account.did, pds: account.pds, issuer: server.issuer, tokenEndpoint: server.token_endpoint,
            revocationEndpoint: server.revocation_endpoint, clientID: client.client_id, key: key.stored,
            accessToken: tokens.access_token, refreshToken: tokens.refresh_token, expiresAt: Self.expiry(tokens)
        ))
        return account.did
    }

    /// Forgets the session on this device, then asks the host to end it.
    public func signOut() async throws {
        guard let state = try current() else { return }
        refreshing?.cancel()
        refreshing = nil
        try save(nil)
        // This device has already forgotten the session. If the host can't be asked, its copy ends by itself.
        guard let endpoint = state.revocationEndpoint, let key = try? DPoPKey(state.key) else { return }
        _ = try? await post(endpoint, issuer: state.issuer, key: key, form: ["token": state.refreshToken, "token_type_hint": "refresh_token"])
    }

    private static func code(from url: URL, callback: URL, state: String, issuer: String) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == callback.scheme, parts.host == callback.host, parts.path == callback.path else { throw AtprotoError.denied }
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard query["state"] == state, query["iss"] == issuer, query["error"] == nil,
              let code = query["code"], !code.isEmpty else { throw AtprotoError.denied }
        return code
    }

    // ── Calls to the runner's PDS ──

    public enum Body: Sendable {
        case json(JSONValue)
        case file(URL, type: String)
    }

    /// Calls an XRPC method as `account`, refreshing the session when it has expired. Throws `signedOut` when
    /// that account isn't signed in any more, so work that began before a switch can't touch the next account.
    public func call(_ method: String, as account: String, query: [String: String] = [:], body: Body? = nil,
                     maximumBytes: Int = 8 * 1024 * 1024) async throws -> AtprotoResponse {
        var state = try await fresh()
        guard state.did == account else { throw AtprotoError.signedOut }
        var response = try await send(method, query: query, body: body, maximumBytes: maximumBytes, state: state)
        if response.status == 401 {
            state = try await refresh(replacing: state.accessToken)
            guard state.did == account else { throw AtprotoError.signedOut }
            response = try await send(method, query: query, body: body, maximumBytes: maximumBytes, state: state)
        }
        return try Self.checked(response)
    }

    /// Reads something the runner's host shows to anyone. The session isn't used, so its scope doesn't matter.
    public func publicCall(_ method: String, query: [String: String], maximumBytes: Int = 8 * 1024 * 1024) async throws -> AtprotoResponse {
        guard let state = try current() else { throw AtprotoError.signedOut }
        guard var parts = URLComponents(url: state.pds, resolvingAgainstBaseURL: false) else { throw AtprotoError.invalidResponse }
        parts.path = "/xrpc/\(method)"
        parts.percentEncodedQuery = Self.formEncoded(query)
        guard let url = parts.url else { throw AtprotoError.invalidResponse }
        return try Self.checked(await transport.send(URLRequest(url: url), upload: nil, maximumBytes: maximumBytes))
    }

    /// A 401 that gets here refuses the call, not the session: the host was just asked with a new token, or
    /// with none. `signedOut` always means that this device has no session left.
    private static func checked(_ response: AtprotoResponse) throws -> AtprotoResponse {
        switch response.status {
        case 200..<300: return response
        case 501: throw AtprotoError.unsupported
        case 408, 429, 500...: throw AtprotoError.unavailable
        default:
            struct Failure: Decodable { let error: String? }
            throw AtprotoError.rejected(status: response.status, name: try? response.decoded(as: Failure.self).error)
        }
    }

    private func send(_ method: String, query: [String: String], body: Body?, maximumBytes: Int, state: State) async throws -> AtprotoResponse {
        guard var parts = URLComponents(url: state.pds, resolvingAgainstBaseURL: false) else { throw AtprotoError.invalidResponse }
        parts.path = "/xrpc/\(method)"
        parts.percentEncodedQuery = query.isEmpty ? nil : Self.formEncoded(query)
        guard let url = parts.url else { throw AtprotoError.invalidResponse }
        let key = try DPoPKey(state.key)
        var request = URLRequest(url: url)
        var upload: URL?
        switch body {
        case nil: break
        case .json(let value):
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(value)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .file(let file, let type):
            request.httpMethod = "POST"
            request.setValue(type, forHTTPHeaderField: "Content-Type")
            upload = file
        }
        request.setValue("DPoP \(state.accessToken)", forHTTPHeaderField: "Authorization")
        return try await sendProved(request, upload: upload, maximumBytes: maximumBytes, key: key, accessToken: state.accessToken) {
            $0.status == 401 && $0.headers["www-authenticate"]?.contains("use_dpop_nonce") == true
        }
    }

    // ── Refresh ──

    private func fresh() async throws -> State {
        guard let state = try current() else { throw AtprotoError.signedOut }
        return state.expiresAt.timeIntervalSinceNow > 60 ? state : try await refresh(replacing: state.accessToken)
    }

    /// Renews the session now, whether or not it is about to expire.
    public func refresh() async throws {
        guard let state = try current() else { throw AtprotoError.signedOut }
        _ = try await refresh(replacing: state.accessToken)
    }

    /// Refresh tokens work once, so every caller shares one refresh. It runs in its own task because
    /// a cancelled caller must not lose the reply that carries the next token.
    private func refresh(replacing accessToken: String) async throws -> State {
        if let refreshing { return try await refreshing.value }
        guard let state = try current() else { throw AtprotoError.signedOut }
        guard state.accessToken == accessToken else { return state }
        let task = Task { try await renew(state) }
        refreshing = task
        defer { if refreshing == task { refreshing = nil } }
        return try await task.value
    }

    private func renew(_ old: State) async throws -> State {
        let tokens: Tokens
        do {
            tokens = try await self.tokens(old.tokenEndpoint, issuer: old.issuer, key: DPoPKey(old.key), form: [
                "grant_type": "refresh_token", "refresh_token": old.refreshToken,
            ])
        } catch AtprotoError.denied {
            if state?.refreshToken == old.refreshToken { try save(nil) }
            throw AtprotoError.signedOut
        }
        // The runner may have signed out or switched account while the request was in flight.
        guard state?.refreshToken == old.refreshToken else { throw AtprotoError.signedOut }
        guard tokens.sub == old.did else { throw AtprotoError.invalidResponse }
        var renewed = old
        renewed.accessToken = tokens.access_token
        renewed.refreshToken = tokens.refresh_token
        renewed.expiresAt = Self.expiry(tokens)
        try save(renewed)
        return renewed
    }

    // ── Authorization server requests ──

    private func client() async throws -> Client {
        let id = "\(origin.absoluteString)/oauth-client-metadata.json"
        guard let url = URL(string: id) else { throw AtprotoError.invalidResponse }
        let response = try await transport.send(URLRequest(url: url), upload: nil, maximumBytes: 64 * 1024)
        guard response.status == 200 else { throw AtprotoError.signInServerUnavailable }
        let client = try response.decoded(as: Client.self)
        guard client.client_id == id else { throw AtprotoError.invalidResponse }
        return client
    }

    private struct Assertion: Decodable { let client_id: String; let client_assertion: String }

    private func assertion(issuer: String, key: DPoPKey) async throws -> Assertion {
        let url = origin.appendingPathComponent("oauth/client-assertion")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["issuer": issuer])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(try key.proof(method: "POST", url: url, nonce: nil), forHTTPHeaderField: "DPoP")
        let response = try await transport.send(request, upload: nil, maximumBytes: 64 * 1024)
        // A refusal here is ours to fix. It must never look like the runner's session ended.
        guard response.status == 200 else { throw AtprotoError.signInServerUnavailable }
        return try response.decoded(as: Assertion.self)
    }

    private func post(_ endpoint: URL, issuer: String, key: DPoPKey, form: [String: String]) async throws -> AtprotoResponse {
        let assertion = try await assertion(issuer: issuer, key: key)
        var fields = form
        fields["client_id"] = assertion.client_id
        fields["client_assertion_type"] = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
        fields["client_assertion"] = assertion.client_assertion
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = Data(Self.formEncoded(fields).utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        struct Failure: Decodable { let error: String? }
        let response = try await sendProved(request, upload: nil, maximumBytes: 256 * 1024, key: key, accessToken: nil) {
            $0.status == 400 && (try? $0.decoded(as: Failure.self).error) == "use_dpop_nonce"
        }
        if (200..<300).contains(response.status) { return response }
        // Only the grant itself being refused ends a session. Anything else may pass.
        let error = try? response.decoded(as: Failure.self).error
        switch error {
        case "invalid_grant", "access_denied": throw AtprotoError.denied
        case "invalid_scope": throw AtprotoError.unsupported
        default: throw AtprotoError.unavailable
        }
    }

    private func tokens(_ endpoint: URL, issuer: String, key: DPoPKey, form: [String: String]) async throws -> Tokens {
        let tokens = try await post(endpoint, issuer: issuer, key: key, form: form).decoded(as: Tokens.self)
        guard tokens.token_type.lowercased() == "dpop" else { throw AtprotoError.invalidResponse }
        return tokens
    }

    /// Adds a DPoP proof, and sends once more when the server asks for its nonce.
    private func sendProved(_ original: URLRequest, upload: URL?, maximumBytes: Int, key: DPoPKey, accessToken: String?,
                            needsNonce: (AtprotoResponse) -> Bool) async throws -> AtprotoResponse {
        guard let url = original.url, let host = url.host() else { throw AtprotoError.invalidResponse }
        let server = "\(host):\(url.port ?? 443)"
        var request = original
        var response: AtprotoResponse
        var attempts = 0
        repeat {
            request.setValue(try key.proof(method: original.httpMethod ?? "GET", url: url, nonce: nonces[server], accessToken: accessToken),
                             forHTTPHeaderField: "DPoP")
            response = try await transport.send(request, upload: upload, maximumBytes: maximumBytes)
            if let nonce = response.headers["dpop-nonce"] { nonces[server] = nonce }
            attempts += 1
        } while attempts < 2 && needsNonce(response)
        return response
    }

    // ── State ──

    private func current() throws -> State? {
        if !loaded {
            state = try store.read().map { data in
                do { return try JSONDecoder().decode(State.self, from: data) } catch { throw AtprotoError.keychain }
            }
            loaded = true
        }
        return state
    }

    private func save(_ new: State?) throws {
        // Memory first: if the keychain fails, the new refresh token is still the only one that works.
        state = new
        loaded = true
        try store.write(new.map { try JSONEncoder().encode($0) })
    }

    private static func expiry(_ tokens: Tokens) -> Date { Date(timeIntervalSinceNow: Double(tokens.expires_in)) }

    static func formEncoded(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { name, value in
            [name, value].map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }.joined(separator: "=")
        }.joined(separator: "&")
    }
}
