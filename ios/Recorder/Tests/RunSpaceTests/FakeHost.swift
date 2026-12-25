import CryptoKit
import Foundation
@testable import Atproto
@testable import RunSpace

/// Better Run's server, the runner's authorization server and their PDS, in memory.
actor FakeHost: AtprotoTransport {
    static let did = "did:plc:abcdefghijklmnopqrstuvwx"
    static let origin = URL(string: "https://better-run.test")!
    static let issuer = "https://auth.host.test"

    var claimedHandle = "runner.host.test"
    var dnsStatus = 200
    var siteStatus = 404
    /// Whether the account's own document names a server for it.
    var hostsAccounts = true
    var subject = FakeHost.did
    var tokenError: String?
    var assertionStatus = 200
    var expiresIn = 3600
    /// Performs the call, then loses its reply.
    var loseReply: String?
    /// No request reaches the PDS.
    var isDown = false
    /// Refuses calls to a method with this status.
    var refusals: [String: Int] = [:]
    /// Keeps calls to this method waiting until `release`. A cancelled caller gives up at once,
    /// but the host still does the work, as a real one can.
    var held: String?
    private(set) var isHolding = false
    private var holds: [CheckedContinuation<Void, Never>] = []
    var corruptUploads = false
    var hasSpaces = true
    private(set) var refreshes = 0
    private(set) var spaces: Set<String> = []
    private(set) var records: [String: JSONValue] = [:]
    private(set) var calls: [String] = []
    private var files: [String: Data] = [:]
    /// The runner's public records, by key, and their files. Anyone can read these.
    var publicRecords: [String: JSONValue] = [:]
    private var publicFiles: [String: Data] = [:]
    var publicStatus = 200
    var pageSize = 100
    private var refreshToken = "refresh-0"
    private(set) var accessToken = "access-0"
    private(set) var pushed: [String: String] = [:]
    private var proofs: Set<String> = []

    func configure(_ change: @Sendable (isolated FakeHost) -> Void) { change(self) }
    /// Stores a file as an app would have, and returns the reference its record needs.
    func attach(_ data: Data, type: String, isPublic: Bool = false) -> JSONValue {
        let cid = PreparedRun.cid(data)
        if isPublic { publicFiles[cid] = data } else { files[cid] = data }
        return .object(["$type": .string("blob"), "ref": .object(["$link": .string(cid)]), "mimeType": .string(type), "size": .integer(data.count)])
    }
    func release() {
        held = nil
        isHolding = false
        for hold in holds { hold.resume() }
        holds = []
    }
    private func hold() async { await withCheckedContinuation { holds.append($0); isHolding = true } }
    func expireAccessToken() { accessToken = "replaced-by-host" }
    func loseSpaces() { spaces = []; records = [:]; files = [:] }
    func overwrite(_ collection: String, _ key: String, _ value: JSONValue) { records["\(collection)/\(key)"] = value }

    func send(_ request: URLRequest, upload: URL?, maximumBytes: Int) async throws -> AtprotoResponse {
        await Task.yield()
        guard let held, request.url!.path().hasSuffix(held) else { return try await answer(request, upload: upload) }
        let (replies, reply) = AsyncThrowingStream<AtprotoResponse, any Error>.makeStream()
        Task {
            await hold()
            do { reply.yield(try await answer(request, upload: upload)) } catch { reply.finish(throwing: error) }
        }
        for try await response in replies { return response }
        throw CancellationError()
    }

    private func answer(_ request: URLRequest, upload: URL?) async throws -> AtprotoResponse {
        let url = request.url!
        let path = url.path()
        if isDown, url.host() == "pds.host.test" { throw AtprotoError.unavailable }
        let response: AtprotoResponse
        switch (url.host()!, path) {
        case ("better-run.test", "/oauth-client-metadata.json"):
            response = json(["client_id": .string(url.absoluteString), "scope": .string("atproto space:test"),
                             "redirect_uris": .array([.string("https://better-run.test/oauth/callback")])])
        case ("better-run.test", "/oauth/client-assertion"):
            response = assertionStatus == 200
                ? json(["client_id": .string("https://better-run.test/oauth-client-metadata.json"), "client_assertion": .string("signed")])
                : AtprotoResponse(status: assertionStatus)
        case ("runner.host.test", "/.well-known/atproto-did"): response = AtprotoResponse(status: siteStatus)
        case ("cloudflare-dns.com", _):
            response = dnsStatus != 200 ? AtprotoResponse(status: dnsStatus) : json(["Answer": .array([.object(["type": .integer(16), "data": .string("\"did=\(Self.did)\"")])])])
        case ("plc.directory", _):
            response = json(["id": .string(Self.did), "alsoKnownAs": .array([.string("at://\(claimedHandle)")]), "service": .array(hostsAccounts ? [.object([
                "id": .string("#atproto_pds"), "type": .string("AtprotoPersonalDataServer"), "serviceEndpoint": .string("https://pds.host.test"),
            ])] : [])])
        case ("pds.host.test", "/.well-known/oauth-protected-resource"):
            response = json(["authorization_servers": .array([.string(Self.issuer)])])
        case ("auth.host.test", "/.well-known/oauth-authorization-server"):
            response = json(["issuer": .string(Self.issuer)].merging(
                ["authorization_endpoint": "authorize", "token_endpoint": "token", "pushed_authorization_request_endpoint": "par", "revocation_endpoint": "revoke"]
                    .mapValues { .string("\(Self.issuer)/\($0)") }) { first, _ in first })
        case ("auth.host.test", _): response = authorize(path, request)
        case ("pds.host.test", "/xrpc/com.atproto.repo.listRecords"), ("pds.host.test", "/xrpc/com.atproto.sync.getBlob"):
            guard request.value(forHTTPHeaderField: "Authorization") == nil else { return AtprotoResponse(status: 403) }
            guard publicStatus == 200 else { return AtprotoResponse(status: publicStatus) }
            let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            if path.hasSuffix("getBlob") {
                response = publicFiles[query["cid"]!].map { AtprotoResponse(status: 200, body: $0) } ?? failure("BlobNotFound")
            } else {
                response = page(publicRecords.sorted { $0.key > $1.key }, after: query["cursor"]) { key, value in
                    ["uri": .string("at://\(Self.did)/\(query["collection"]!)/\(key)"), "cid": .string("cid"), "value": value]
                }
            }
        case ("pds.host.test", _): response = try pds(String(path.dropFirst("/xrpc/".count)), request, upload)
        default: response = AtprotoResponse(status: 404)
        }
        if let loseReply, path.hasSuffix(loseReply) { self.loseReply = nil; throw AtprotoError.unavailable }
        return response
    }

    private func json(_ value: [String: JSONValue], status: Int = 200) -> AtprotoResponse {
        AtprotoResponse(status: status, body: try! JSONEncoder().encode(JSONValue.object(value)))
    }

    private func page(_ records: [(key: String, value: JSONValue)], after cursor: String?,
                      _ item: (String, JSONValue) -> [String: JSONValue]) -> AtprotoResponse {
        let left = records.filter { cursor == nil || $0.key < cursor! }, page = left.prefix(pageSize)
        var reply: [String: JSONValue] = ["records": .array(page.map { .object(item($0.key, $0.value)) })]
        if page.count < left.count { reply["cursor"] = .string(page.last!.key) }
        return json(reply)
    }

    private func failure(_ name: String, status: Int = 400) -> AtprotoResponse { json(["error": .string(name)], status: status) }

    /// Verifies the proof's signature and target, and that it is fresh. Returns the server nonce it used.
    private func provenNonce(_ request: URLRequest, accessToken: String?) -> String? {
        let parts = (request.value(forHTTPHeaderField: "DPoP") ?? "").split(separator: ".").map(String.init)
        guard parts.count == 3, let header = object(parts[0]), let claims = object(parts[1]), case .object(let jwk)? = header["jwk"],
              case .string(let x)? = jwk["x"], case .string(let y)? = jwk["y"], case .string(let id)? = claims["jti"],
              let key = try? P256.Signing.PublicKey(rawRepresentation: bytes(x) + bytes(y)),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: bytes(parts[2])),
              key.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)), proofs.insert(id).inserted else { return nil }
        var target = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        target.query = nil
        guard claims["htu"] == .string(target.string!), claims["htm"] == .string(request.httpMethod ?? "GET") else { return nil }
        if let accessToken, claims["ath"] != .string(Data(SHA256.hash(data: Data(accessToken.utf8))).base64URL) { return nil }
        guard case .string(let nonce)? = claims["nonce"] else { return "" }
        return nonce
    }

    private func object(_ part: String) -> [String: JSONValue]? { try? JSONDecoder().decode([String: JSONValue].self, from: bytes(part)) }

    private func bytes(_ value: String) -> Data {
        let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4)) ?? Data()
    }

    private func authorize(_ path: String, _ request: URLRequest) -> AtprotoResponse {
        guard let nonce = provenNonce(request, accessToken: nil) else { return failure("invalid_dpop_proof") }
        guard nonce == "auth-nonce" else {
            return AtprotoResponse(status: 400, headers: ["DPoP-Nonce": "auth-nonce"], body: failure("use_dpop_nonce").body)
        }
        var parts = URLComponents()
        parts.percentEncodedQuery = String(decoding: request.httpBody!, as: UTF8.self)
        let form = Dictionary(uniqueKeysWithValues: parts.queryItems!.map { ($0.name, $0.value!) })
        guard form["client_assertion"] == "signed" else { return failure("invalid_client", status: 401) }
        if path == "/par" { pushed = form; return json(["request_uri": .string("urn:request")], status: 201) }
        if path == "/revoke" { return AtprotoResponse(status: 200) }
        if let tokenError { return failure(tokenError) }
        if form["grant_type"] == "refresh_token" {
            // Each refresh token works once.
            guard form["refresh_token"] == refreshToken else { return failure("invalid_grant") }
            refreshes += 1
        } else {
            let challenge = Data(SHA256.hash(data: Data((form["code_verifier"] ?? "").utf8))).base64URL
            guard form["code"] == "code", challenge == pushed["code_challenge"] else { return failure("invalid_grant") }
        }
        refreshToken = "refresh-\(refreshes + 1)"
        accessToken = "access-\(refreshes + 1)"
        return json(["access_token": .string(accessToken), "refresh_token": .string(refreshToken), "token_type": .string("DPoP"),
                     "expires_in": .integer(expiresIn), "scope": .string("atproto space:test"), "sub": .string(subject)])
    }

    private func pds(_ method: String, _ request: URLRequest, _ upload: URL?) throws -> AtprotoResponse {
        let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
        guard authorization == "DPoP \(accessToken)" else {
            return AtprotoResponse(status: 401, headers: ["WWW-Authenticate": "DPoP error=\"invalid_token\""])
        }
        guard provenNonce(request, accessToken: accessToken) == "pds-nonce" else {
            return AtprotoResponse(status: 401, headers: ["WWW-Authenticate": "DPoP error=\"use_dpop_nonce\"", "DPoP-Nonce": "pds-nonce"])
        }
        calls.append(method)
        if let status = refusals[method] { return failure("Refused", status: status) }
        guard hasSpaces else { return failure("MethodNotImplemented", status: 501) }
        if let upload {
            var data = try Data(contentsOf: upload)
            if corruptUploads { data.append(0) }
            let cid = PreparedRun.cid(data)
            files[cid] = data
            return json(["blob": .object(["$type": .string("blob"), "ref": .object(["$link": .string(cid)]),
                                          "mimeType": .string(request.value(forHTTPHeaderField: "Content-Type")!), "size": .integer(data.count)])])
        }
        var input: [String: JSONValue] = [:]
        if let body = request.httpBody { input = try JSONDecoder().decode([String: JSONValue].self, from: body) }
        for item in URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] { input[item.name] = .string(item.value!) }
        func text(_ name: String) -> String { if case .string(let value)? = input[name] { value } else { "" } }

        if method == "com.atproto.space.createSpace" {
            guard spaces.insert("at:space/\(Self.did)/\(text("spaceType"))/\(text("skey"))").inserted else { return failure("SpaceAlreadyExists") }
            return json(["space": .string(spaces.first!)])
        }
        guard spaces.contains(text("space")) else { return failure("SpaceNotFound") }
        let address = "\(text("collection"))/\(text("rkey"))"
        func reply(_ record: JSONValue) throws -> [String: JSONValue] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return ["uri": .string("\(text("space"))/\(Self.did)/\(address)"), "cid": .string(PreparedRun.cid(try encoder.encode(record))), "value": record]
        }
        switch method {
        case "com.atproto.space.getSpace": return json(["space": input["space"]!])
        case "com.atproto.space.putRecord":
            records[address] = input["record"]!
            return json(try reply(input["record"]!))
        case "com.atproto.space.getRecord":
            guard !records.isEmpty else { return failure("RepoNotFound") }
            guard let record = records[address] else { return failure("RecordNotFound") }
            return json(try reply(record))
        case "com.atproto.space.deleteRecord":
            records[address] = nil
            return json([:])
        case "com.atproto.space.listRecords":
            let prefix = text("collection") + "/", after = text("cursor")
            let found = records.filter { $0.key.hasPrefix(prefix) }.map { (key: String($0.key.dropFirst(prefix.count)), value: $0.value) }
            return page(found.sorted { $0.key > $1.key }, after: after.isEmpty ? nil : after) { ["rkey": .string($0), "value": $1] }
        case "com.atproto.space.getBlob":
            guard let file = files[text("cid")] else { return failure("BlobNotFound") }
            return AtprotoResponse(status: 200, body: file)
        default: return failure("MethodNotImplemented", status: 501)
        }
    }
}

final class MemoryStore: AtprotoSessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() -> Data? { lock.withLock { data } }
    func write(_ data: Data?) { lock.withLock { self.data = data } }
}

extension FakeHost {
    /// Approves the sign-in the way a host redirects back.
    func approve(_ callback: URL, state: String? = nil, issuer: String = FakeHost.issuer) -> URL {
        callback.appending(queryItems: [.init(name: "code", value: "code"), .init(name: "iss", value: issuer), .init(name: "state", value: state ?? pushed["state"])])
    }
}

func makeSession(_ host: FakeHost, store: MemoryStore = MemoryStore()) -> AtprotoSession {
    // Tests run at once, and the Mac's Secure Enclave can stall under that load.
    AtprotoSession(origin: FakeHost.origin, store: store, transport: host) { .software(.init()) }
}

func signedIn(_ host: FakeHost, store: MemoryStore = MemoryStore()) async throws -> AtprotoSession {
    let session = makeSession(host, store: store)
    try await session.signIn(handle: "@Runner.host.test") { _, callback in await host.approve(callback) }
    return session
}
