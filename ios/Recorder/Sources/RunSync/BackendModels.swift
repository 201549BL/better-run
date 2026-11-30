import Foundation
import RecorderCore

public enum BackendIssue: Error, Sendable, LocalizedError {
    case network, authentication, conflict, sizeLimit, artifact, integrity, storage, configuration

    public var errorDescription: String? {
        switch self {
        case .network: "The server is unavailable. The saved run stays on this phone and will retry."
        case .authentication: "Your session has ended. Sign in again from Account."
        case .conflict: "The server already has different data for this run. The local run is unchanged."
        case .sizeLimit: "This recording exceeds the 64 MiB upload limit. The full recording remains on this phone."
        case .artifact: "The uploaded recording is missing, damaged, or cannot be exported. The local run is unchanged."
        case .integrity: "The downloaded recording failed verification and cannot be reviewed or exported."
        case .storage: "Pending upload storage is unavailable. Local recording remains available."
        case .configuration: "The Better Run server is not configured for this build."
        }
    }
}

public struct BackendSummary: Codable, Sendable, Equatable {
    public let activeSeconds: Double?
    public let elapsedSeconds: Double?
    public let distanceMetres: Double?
    public let secondsPerKilometre: Double?

    private enum CodingKeys: String, CodingKey {
        case activeSeconds, elapsedSeconds, distanceMetres, secondsPerKilometre
    }
    init(_ summary: RunSummary) {
        activeSeconds = summary.activeSeconds
        elapsedSeconds = summary.elapsedSeconds
        distanceMetres = summary.distanceMetres
        secondsPerKilometre = summary.secondsPerKilometre
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activeSeconds = try c.decode(Double?.self, forKey: .activeSeconds)
        elapsedSeconds = try c.decode(Double?.self, forKey: .elapsedSeconds)
        distanceMetres = try c.decode(Double?.self, forKey: .distanceMetres)
        secondsPerKilometre = try c.decode(Double?.self, forKey: .secondsPerKilometre)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(activeSeconds, forKey: .activeSeconds)
        try c.encode(elapsedSeconds, forKey: .elapsedSeconds)
        try c.encode(distanceMetres, forKey: .distanceMetres)
        try c.encode(secondsPerKilometre, forKey: .secondsPerKilometre)
    }
}

public struct VerifiedBackendCopy: Sendable {
    public let fileURL: URL
    public let inspection: RecordingInspection
    public let metrics: RunMetrics
}
