import Foundation
import RecorderCore

public struct BackendSession: Codable, Equatable, Sendable {
    public let accountID: String
    public let token: String
    public let expiresAt: Double
}

public struct BackendChallenge: Decodable, Sendable {
    public let challengeID: String
    public let nonce: String
}

public struct BackendRunSummary: Decodable, Identifiable, Sendable {
    public var id: String { runId }
    public let runId: String
    public let startedAtMs: Int64
    public let activeSeconds: Double?
    public let distanceMetres: Double?
    public let secondsPerKilometre: Double?
}

public struct BackendHistoryPage: Decodable, Sendable {
    public let items: [BackendRunSummary]
    public let nextCursor: String?
}

public struct BackendRun: Decodable, Sendable {
    public let runId: String
    public let detail: BackendRunDetail
}

public struct BackendRunDetail: Codable, Sendable {
    public struct Point: Codable, Sendable {
        public let latitude: Double
        public let longitude: Double
        public let segment: Int?
    }

    public struct Split: Codable, Sendable {
        public let distanceMetres: Double
        public let activeSeconds: Double
        @ExplicitNullable public var averageBPM: Double?

        init(distanceMetres: Double, activeSeconds: Double, averageBPM: Double?) {
            self.distanceMetres = distanceMetres
            self.activeSeconds = activeSeconds
            self.averageBPM = averageBPM
        }
    }

    public let startedAtMs: Int64
    public let endedAtMs: Int64
    @ExplicitNullable public var activeSeconds: Double?
    @ExplicitNullable public var distanceMetres: Double?
    @ExplicitNullable public var secondsPerKilometre: Double?
    public let calculationVersion: Int
    public let route: [Point]
    public let splits: [Split]
    @ExplicitNullable public var averageBPM: Double?
    @ExplicitNullable public var maximumBPM: Double?

    public init(inspection: RecordingInspection, metrics: RunMetrics) throws {
        let run = inspection.run
        guard run.state == .saved, let end = run.endedAt,
              let startMilliseconds = Int64(exactly: (run.startedAt.timeIntervalSince1970 * 1_000).rounded()),
              let endMilliseconds = Int64(exactly: (end.timeIntervalSince1970 * 1_000).rounded()) else { throw BackendIssue.artifact }
        startedAtMs = startMilliseconds
        endedAtMs = endMilliseconds
        activeSeconds = metrics.summary.activeSeconds
        distanceMetres = metrics.summary.distanceMetres
        secondsPerKilometre = metrics.summary.secondsPerKilometre
        calculationVersion = metrics.source.calculationVersion
        let points = metrics.routeSegments.enumerated().flatMap { index, segment in
            segment.points.map { Point(latitude: $0.latitude, longitude: $0.longitude, segment: index) }
        }
        let count = min(1_000, points.count)
        route = (0..<count).map { index in
            points[count < 2 ? 0 : index * (points.count - 1) / (count - 1)]
        }
        splits = metrics.splits.prefix(200).map { value in
            Split(distanceMetres: value.distanceMetres, activeSeconds: value.activeSeconds, averageBPM: metrics.splitHeartRates[value.ordinal]?.averageBPM)
        }
        averageBPM = metrics.heartRate.averageBPM
        maximumBPM = metrics.heartRate.maximumBPM
    }
}

@propertyWrapper public struct ExplicitNullable: Codable, Sendable {
    public var wrappedValue: Double?

    public init(wrappedValue: Double? = nil) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.singleValueContainer()
        wrappedValue = values.decodeNil() ? nil : try values.decode(Double.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.singleValueContainer()
        if let wrappedValue { try values.encode(wrappedValue) }
        else { try values.encodeNil() }
    }
}

struct BackendDeclaration: Codable, Sendable {
    let recordingFormat: Int
    let recordingBytes: Int
    let recordingSha256: String
    let detail: BackendRunDetail
}

