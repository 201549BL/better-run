import Foundation

/// Something worth knowing about a recording that isn't a reading: what the runner did, or what the iPhone reported.
public struct RecordingEvent: Codable, Sendable {
    public var id = UUID()
    public var at: TimeMark
    public var kind: Kind
    public var detail: String
    public init(at: TimeMark, kind: Kind, detail: String = "") { self.at = at; self.kind = kind; self.detail = detail }

    /// Saved with every recording, so a name never changes. Recordings can hold kinds this version doesn't know.
    public struct Kind: RawRepresentable, Hashable, Codable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        /// The run reached this state.
        init(_ state: RunState) { rawValue = state.rawValue }

        public static let pause = Kind(rawValue: "pause")
        public static let resume = Kind(rawValue: "resume")
        public static let startFailed = Kind(rawValue: "startFailed")
        public static let captureStopped = Kind(rawValue: "captureStopped")
        public static let lateArrival = Kind(rawValue: "lateArrival")
        public static let wallClockChanged = Kind(rawValue: "wallClockChanged")
        public static let durableReceipt = Kind(rawValue: "durableReceipt")

        public static let gpsError = Kind(rawValue: "gpsError")
        public static let bluetoothUnavailable = Kind(rawValue: "bluetoothUnavailable")
        public static let battery = Kind(rawValue: "battery")
        public static let workoutStartError = Kind(rawValue: "workoutStartError")
        public static let workoutState = Kind(rawValue: "workoutState")
        public static let workoutError = Kind(rawValue: "workoutError")
        public static let platformRecovery = Kind(rawValue: "platformRecovery")
        public static let healthKitFinalized = Kind(rawValue: "healthKitFinalized")
        public static let healthKitFinalizeError = Kind(rawValue: "healthKitFinalizeError")
    }
}
