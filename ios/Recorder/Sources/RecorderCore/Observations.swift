import Foundation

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
