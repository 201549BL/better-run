import Foundation

public struct RunID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let value: UUID
    public init(_ value: UUID = UUID()) { self.value = value }
    public var description: String { value.uuidString }
}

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

public struct CaptureSource: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var bundleIdentifier: String?
    public var version: String?
    public var device: String?
    public var sourceName: String?
    public var operatingSystem: String?
    public var productType: String?
    public init(id: String, name: String, bundleIdentifier: String? = nil, version: String? = nil, device: String? = nil,
                sourceName: String? = nil, operatingSystem: String? = nil, productType: String? = nil) {
        self.id = id; self.name = name; self.bundleIdentifier = bundleIdentifier
        self.version = version; self.device = device
        self.sourceName = sourceName; self.operatingSystem = operatingSystem; self.productType = productType
    }
    public static func bluetooth(peripheral: UUID, name: String) -> CaptureSource {
        CaptureSource(id: "bluetooth:\(peripheral.uuidString.lowercased())", name: name, device: peripheral.uuidString.lowercased())
    }
    public var bluetoothPeripheralID: UUID? {
        guard id.hasPrefix("bluetooth:"), let uuid = UUID(uuidString: String(id.dropFirst(10))),
              id == "bluetooth:\(uuid.uuidString.lowercased())" else { return nil }
        return uuid
    }
}
public enum HeartRateChoice: Codable, Sendable, Equatable {
    case source(CaptureSource)
    case gpsOnly
    public var source: CaptureSource? { if case .source(let value) = self { value } else { nil } }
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
}
public struct GPSObservation: Codable, Sendable {
    public var id: String
    public var observedAt: Date
    public var delivered: TimeMark
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double
    public var verticalAccuracy: Double?
    public var altitude: Double?
    public var speed: Double?
    public var course: Double?
    public var source: String?
    public init(id: String, observedAt: Date, delivered: TimeMark, latitude: Double, longitude: Double,
                horizontalAccuracy: Double, verticalAccuracy: Double? = nil, altitude: Double? = nil,
                speed: Double? = nil, course: Double? = nil, source: String? = nil) {
        self.id = id; self.observedAt = observedAt; self.delivered = delivered
        self.latitude = latitude; self.longitude = longitude; self.horizontalAccuracy = horizontalAccuracy
        self.verticalAccuracy = verticalAccuracy; self.altitude = altitude; self.speed = speed
        self.course = course; self.source = source
    }
}
public struct HRObservation: Codable, Sendable {
    public enum Evidence: Sendable {
        case healthKit(sampleID: UUID, seriesIndex: Int?, start: Date, end: Date, bpm: Double)
        case bluetoothReceipt(packet: Data)
    }
    public enum TimeBasis: String, Codable, Sendable {
        case healthKitInterval, bluetoothReceipt
    }
    public let id: String
    public let evidence: Evidence
    public let delivered: TimeMark
    public let source: CaptureSource
    public init(id: String, sampleID: UUID, seriesIndex: Int? = nil, start: Date, end: Date,
                bpm: Double, delivered: TimeMark, source: CaptureSource) {
        self.id = id; self.evidence = .healthKit(sampleID: sampleID, seriesIndex: seriesIndex, start: start, end: end, bpm: bpm)
        self.delivered = delivered; self.source = source
    }
    public init(id: String, packet: Data, delivered: TimeMark, source: CaptureSource) {
        self.id = id; self.evidence = .bluetoothReceipt(packet: packet)
        self.delivered = delivered; self.source = source
    }
    public var sampleID: UUID? {
        if case .healthKit(let id, _, _, _, _) = evidence { id } else { nil }
    }
    public var seriesIndex: Int? {
        if case .healthKit(_, let index, _, _, _) = evidence { index } else { nil }
    }
    public var start: Date {
        if case .healthKit(_, _, let start, _, _) = evidence { start } else { delivered.utc }
    }
    public var end: Date {
        if case .healthKit(_, _, _, let end, _) = evidence { end } else { delivered.utc }
    }
    public var bpm: Double? {
        switch evidence {
        case .healthKit(_, _, _, _, let bpm): bpm
        case .bluetoothReceipt(let packet): HeartRateMeasurement.decode(packet).bpm.map(Double.init)
        }
    }
    public var packet: Data? {
        if case .bluetoothReceipt(let packet) = evidence { packet } else { nil }
    }
    public var timeBasis: TimeBasis {
        if case .bluetoothReceipt = evidence { .bluetoothReceipt } else { .healthKitInterval }
    }
    public func isFresh(at mark: TimeMark, within seconds: Double = 10) -> Bool {
        guard bpm != nil else { return false }
        switch evidence {
        case .bluetoothReceipt:
            return delivered.epoch == mark.epoch && (0...seconds).contains(mark.uptime - delivered.uptime)
        case .healthKit:
            return (0...seconds).contains(mark.utc.timeIntervalSince(end))
                && (0...seconds).contains(mark.utc.timeIntervalSince(delivered.utc))
        }
    }
    private enum CodingKeys: String, CodingKey { case id, sampleID, seriesIndex, start, end, bpm, delivered, source, evidence }
    private struct BluetoothEvidence: Codable {
        let kind: TimeBasis
        let packet: Data
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        delivered = try values.decode(TimeMark.self, forKey: .delivered)
        source = try values.decode(CaptureSource.self, forKey: .source)
        if values.contains(.evidence) {
            let bluetooth = try values.decode(BluetoothEvidence.self, forKey: .evidence)
            guard bluetooth.kind == .bluetoothReceipt else {
                throw DecodingError.dataCorruptedError(forKey: .evidence, in: values, debugDescription: "Unsupported heart-rate evidence.")
            }
            evidence = .bluetoothReceipt(packet: bluetooth.packet)
        } else {
            evidence = .healthKit(sampleID: try values.decode(UUID.self, forKey: .sampleID),
                                  seriesIndex: try values.decodeIfPresent(Int.self, forKey: .seriesIndex),
                                  start: try values.decode(Date.self, forKey: .start), end: try values.decode(Date.self, forKey: .end),
                                  bpm: try values.decode(Double.self, forKey: .bpm))
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id); try values.encode(delivered, forKey: .delivered); try values.encode(source, forKey: .source)
        switch evidence {
        case .healthKit(let sampleID, let seriesIndex, let start, let end, let bpm):
            try values.encode(sampleID, forKey: .sampleID); try values.encodeIfPresent(seriesIndex, forKey: .seriesIndex)
            try values.encode(start, forKey: .start); try values.encode(end, forKey: .end); try values.encode(bpm, forKey: .bpm)
        case .bluetoothReceipt(let packet):
            try values.encode(BluetoothEvidence(kind: .bluetoothReceipt, packet: packet), forKey: .evidence)
        }
    }
}
public struct RecordingEvent: Codable, Sendable {
    public var id = UUID()
    public var at: TimeMark
    public var kind: String
    public var detail: String
    public init(at: TimeMark, kind: String, detail: String = "") { self.at = at; self.kind = kind; self.detail = detail }
}
public struct TimingCheckpoint: Codable, Sendable {
    public var at: TimeMark
    public var state: RunState
    public var activeSeconds: Double
}
public struct RecordingInspection: Codable, Sendable {
    public var run: RunRecord
    public var locations: [GPSObservation]
    public var heartRates: [HRObservation]
    public var events: [RecordingEvent]
    public var checkpoints: [TimingCheckpoint]
    public var cursor: Data?
    public init(run: RunRecord, locations: [GPSObservation], heartRates: [HRObservation], events: [RecordingEvent], checkpoints: [TimingCheckpoint], cursor: Data?) {
        self.run = run; self.locations = locations; self.heartRates = heartRates
        self.events = events; self.checkpoints = checkpoints; self.cursor = cursor
    }
    public func activity(at date: Date) -> String {
        if run.intervals.contains(where: { $0.clockAmbiguous && date >= min($0.start, $0.end ?? date) && date <= max($0.start, $0.end ?? date) }) { return "clock ambiguous" }
        return run.intervals.contains(where: { !$0.clockAmbiguous && date >= $0.start && ($0.end == nil || date < $0.end!) }) ? "active" : "outside active interval"
    }
    public func json() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(self)
    }
    private enum CodingKeys: String, CodingKey { case run, locations, heartRates, events, checkpoints, cursor }
    public func encode(to encoder: any Encoder) throws {
        if run.formatVersion < 2 && heartRates.contains(where: { $0.timeBasis == .bluetoothReceipt }) {
            throw RecorderError.incompatibleEvidenceVersion
        }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(run, forKey: .run); try values.encode(locations, forKey: .locations)
        try values.encode(heartRates, forKey: .heartRates); try values.encode(events, forKey: .events)
        try values.encode(checkpoints, forKey: .checkpoints); try values.encodeIfPresent(cursor, forKey: .cursor)
    }
}
public struct RecordingCommit: Sendable {
    public var run: RunRecord
    public var locations: [GPSObservation]
    public var heartRates: [HRObservation]
    public var events: [RecordingEvent]
    public var checkpoint: TimingCheckpoint
    public var cursor: Data?
}
public protocol RecordingStore: AnyObject {
    func commit(_ batch: RecordingCommit) throws -> StoreReceipt
    func latest() throws -> RunRecord?
    func savedRuns() throws -> [RunRecord]
    func inspect(_ id: RunID) throws -> RecordingInspection
}
public struct StoreReceipt: Sendable {
    public var gpsCount: Int
    public var hrCount: Int
    public init(gpsCount: Int, hrCount: Int) { self.gpsCount = gpsCount; self.hrCount = hrCount }
}
public protocol CaptureDriver: Sendable {
    func start(run: RunRecord, cursor: Data?) async throws
    func stop(at: Date, generation: UUID) async
    // Drain retained delivered observations for this generation, or throw so saving stays incomplete.
    func drain(generation: UUID) async throws
}
public struct NoCaptureDriver: CaptureDriver {
    public init() {}
    public func start(run: RunRecord, cursor: Data?) async throws {}
    public func stop(at: Date, generation: UUID) async {}
    public func drain(generation: UUID) async throws {}
}
public struct RecorderSnapshot: Sendable {
    public var run: RunRecord?
    public var liveActiveSeconds: Double
    public var gpsCount: Int
    public var hrCount: Int
    public var lastGPS: GPSObservation?
    public var lastHR: HRObservation?
    public var pendingCount: Int
    public var lastCommit: Date?
    public var lastPersistenceDelay: Double
    public var worstPersistenceDelay: Double
    public var largestCheckpointSpacing: Double
    public var storageError: String?
    public var captureStoppedForBacklog: Bool
}
public enum RecorderError: Error, LocalizedError {
    case invalidState, backlogFull, staleCallback, incompatibleEvidenceVersion
    public var errorDescription: String? {
        switch self {
        case .invalidState: "This action is unavailable in the current recording state."
        case .backlogFull: "Storage backlog reached 10,000 observations. Capture stopped. Retry saving before continuing."
        case .staleCallback: "Capture completed for an obsolete recording generation."
        case .incompatibleEvidenceVersion: "Bluetooth receipt evidence requires recording format 2."
        }
    }
}
