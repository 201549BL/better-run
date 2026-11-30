import Foundation
import os

struct HTTPResult: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

protocol BackendTransport: Sendable {
    func send(_ request: URLRequest, upload: URL?, download: URL?, maximumResponseBytes: Int) async throws -> HTTPResult
}

struct TransportFailure: Error, Sendable {
    let issue: BackendIssue
    var retryAfter: Double? = nil
}

struct URLSessionBackendTransport: BackendTransport {
    func send(_ request: URLRequest, upload: URL?, download: URL?, maximumResponseBytes: Int) async throws -> HTTPResult {
        let transfer = FileTransfer(destination: download, maximumBytes: maximumResponseBytes)
        return try await transfer.perform(request, upload: upload)
    }
}

private final class FileTransfer: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var continuation: CheckedContinuation<HTTPResult, any Error>?
        var task: URLSessionTask?
        var response: HTTPURLResponse?
        var body = Data()
        var file: FileHandle?
        var received = 0
        var failure: (any Error)?
        var cancelled = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let destination: URL?
    private let maximumBytes: Int

    init(destination: URL?, maximumBytes: Int) {
        self.destination = destination
        self.maximumBytes = maximumBytes
    }

    func perform(_ request: URLRequest, upload: URL?) async throws -> HTTPResult {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 900
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task: URLSessionTask
                if let upload { task = session.uploadTask(with: request, fromFile: upload) }
                else { task = session.dataTask(with: request) }
                state.withLock {
                    $0.continuation = continuation; $0.task = task
                    task.resume()
                    if $0.cancelled { task.cancel() }
                }
            }
        } onCancel: {
            self.state.withLock { $0.cancelled = true; $0.task?.cancel() }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let allowed = state.withLock { state in
            do {
                guard let http = response as? HTTPURLResponse, response.expectedContentLength <= maximumBytes else { throw BackendIssue.integrity }
                state.response = http
                if let destination, http.statusCode == 200 {
                    guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw BackendIssue.storage }
                    try protectFile(destination)
                    state.file = try FileHandle(forWritingTo: destination)
                }
                return true
            } catch { state.failure = error; return false }
        }
        completionHandler(allowed ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let failed = state.withLock { state in
            do {
                state.received += data.count
                guard state.received <= maximumBytes else { throw BackendIssue.integrity }
                if let file = state.file { try file.write(contentsOf: data) }
                else { state.body.append(data) }
                return false
            } catch { state.failure = error; return true }
        }
        if failed { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let completion = state.withLock { state -> (CheckedContinuation<HTTPResult, any Error>?, Result<HTTPResult, any Error>) in
            defer { state.continuation = nil; state.task = nil; try? state.file?.close(); state.file = nil }
            if let failure = state.failure ?? error { return (state.continuation, .failure(failure)) }
            guard let response = state.response else { return (state.continuation, .failure(BackendIssue.network)) }
            var headers: [String: String] = [:]
            for (name, value) in response.allHeaderFields {
                if let key = name as? String { headers[key.lowercased()] = String(describing: value) }
            }
            return (state.continuation, .success(HTTPResult(status: response.statusCode, headers: headers, body: state.body)))
        }
        session.finishTasksAndInvalidate()
        completion.0?.resume(with: completion.1)
    }
}

func accepted(_ response: HTTPResult, statuses: Set<Int>) throws {
    guard !statuses.contains(response.status) else { return }
    let issue: BackendIssue
    switch response.status {
    case 401: issue = .authentication
    case 409: issue = .conflict
    case 413: issue = .sizeLimit
    case 408, 429, 500...599: issue = .network
    default: issue = .integrity
    }
    var delay: Double?
    if let value = response.headers["retry-after"] {
        if let seconds = Double(value), seconds.isFinite {
            delay = min(900, max(0, seconds))
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            if let date = formatter.date(from: value) { delay = min(900, max(0, date.timeIntervalSinceNow)) }
        }
    }
    throw TransportFailure(issue: issue, retryAfter: delay)
}
