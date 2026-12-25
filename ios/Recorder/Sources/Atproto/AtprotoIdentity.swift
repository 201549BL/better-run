import Foundation

/// Finds a runner's servers: handle → DID → PDS → authorization server.
/// Every host comes from input someone else controls, so only public HTTPS origins are accepted.
/// https://atproto.com/specs/handle · https://atproto.com/specs/did · https://atproto.com/specs/oauth
struct AtprotoIdentity: Sendable {
    let transport: any AtprotoTransport

    struct Account: Sendable {
        let did: String
        let pds: URL
        let handles: [String]
    }

    struct AuthorizationServer: Decodable, Sendable {
        let issuer: String
        let authorization_endpoint: URL
        let token_endpoint: URL
        let pushed_authorization_request_endpoint: URL
        let revocation_endpoint: URL?
    }

    /// Resolves a handle and checks that the account claims it back.
    func account(handle input: String) async throws -> Account {
        guard let handle = Self.normalizedHandle(input) else { throw AtprotoError.unknownHandle }
        let account = try await account(did: did(handle: handle))
        guard account.handles.contains(handle) else { throw AtprotoError.unknownHandle }
        return account
    }

    func account(did: String) async throws -> Account {
        struct Document: Decodable {
            struct Service: Decodable { let id: String; let type: String; let serviceEndpoint: JSONValue }
            let id: String
            let alsoKnownAs: [String]?
            let service: [Service]?
        }
        guard Self.isDID(did) else { throw AtprotoError.unknownHandle }
        let address = did.hasPrefix("did:plc:")
            ? "https://plc.directory/\(did)"
            : "https://\(did.dropFirst("did:web:".count))/.well-known/did.json"
        let document = try await get(address, orThrow: .unknownHandle).decoded(as: Document.self)
        let service = document.service?.first {
            ($0.id == "#atproto_pds" || $0.id == "\(did)#atproto_pds") && $0.type == "AtprotoPersonalDataServer"
        }
        guard document.id == did else { throw AtprotoError.unknownHandle }
        guard case .string(let endpoint)? = service?.serviceEndpoint, let pds = Self.publicOrigin(endpoint) else { throw AtprotoError.unusableHost }
        let handles = (document.alsoKnownAs ?? []).filter { $0.hasPrefix("at://") }.map { $0.dropFirst("at://".count).lowercased() }
        return Account(did: did, pds: pds, handles: handles)
    }

    func authorizationServer(pds: URL) async throws -> AuthorizationServer {
        struct Resource: Decodable { let authorization_servers: [String] }
        let resource = try await get("\(pds.absoluteString)/.well-known/oauth-protected-resource", orThrow: .unusableHost).decoded(as: Resource.self)
        guard resource.authorization_servers.count == 1, let issuer = resource.authorization_servers.first,
              Self.publicOrigin(issuer)?.absoluteString == issuer else { throw AtprotoError.unusableHost }
        let server = try await get("\(issuer)/.well-known/oauth-authorization-server", orThrow: .unusableHost).decoded(as: AuthorizationServer.self)
        let endpoints = [server.authorization_endpoint, server.token_endpoint, server.pushed_authorization_request_endpoint]
            + [server.revocation_endpoint].compactMap { $0 }
        guard server.issuer == issuer, endpoints.allSatisfy({ $0.scheme == "https" }) else { throw AtprotoError.unusableHost }
        return server
    }

    private func did(handle: String) async throws -> String {
        async let dns = result { try await didFromDNS(handle) }
        async let web = result { try await didFromWeb(handle) }
        // DNS wins a conflict, as the spec asks.
        let answers = await [dns, web]
        for answer in answers { if case .success(let did?) = answer { return did } }
        // Only two real answers can say that there is no such handle.
        switch answers.count(where: { if case .failure(AtprotoError.unavailable) = $0 { true } else { false } }) {
        case 0: throw AtprotoError.unknownHandle
        case answers.count: throw AtprotoError.unavailable
        default: throw AtprotoError.unconfirmedHandle
        }
    }

    private func result(_ body: () async throws -> String?) async -> Result<String?, any Error> {
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    private func didFromDNS(_ handle: String) async throws -> String? {
        struct Answer: Decodable {
            struct Record: Decodable { let type: Int; let data: String }
            let Answer: [Record]?
        }
        let answer = try await get("https://cloudflare-dns.com/dns-query?name=_atproto.\(handle)&type=TXT", accept: "application/dns-json", orThrow: .unknownHandle)
            .decoded(as: Answer.self)
        // TXT data arrives quoted, possibly split into several strings.
        let dids = Set((answer.Answer ?? []).filter { $0.type == 16 }
            .map { $0.data.replacingOccurrences(of: "\" \"", with: "").trimmingCharacters(in: ["\""]) }
            .filter { $0.hasPrefix("did=") }.map { String($0.dropFirst(4)) }.filter(Self.isDID))
        guard dids.count <= 1 else { throw AtprotoError.unknownHandle }
        return dids.first
    }

    private func didFromWeb(_ handle: String) async throws -> String? {
        let body = try await get("https://\(handle)/.well-known/atproto-did", accept: "text/plain", orThrow: .unknownHandle).body
        let did = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isDID(did) ? did : nil
    }

    /// `failure` is what it means if the address has nothing for us.
    private func get(_ address: String, accept: String = "application/json", orThrow failure: AtprotoError) async throws -> AtprotoResponse {
        guard let url = URL(string: address) else { throw failure }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let response = try await transport.send(request, upload: nil, maximumBytes: 256 * 1024)
        switch response.status {
        case 200: return response
        case 408, 429, 500...: throw AtprotoError.unavailable
        default: throw failure
        }
    }

    // ── Syntax ──

    static func isDID(_ value: String) -> Bool {
        if value.wholeMatch(of: /did:plc:[a-z2-7]{24}/) != nil { return true }
        guard value.hasPrefix("did:web:") else { return false }
        return normalizedHandle(String(value.dropFirst("did:web:".count))) != nil
    }

    static func normalizedHandle(_ value: String) -> String? {
        var handle = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if handle.hasPrefix("@") { handle.removeFirst() }
        let reserved: Set = ["alt", "arpa", "example", "internal", "invalid", "local", "localhost", "onion"]
        guard handle.count <= 253, let top = handle.split(separator: ".").last, !reserved.contains(String(top)),
              handle.wholeMatch(of: /([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]([a-z0-9-]{0,61}[a-z0-9])?/) != nil else { return nil }
        return handle
    }

    /// A bare `https://host[:port]` origin on a public name, without a trailing slash.
    static func publicOrigin(_ value: String) -> URL? {
        guard let parts = URLComponents(string: value), parts.scheme == "https", let host = parts.host,
              normalizedHandle(host) != nil, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        return URL(string: "https://\(host.lowercased())\(parts.port.map { ":\($0)" } ?? "")")
    }
}
