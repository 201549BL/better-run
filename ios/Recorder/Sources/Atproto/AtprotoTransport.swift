import Foundation

public enum AtprotoError: Error, Equatable, Sendable {
    /// Offline, timed out, rate limited, or the server is failing. Try again later.
    case unavailable
    /// This device has no session, or the host ended it. The runner has to sign in again.
    case signedOut
    /// The runner's host can't do this, usually because it has no private spaces yet.
    case unsupported
    /// Better Run's own server can't sign the app's requests, so nobody can sign in or renew a session.
    case signInServerUnavailable
    /// No account answers to this handle.
    case unknownHandle
    /// The handle wasn't found where we could look, but one of the two places didn't answer.
    case unconfirmedHandle
    /// The account exists, but its server isn't set up in a way the protocol allows.
    case unusableHost
    /// The runner declined, or the host refused the sign-in.
    case denied
    /// A server sent something the protocol doesn't allow.
    case invalidResponse
    /// The host rejected a request, with its XRPC error name.
    case rejected(status: Int, name: String?)
    /// The keychain or the Secure Enclave could not be used.
    case keychain

    /// Whether the same request may work later without anyone doing anything.
    public var isTemporary: Bool {
        switch self {
        case .unavailable, .signInServerUnavailable: true
        case .signedOut, .unsupported, .unknownHandle, .unconfirmedHandle, .unusableHost, .denied, .invalidResponse, .rejected, .keychain: false
        }
    }
}

public struct AtprotoResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.body = body
    }

    func decoded<Value: Decodable>(as type: Value.Type) throws -> Value {
        do { return try JSONDecoder().decode(type, from: body) } catch { throw AtprotoError.invalidResponse }
    }
}

public protocol AtprotoTransport: Sendable {
    /// Sends without following redirects. `upload` streams a file as the body.
    func send(_ request: URLRequest, upload: URL?, maximumBytes: Int) async throws -> AtprotoResponse
}

public struct URLSessionAtprotoTransport: AtprotoTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 900
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest, upload: URL?, maximumBytes: Int) async throws -> AtprotoResponse {
        do {
            let body: Data
            let response: URLResponse
            if let upload {
                (body, response) = try await session.upload(for: request, fromFile: upload, delegate: NoRedirects())
            } else {
                // Downloading to a file keeps an oversized reply out of memory.
                let file: URL
                (file, response) = try await session.download(for: request, delegate: NoRedirects())
                // The system empties the temporary folder itself.
                defer { try? FileManager.default.removeItem(at: file) }
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= maximumBytes else { throw AtprotoError.invalidResponse }
                body = try Data(contentsOf: file)
            }
            guard let http = response as? HTTPURLResponse else { throw AtprotoError.invalidResponse }
            let headers = http.allHeaderFields.compactMap { name, value in
                (name as? String).map { ($0, String(describing: value)) }
            }
            return AtprotoResponse(status: http.statusCode, headers: Dictionary(headers, uniquingKeysWith: { first, _ in first }), body: body)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AtprotoError.unavailable
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