struct BackendReceipt: Codable, Sendable {
    let status: String
    let runId: String
    let recordingSha256: String
    let savedAt: Int64
}

public struct BackendClient: Sendable {
    public let origin: URL
    private let transport: any BackendTransport

    public init(origin: URL, allowLoopbackHTTP: Bool = false) throws {
        try self.init(origin: origin, allowLoopbackHTTP: allowLoopbackHTTP, transport: URLSessionBackendTransport())
    }

    init(origin: URL, allowLoopbackHTTP: Bool = false, transport: any BackendTransport) throws {
        guard var originParts = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              let scheme = originParts.scheme?.lowercased(), let host = originParts.host?.lowercased(),
              scheme == "https" || (allowLoopbackHTTP && scheme == "http" && ["localhost", "127.0.0.1"].contains(host)),
              originParts.user == nil, originParts.password == nil,
              originParts.query == nil, originParts.fragment == nil,
              ["", "/"].contains(originParts.path) else { throw BackendIssue.configuration }
        originParts.scheme = scheme
        originParts.host = host
        originParts.path = ""
        if (scheme == "https" && originParts.port == 443) || (scheme == "http" && originParts.port == 80) {
            originParts.port = nil
        }
        guard let normalized = originParts.url else { throw BackendIssue.configuration }
        self.origin = normalized
        self.transport = transport
    }

    public static func issue(for error: any Error) -> BackendIssue? {
        if let failure = error as? TransportFailure { return failure.issue }
        if error is URLError { return .network }
        return nil
    }

    public func challenge() async throws -> BackendChallenge {
        try decode(BackendChallenge.self, from: await send("/v1/auth/apple/challenge", method: "POST"))
    }

    public func signIn(challengeID: String, identityToken: String, authorizationCode: String) async throws -> BackendSession {
        struct Credentials: Encodable { let challengeID: String; let identityToken: String; let authorizationCode: String }
        let body = try JSONEncoder().encode(Credentials(challengeID: challengeID, identityToken: identityToken, authorizationCode: authorizationCode))
        let session = try decode(BackendSession.self, from: await send("/v1/auth/apple/session", method: "POST", body: body))
        guard UUID(uuidString: session.accountID) != nil, !session.token.isEmpty,
              session.expiresAt > Date().timeIntervalSince1970 else { throw BackendIssue.integrity }
        return session
    }

    public func verifyAccount(_ session: BackendSession) async throws {
        struct Account: Decodable { let accountID: String }
        let account = try decode(Account.self, from: await send("/v1/account", session: session))
        guard account.accountID == session.accountID else { throw BackendIssue.integrity }
    }

    public func signOut(_ session: BackendSession) async throws {
        try accepted(await send("/v1/auth/session", method: "DELETE", session: session), statuses: [204])
    }

    public func deleteAccount(_ session: BackendSession) async throws {
        try accepted(await send("/v1/account", method: "DELETE", session: session), statuses: [202])
    }

    public func history(_ session: BackendSession, cursor: String? = nil) async throws -> BackendHistoryPage {
        let query = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
        return try decode(BackendHistoryPage.self, from: await send("/v1/runs", session: session, query: query))
    }

    public func detail(_ runID: String, session: BackendSession) async throws -> BackendRun {
        let id = try canonicalID(runID)
        let run = try decode(BackendRun.self, from: await send("/v1/runs/\(id)", session: session))
        guard run.runId == id else { throw BackendIssue.integrity }
        return run
    }

    public func discardRun(_ runID: String, session: BackendSession) async throws {
        let id = try canonicalID(runID)
        try accepted(await send("/v1/runs/\(id)", method: "DELETE", session: session), statuses: [202])
    }

