import Foundation

public struct TimeMark: Codable, Sendable, Equatable {
    public var utc: Date
    public var uptime: Double
    public var epoch: UUID
    public init(utc: Date, uptime: Double, epoch: UUID) {
        self.utc = utc; self.uptime = uptime; self.epoch = epoch
    }
}

public protocol RecordingClock: Sendable { func now() -> TimeMark }
public struct SystemRecordingClock: RecordingClock {
    private let epoch = UUID()
    public init() {}
    public func now() -> TimeMark {
        TimeMark(utc: Date(), uptime: ProcessInfo.processInfo.systemUptime, epoch: epoch)
    }
}
