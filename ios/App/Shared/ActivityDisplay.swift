import CoreLocation
import Foundation
import RunSpace

/// Any app can write a shared activity, so every value here may be missing or out of range.
extension ActivityRecord {
    var name: String {
        if let title, !title.isEmpty { return title }
        if sport == "run" {
            switch environment {
            case "indoor": return "Indoor run"
            case "virtual": return "Virtual run"
            default: return "Outdoor run"
            }
        }
        return sport.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// The start in the runner's local time, or only the date if that is all the app shared.
    var dateText: String? {
        guard let start else { return nil }
        // A day-only start is noon UTC on the runner's calendar date.
        if startedAtPrecision == "day" {
            return RunFormatting.date(start, offsetSeconds: 0, showsTime: false)
        }
        let offset = utcOffsetMinutes.flatMap { (-1_440...1_440).contains($0) ? $0 * 60 : nil }
        return RunFormatting.date(start, offsetSeconds: offset)
    }

    var coordinates: [CLLocationCoordinate2D] {
        route.map { .init(latitude: $0.latitude, longitude: $0.longitude) }.filter(CLLocationCoordinate2DIsValid)
    }

    var metres: Double? { Self.number(distance) }
    var activeSeconds: Double? { (movingTime ?? elapsedTime).map(Double.init) }
    /// Some apps share only the time from start to finish.
    var timeTitle: String { movingTime == nil ? "Elapsed time" : "Moving time" }
    var secondsPerKilometre: Double? { Self.pace(metres: metres, seconds: activeSeconds) }

    static func number(_ text: String?) -> Double? {
        text.flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    static func pace(metres: Double?, seconds: Double?) -> Double? {
        guard let metres, let seconds, metres > 0 else { return nil }
        return seconds / metres * 1_000
    }
}

extension ActivityRecord.Lap {
    var seconds: Double { Double(movingTimeMs ?? elapsedTimeMs) / 1_000 }
}