    public func guidance(_ runID: String, session: BackendSession, context: RunGuidanceContext) async throws -> RunGuidanceTurn {
        let id = try canonicalID(runID)
        let body = try JSONEncoder().encode(context)
        let response = try await send("/v1/runs/\(id)/guidance", method: "POST", session: session, body: body)
        switch response.status {
        case 429: throw RunGuidanceIssue.limitReached
        case 503: throw RunGuidanceIssue.unavailable
        default: break
        }
        let turn = try decode(RunGuidanceTurn.self, from: response)
        if case .question(let question) = turn, context.hasAnswered(question) { throw BackendIssue.integrity }
        return turn
    }

    public func export(_ runID: String, session: BackendSession, into directory: URL) async throws -> URL {
        let id = try canonicalID(runID)
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try protectedDirectory(folder)
        let file = folder.appendingPathComponent("BetterRun-\(id).json")
        do {
            let response = try await send("/v1/runs/\(id)/recording", session: session, download: file)
            try accepted(response, statuses: [200])
            let observed = try fileDigest(file, limit: maximumRawBytes)
            guard response.headers["x-recording-sha256"] == observed.sha256 else { throw BackendIssue.integrity }
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Loads a verified saved recording and its metrics. The caller owns the downloaded file.
    public func download(_ runID: String, session: BackendSession, into directory: URL) async throws -> VerifiedBackendCopy {
        let id = try canonicalID(runID)
        try Task.checkCancellation()
        let file: URL
        do {
            file = try await export(id, session: session, into: directory)
        } catch {
            try Task.checkCancellation()
            throw error
        }

        do {
            try Task.checkCancellation()
            let read = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                let inspection: RecordingInspection
                do { inspection = try decoder.decode(RecordingInspection.self, from: bytes) }
                catch { throw BackendIssue.integrity }
                guard inspection.run.id.value.uuidString.lowercased() == id,
                      inspection.run.state == .saved else { throw BackendIssue.integrity }
                try Task.checkCancellation()
                return VerifiedBackendCopy(fileURL: file, inspection: inspection, metrics: RunMetricsCalculator.calculate(inspection))
            }
            let copy = try await withTaskCancellationHandler {
                try await read.value
            } onCancel: {
                read.cancel()
            }
            try Task.checkCancellation()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            try Task.checkCancellation()
            throw error
        }
    }

    func save(_ id: RunID, declaration: Data, rawFile: URL, session: BackendSession) async throws -> BackendReceipt {
        let path = "/v1/runs/\(id.value.uuidString.lowercased())"
        for _ in 0..<2 {
            let declared = try await send(path, method: "PUT", session: session, body: declaration)
            if declared.status == 200 { return try decode(BackendReceipt.self, from: declared) }
            try accepted(declared, statuses: [202])
            struct UploadRequired: Decodable { let status: String }
            guard try decode(UploadRequired.self, from: declared, statuses: [202]).status == "upload_required" else { throw BackendIssue.integrity }
            let uploaded = try await send(path + "/recording", method: "PUT", session: session, upload: rawFile)
            if uploaded.status != 412 { return try decode(BackendReceipt.self, from: uploaded, statuses: [201]) }
        }
        throw BackendIssue.network
    }

    private func canonicalID(_ value: String) throws -> String {
        guard let id = UUID(uuidString: value) else { throw BackendIssue.integrity }
        return id.uuidString.lowercased()
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from result: HTTPResult, statuses: Set<Int> = [200]) throws -> Value {
        try accepted(result, statuses: statuses)
        do { return try JSONDecoder().decode(type, from: result.body) }
        catch { throw BackendIssue.integrity }
    }

    private func send(_ path: String, method: String = "GET", session: BackendSession? = nil, query: [URLQueryItem] = [], body: Data? = nil, upload: URL? = nil, download: URL? = nil) async throws -> HTTPResult {
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { throw BackendIssue.configuration }
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw BackendIssue.configuration }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let session { request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if upload != nil {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("*", forHTTPHeaderField: "If-None-Match")
        }
        return try await transport.send(request, upload: upload, download: download, maximumResponseBytes: download == nil ? 256 * 1024 : maximumRawBytes)
    }
}
