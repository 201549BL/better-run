import Foundation
import RecorderCore

/// A workout in the shared `space.for-my.activity` format, which other fitness apps read too.
/// https://www.for-my.space/docs/lexicon
public struct ActivityRecord: Codable, Equatable, Sendable {
    public static let collection = "space.for-my.activity"

    public struct Metrics: Codable, Equatable, Sendable {
        public var avgHeartRate: Int?
        public var maxHeartRate: Int?
    }
    public struct Device: Codable, Equatable, Sendable {
        public var manufacturer: String?
        public var model: String?
        public init(manufacturer: String?, model: String?) { self.manufacturer = manufacturer; self.model = model }
    }
    public struct Source: Codable, Equatable, Sendable {
        public var service: String
        public var originalFileSha256: String?
    }
    public struct Client: Codable, Equatable, Sendable { public var clientId: String }

    public var type = collection
    public var sport: String
    public var title: String?
    public var startedAt: String
    public var startedAtPrecision: String?
    public var utcOffsetMinutes: Int?
    public var elapsedTime: Int?
    public var movingTime: Int?
    /// Metres as a decimal string. atproto records have no floating-point numbers.
    public var distance: String?
    public var elevationGain: String?
    public var elevationLoss: String?
    public var metrics: Metrics?
    public var polyline: String?
    public var device: Device?
    public var sources: [Source]?
    public var createdWith: Client?
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case type = "$type"
        case sport, title, startedAt, startedAtPrecision, utcOffsetMinutes, elapsedTime, movingTime, distance
        case elevationGain, elevationLoss, metrics, polyline, device, sources, createdWith, createdAt
    }

    /// Describes a saved run in full. This is the private copy, so nothing is trimmed or hidden.
    public init(inspection: RecordingInspection, metrics run: RunMetrics, recordingSHA256: String,
                clientID: String, device: Device, now: Date = .now) throws {
        let record = inspection.run
        guard record.state == .saved, let end = record.endedAt else { throw RunSpaceError.unfinished }
        sport = "run"
        startedAt = Self.timestamp(record.startedAt)
        startedAtPrecision = "exact"
        let offset = record.localOffsetSeconds / 60
        utcOffsetMinutes = (-720...840).contains(offset) ? offset : nil
        elapsedTime = Self.whole(end.timeIntervalSince(record.startedAt))
        movingTime = run.summary.activeSeconds.flatMap(Self.whole)
        distance = run.summary.distanceMetres.flatMap(Self.decimal)
        elevationGain = run.elevation.flatMap { Self.decimal($0.change.gainMetres) }
        elevationLoss = run.elevation.flatMap { Self.decimal($0.change.lossMetres) }
        let average = run.heartRate.averageBPM.flatMap(Self.whole), maximum = run.heartRate.maximumBPM.flatMap(Self.whole)
        metrics = average == nil && maximum == nil ? nil : Metrics(avgHeartRate: average, maxHeartRate: maximum)
        let route = Self.preview(run.routeSegments.flatMap(\.points))
        polyline = route.count < 2 ? nil : Self.encodedPolyline(route)
        self.device = device
        sources = [Source(service: "better_run", originalFileSha256: recordingSHA256)]
        createdWith = Client(clientId: clientID)
        createdAt = Self.timestamp(now)
    }

    /// The start time, or nil if another app wrote one that can't be read.
    public var start: Date? {
        (try? Date(startedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(startedAt, strategy: .iso8601))
    }

    /// The route preview, decoded from the polyline. Empty if there is none or it is malformed.
    public var route: [RoutePoint] {
        var latitude = 0, longitude = 0, points: [RoutePoint] = []
        var bytes = (polyline ?? "").utf8.makeIterator()
        func delta() -> Int? {
            var value = 0, shift = 0
            while let byte = bytes.next() {
                guard (63...126).contains(byte), shift < 35 else { return nil }
                value |= Int((byte - 63) & 0x1f) << shift
                shift += 5
                if byte - 63 < 0x20 { return value & 1 == 1 ? ~(value >> 1) : value >> 1 }
            }
            return nil
        }
        while let north = delta() {
            guard let east = delta() else { return [] }
            latitude += north
            longitude += east
            points.append(RoutePoint(latitude: Double(latitude) / 1e5, longitude: Double(longitude) / 1e5))
        }
        return points
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private static func whole(_ value: Double) -> Int? { value.isFinite && value >= 0 ? Int(value.rounded()) : nil }

    private static func decimal(_ value: Double) -> String? {
        value.isFinite && value >= 0 ? String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) : nil
    }

    /// The format allows 1,000 points. The full track stays in the recording.
    private static func preview(_ points: [RoutePoint]) -> [RoutePoint] {
        guard points.count > 1_000 else { return points }
        return (0..<1_000).map { points[$0 * (points.count - 1) / 999] }
    }

    /// Google's encoded polyline at precision 5.
    static func encodedPolyline(_ points: [RoutePoint]) -> String {
        var last = (latitude: 0, longitude: 0)
        var bytes: [UInt8] = []
        func append(_ delta: Int) {
            var value = delta < 0 ? ~(delta << 1) : delta << 1
            while value >= 0x20 { bytes.append(UInt8(0x20 | value & 0x1f) + 63); value >>= 5 }
            bytes.append(UInt8(value) + 63)
        }
        for point in points {
            let next = (latitude: Int((point.latitude * 1e5).rounded()), longitude: Int((point.longitude * 1e5).rounded()))
            append(next.latitude - last.latitude)
            append(next.longitude - last.longitude)
            last = next
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
