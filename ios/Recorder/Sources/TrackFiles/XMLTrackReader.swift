import Foundation
import RecorderCore

/// Reads GPX tracks and TCX activities. Both are lists of timed points, under different names.
final class XMLTrackReader: NSObject, XMLParserDelegate {
    private struct Point {
        var date: Date?
        var latitude: Double?
        var longitude: Double?
        var altitude: Double?
        var distance: Double?
        var heartRate: Double?
    }

    /// Watches that save only when something changes can leave this many seconds between two points.
    private static let longestStep = 10.0

    private var points: [[Point]] = []
    private var point: Point?
    private var text = ""
    private var insideHeartRate = false
    private var count = 0

    static func read(_ data: Data) throws -> Track {
        let reader = XMLTrackReader(), parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw TrackFileError.unreadable }
        return try reader.track()
    }

    private func track() throws -> Track {
        let lists = points.map { $0.filter { $0.date != nil } }.filter { !$0.isEmpty }
        guard let start = lists.lazy.joined().compactMap(\.date).min() else { throw TrackFileError.noTimes }
        // A pause ends one list of points and starts the next. A lap can too, but then the next point follows at once.
        var periods: [Track.Period] = []
        for list in lists {
            guard let first = list.compactMap(\.date).min()?.timeIntervalSince(start),
                  let last = list.compactMap(\.date).max()?.timeIntervalSince(start) else { continue }
            if let previous = periods.last, first - previous.end <= Self.longestStep {
                periods[periods.count - 1].end = max(previous.end, last)
            } else { periods.append(.init(start: first, end: last)) }
        }
        return Track(startedAt: start, periods: periods, samples: lists.joined().map { point in
            Track.Sample(seconds: point.date!.timeIntervalSince(start),
                         position: Self.position(point.latitude, point.longitude),
                         altitudeMetres: point.altitude, distanceMetres: point.distance, heartRate: point.heartRate)
        })
    }

    static func position(_ latitude: Double?, _ longitude: Double?) -> RoutePoint? {
        guard let latitude, let longitude, (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return RoutePoint(latitude: latitude, longitude: longitude)
    }

    private static func local(_ name: String) -> Substring { name.split(separator: ":").last ?? "" }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        switch Self.local(name) {
        case "trkseg", "Track": points.append([])
        case "trkpt": point = Point(latitude: attributes["lat"].flatMap(Double.init), longitude: attributes["lon"].flatMap(Double.init))
        case "Trackpoint": point = Point()
        case "HeartRateBpm": insideHeartRate = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        // Only short numbers and dates are read, so a huge text can't fill memory.
        if point != nil, text.utf8.count < 128 { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = Double(value).flatMap { $0.isFinite ? $0 : nil }
        switch Self.local(name) {
        case "time", "Time": point?.date = Self.date(value)
        case "ele", "AltitudeMeters": point?.altitude = number
        case "LatitudeDegrees": point?.latitude = number
        case "LongitudeDegrees": point?.longitude = number
        case "DistanceMeters": point?.distance = number
        case "hr": point?.heartRate = number
        case "Value": if insideHeartRate { point?.heartRate = number }
        case "HeartRateBpm": insideHeartRate = false
        case "trkpt", "Trackpoint":
            guard let point, !points.isEmpty else { break }
            count += 1
            if count > TrackFile.maximumSamples { parser.abortParsing() }
            points[points.count - 1].append(point)
            self.point = nil
        default: break
        }
        text = ""
    }

    /// Track files don't need entities, and nested ones can expand without end.
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { parser.abortParsing() }

    private static func date(_ value: String) -> Date? {
        (try? Date(value, strategy: .iso8601)) ?? (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}
