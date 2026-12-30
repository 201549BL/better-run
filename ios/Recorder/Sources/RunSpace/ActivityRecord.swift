import Foundation
import RecorderCore
import TrackFiles

/// A workout in the shared `space.for-my.activity` format, which other fitness apps read too.
/// https://www.for-my.space/docs/lexicon
public struct ActivityRecord: Codable, Equatable, Sendable {
    public static let collection = "space.for-my.activity"

    public struct Metrics: Codable, Equatable, Sendable {
        public var avgHeartRate: Int?
        public var maxHeartRate: Int?
        public var avgPower: Int?
        /// Cycles per minute as a decimal string. On foot, one cycle is two steps.
        public var avgCadence: String?
        public var calories: Int?
    }
    public struct Lap: Codable, Equatable, Sendable {
        /// Clock time since the start, pauses included.
        public var startOffsetMs: Int?
        public var elapsedTimeMs: Int
        public var movingTimeMs: Int?
        public var distance: String?
        public var elevationGain: String?
        public var avgHeartRate: Int?
    }
    public struct Device: Codable, Equatable, Sendable {
        public var manufacturer: String?
        public var model: String?
        public init(manufacturer: String?, model: String?) { self.manufacturer = manufacturer; self.model = model }
    }
    /// A file stored in the same account as the record that names it.
    public struct Blob: Codable, Equatable, Sendable {
        struct Link: Codable, Equatable, Sendable {
            let link: String
            enum CodingKeys: String, CodingKey { case link = "$link" }
        }
        var type = "blob"
        let ref: Link
        let mimeType: String
        let size: Int
        enum CodingKeys: String, CodingKey { case type = "$type", ref, mimeType, size }
    }
    public struct Source: Codable, Equatable, Sendable {
        public var service: String
        public var id: String?
        /// The track, in a format any app can read.
        public var file: Blob?
        public var originalFileSha256: String?
    }
    public struct Client: Codable, Equatable, Sendable { public var clientId: String }

