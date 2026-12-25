import Foundation

public struct RunID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let value: UUID
    public init(_ value: UUID = UUID()) { self.value = value }
    public var description: String { value.uuidString }
}

public enum RunState: String, Codable, Sendable {
    case starting, recording, paused, finishing, reviewing, saving, saved, interrupted, discarded
    public var unfinished: Bool { self != .saved && self != .discarded }
}

public struct ActiveInterval: Codable, Sendable {
    public var start: Date
    public var end: Date?
    public var seconds: Double
    public var clockAmbiguous: Bool
}

public enum HeartRateChoice: Codable, Sendable, Equatable {
    case source(CaptureSource)
    case gpsOnly
    public var source: CaptureSource? { if case .source(let value) = self { value } else { nil } }
}

public struct RunRecord: Codable, Sendable {
    public var id: RunID
    public var generation: UUID
    public var state: RunState
    public var startedAt: Date
    public var endedAt: Date?
    public var localOffsetSeconds: Int
    public var appVersion: String
    public var formatVersion: Int = 2
    public var heartRate: HeartRateChoice
    public var activeSeconds: Double
    public var intervals: [ActiveInterval]
    public var checkpoint: TimeMark
    public var revision: Int

    /// Recordings before version 2 can't hold heart rate straight from a belt.
    public func canHold(_ heartRates: [HRObservation]) -> Bool {
        formatVersion >= 2 || !heartRates.contains { $0.timeBasis == .bluetoothReceipt }
    }
}