    public var type = collection
    public var sport: String
    public var environment: String?
    public var title: String?
    public var description: String?
    public var location: String?
    public var startedAt: String
    public var startedAtPrecision: String?
    public var utcOffsetMinutes: Int?
    public var elapsedTime: Int?
    public var movingTime: Int?
    public var officialTimeMs: Int?
    /// Metres as a decimal string. atproto records have no floating-point numbers.
    public var distance: String?
    public var elevationGain: String?
    public var elevationLoss: String?
    public var metrics: Metrics?
    public var polyline: String?
    /// Whole metres for each polyline point, encoded like the polyline.
    public var altitude: String?
    public var laps: [Lap]?
    public var device: Device?
    public var sources: [Source]?
    public var createdWith: Client?
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case type = "$type"
        case sport, environment, title, description, location, startedAt, startedAtPrecision, utcOffsetMinutes
        case elapsedTime, movingTime, officialTimeMs, distance, elevationGain, elevationLoss, metrics
        case polyline, altitude, laps, device, sources, createdWith, createdAt
    }

    /// Any app can write these, so an optional field that can't be read is left out rather than hiding the run.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func optional<Value: Decodable>(_ key: CodingKeys) -> Value? {
            (try? values.decodeIfPresent(Value.self, forKey: key)) ?? nil
        }
        type = optional(.type) ?? Self.collection
        sport = try values.decode(String.self, forKey: .sport)
        startedAt = try values.decode(String.self, forKey: .startedAt)
        createdAt = try values.decode(String.self, forKey: .createdAt)
        environment = optional(.environment)
        title = optional(.title)
        description = optional(.description)
        location = optional(.location)
        startedAtPrecision = optional(.startedAtPrecision)
        utcOffsetMinutes = optional(.utcOffsetMinutes)
        elapsedTime = optional(.elapsedTime)
        movingTime = optional(.movingTime)
        officialTimeMs = optional(.officialTimeMs)
        distance = optional(.distance)
        elevationGain = optional(.elevationGain)
        elevationLoss = optional(.elevationLoss)
        metrics = optional(.metrics)
        polyline = optional(.polyline)
        altitude = optional(.altitude)
        laps = optional(.laps)
        device = optional(.device)
        sources = optional(.sources)
        createdWith = optional(.createdWith)
    }

    /// Describes a recording in full. This is the private copy, so nothing is trimmed or hidden.
    init(describing inspection: RecordingInspection, metrics run: RunMetrics, track: Track, now: Date) {
        let record = inspection.run
        sport = "run"
        startedAt = Self.timestamp(record.startedAt)
        startedAtPrecision = "exact"
        let offset = record.localOffsetSeconds / 60
        utcOffsetMinutes = (-720...840).contains(offset) ? offset : nil
        let elapsed = max(0, (record.endedAt ?? record.checkpoint.utc).timeIntervalSince(record.startedAt))
        elapsedTime = Self.whole(elapsed)
        // Time without GPS counts as moving, because nothing shows that the runner stood still.
        movingTime = run.summary.activeSeconds.flatMap { Self.whole(min(elapsed, $0 - (run.movement?.stoppedSeconds ?? 0))) }
        distance = run.summary.distanceMetres.flatMap(Self.decimal)
        elevationGain = run.elevation.flatMap { Self.decimal($0.change.gainMetres) }
        elevationLoss = run.elevation.flatMap { Self.decimal($0.change.lossMetres) }
        let average = run.heartRate.averageBPM.flatMap(Self.whole), maximum = run.heartRate.maximumBPM.flatMap(Self.whole)
        metrics = average == nil && maximum == nil ? nil : Metrics(avgHeartRate: average, maxHeartRate: maximum)
        (polyline, altitude) = Self.preview(track)
        laps = Self.laps(run, track: track, elapsed: elapsed)
        createdAt = Self.timestamp(now)
    }

    /// Kilometre splits. They follow each other without gaps, so a pause belongs to the split it interrupts.
    private static func laps(_ run: RunMetrics, track: Track, elapsed: Double) -> [Lap]? {
        guard run.splits.contains(where: { $0.distanceMetres > 0 }), run.splits.count <= 1_000 else { return nil }
        func clock(_ active: Double) -> Double {
            var left = active
            for period in track.periods {
                if left <= period.end - period.start { return period.start + left }
                left -= period.end - period.start
            }
            return elapsed
        }
        var active = 0.0
        let starts = run.splits.map { split in
            defer { active += split.activeSeconds }
            return active == 0 ? 0 : Int((clock(active) * 1_000).rounded())
        }
        let ends = starts.dropFirst() + [Int((elapsed * 1_000).rounded())]
        guard zip(starts, ends).allSatisfy({ $0 < $1 }) else { return nil }
        active = 0
        return zip(run.splits, zip(starts, ends)).map { split, times in
            let end = active + split.activeSeconds
            defer { active = end }
            let located = max(0, split.activeSeconds - split.unlocatedActiveSeconds)
            let stopped = run.movement.map { max(0, located - $0.movingSeconds(from: active, to: end)) } ?? 0
            return Lap(startOffsetMs: times.0, elapsedTimeMs: times.1 - times.0,
                       movingTimeMs: min(times.1 - times.0, Int(((split.activeSeconds - stopped) * 1_000).rounded())),
                       distance: split.distanceMetres > 0 ? decimal(split.distanceMetres) : nil,
                       elevationGain: run.elevation?.splits[split.ordinal].flatMap { decimal($0.gainMetres) },
                       avgHeartRate: run.splitHeartRates[split.ordinal].flatMap { whole($0.averageBPM) })
        }
    }

    static let betterRun = "better_run"

    /// The track attached to this record.
    public var file: Blob? { sources?.lazy.compactMap(\.file).first { (1...TrackFile.maximumBytes).contains($0.size) } }

    /// Better Run's first builds stored their recording beside the record instead of attaching a track file.
    var hasSeparateRecording: Bool { file == nil && sources?.contains { $0.service == Self.betterRun } == true }

    /// The start time, or nil if another app wrote one that can't be read.
    public var start: Date? {
        (try? Date(startedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(startedAt, strategy: .iso8601))
    }

    /// The route preview, decoded from the polyline. Empty if there is none or it is malformed.
    public var route: [RoutePoint] {
        let deltas = Self.decodedDeltas(polyline)
        guard deltas.count.isMultiple(of: 2) else { return [] }
        var latitude = 0, longitude = 0
        return stride(from: 0, to: deltas.count, by: 2).map { index in
            latitude += deltas[index]
            longitude += deltas[index + 1]
            return RoutePoint(latitude: Double(latitude) / 1e5, longitude: Double(longitude) / 1e5)
        }
    }

    /// The route preview with its own distances, measured along the line. Positions that don't exist are left out.
    public var routeSegments: [RouteSegment] {
        var segment = RouteSegment(), along = 0.0
        for point in route where abs(point.latitude) <= 90 && abs(point.longitude) <= 180 {
            if let last = segment.points.last { along += Self.metres(from: last, to: point) }
            segment.append(point, metresAlong: along)
        }
        return segment.points.count > 1 ? [segment] : []
    }

    public struct ElevationPoint: Equatable, Sendable {
        public let metresAlong: Double
        public let altitudeMetres: Double
    }

    /// Altitude by distance along the route. Empty unless every route point has an altitude, as the format requires.
    public var elevationProfile: [ElevationPoint] {
        let route = route, deltas = Self.decodedDeltas(altitude)
        guard route.count > 1, deltas.count == route.count else { return [] }
        var along = 0.0, altitude = 0
        return route.indices.map { index in
            if index > 0 { along += Self.metres(from: route[index - 1], to: route[index]) }
            altitude += deltas[index]
            return ElevationPoint(metresAlong: along, altitudeMetres: Double(altitude))
        }
    }

    /// The signed values in a Google-encoded string, or none if any part of it is malformed.
    private static func decodedDeltas(_ encoded: String?) -> [Int] {
        var deltas: [Int] = [], value = 0, shift = 0
        for byte in (encoded ?? "").utf8 {
            guard (63...126).contains(byte), shift < 35 else { return [] }
            value |= Int((byte - 63) & 0x1f) << shift
            shift += 5
            if byte - 63 < 0x20 {
                deltas.append(value & 1 == 1 ? ~(value >> 1) : value >> 1)
                value = 0
                shift = 0
            }
        }
        return shift == 0 ? deltas : []
    }

    private static func metres(from start: RoutePoint, to end: RoutePoint) -> Double {
        let radians = Double.pi / 180
        let north = (end.latitude - start.latitude) * radians, east = (end.longitude - start.longitude) * radians
        let half = pow(sin(north / 2), 2) + cos(start.latitude * radians) * cos(end.latitude * radians) * pow(sin(east / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, max(0, half).squareRoot()))
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private static func whole(_ value: Double) -> Int? { value.isFinite && value >= 0 ? Int(value.rounded()) : nil }

    private static func decimal(_ value: Double) -> String? {
        value.isFinite && value >= 0 ? String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) : nil
    }

    /// The route in at most 1,000 points, and a whole-metre altitude for each if the run has them.
    /// The full track is in the attached file.
    private static func preview(_ track: Track) -> (polyline: String?, altitude: String?) {
        let points = track.samples.compactMap { sample in sample.position.map { (position: $0, altitude: sample.altitudeMetres) } }
        guard points.count > 1 else { return (nil, nil) }
        var tolerance = 1.0, kept = simplified(points.map(\.position), tolerance: tolerance)
        while kept.count > 1_000 {
            tolerance *= 1.5
            kept = simplified(points.map(\.position), tolerance: tolerance)
        }
        let route = encodedPolyline(kept.map { points[$0].position })
        let known = kept.indices.filter { points[kept[$0]].altitude?.isFinite == true }
        // The format needs an altitude for every point, so a few missing ones are filled in between their neighbours.
        guard let first = known.first, let last = known.last, Double(known.count) >= Double(kept.count) * 0.9 else { return (route, nil) }
        func altitude(_ index: Int) -> Double { points[kept[index]].altitude! }
        var next = 0
        let altitudes = kept.indices.map { index -> Int in
            while next < known.count - 1, known[next] < index { next += 1 }
            if index <= first { return Int(altitude(first).rounded()) }
            if index >= last { return Int(altitude(last).rounded()) }
            let upper = known[next], lower = known[max(0, next - 1)]
            guard upper > lower, index < upper else { return Int(altitude(upper).rounded()) }
            let share = Double(index - lower) / Double(upper - lower)
            return Int((altitude(lower) + share * (altitude(upper) - altitude(lower))).rounded())
        }
        return (route, encoded(zip(altitudes, [0] + altitudes).map { $0 - $1 }))
    }

    /// Ramer–Douglas–Peucker: the points that keep the line within `tolerance` metres of the original.
    static func simplified(_ points: [RoutePoint], tolerance: Double) -> [Int] {
        guard let origin = points.first, points.count > 2 else { return Array(points.indices) }
        let metresPerDegree = 6_371_008.8 * .pi / 180, scale = cos(origin.latitude * .pi / 180)
        let flat = points.map { point -> (x: Double, y: Double) in
            // The shorter way round, so a route across the date line stays in one piece.
            let east = (point.longitude - origin.longitude).remainder(dividingBy: 360)
            return (east * scale * metresPerDegree, (point.latitude - origin.latitude) * metresPerDegree)
        }
        var keep = Array(repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var ranges = [(0, points.count - 1)]
        while let (start, end) = ranges.popLast() {
            guard end - start > 1 else { continue }
            let line = (x: flat[end].x - flat[start].x, y: flat[end].y - flat[start].y)
            let length = line.x * line.x + line.y * line.y
            var furthest = start, distance = 0.0
            for index in (start + 1)..<end {
                let offset = (x: flat[index].x - flat[start].x, y: flat[index].y - flat[start].y)
                let share = length > 0 ? min(1, max(0, (offset.x * line.x + offset.y * line.y) / length)) : 0
                let away = hypot(offset.x - share * line.x, offset.y - share * line.y)
                if away > distance { (furthest, distance) = (index, away) }
            }
            guard distance > tolerance else { continue }
            keep[furthest] = true
            ranges += [(start, furthest), (furthest, end)]
        }
        return keep.indices.filter { keep[$0] }
    }

    /// Google's encoded polyline at precision 5.
    static func encodedPolyline(_ points: [RoutePoint]) -> String {
        var last = (latitude: 0, longitude: 0)
        return encoded(points.flatMap { point in
            let next = (latitude: Int((point.latitude * 1e5).rounded()), longitude: Int((point.longitude * 1e5).rounded()))
            defer { last = next }
            return [next.latitude - last.latitude, next.longitude - last.longitude]
        })
    }

    private static func encoded(_ deltas: [Int]) -> String {
        var bytes: [UInt8] = []
        for delta in deltas {
            var value = delta < 0 ? ~(delta << 1) : delta << 1
            while value >= 0x20 { bytes.append(UInt8(0x20 | value & 0x1f) + 63); value >>= 5 }
            bytes.append(UInt8(value) + 63)
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
