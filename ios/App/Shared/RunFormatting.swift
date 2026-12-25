import Foundation
import RecorderCore

nonisolated enum RunFormatting {
    static func gpsStatus(_ observation: GPSObservation?, at date: Date) -> String {
        guard let observation else { return "Waiting" }
        let sourceAge = date.timeIntervalSince(observation.observedAt)
        let receiptAge = date.timeIntervalSince(observation.delivered.utc)
        if sourceAge < -2 || receiptAge < -2 { return "Clock ambiguous" }
        return sourceAge <= 10 && receiptAge <= 10 ? "Fresh" : "Missing"
    }
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "Unavailable" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
    static func distance(_ metres: Double?) -> String {
        guard let metres, metres.isFinite else { return "Unavailable" }
        return DistanceFormat.kilometres(metres) + " km"
    }
    static func elevation(_ metres: Double) -> String {
        metres.formatted(.number.precision(.fractionLength(0))) + " m"
    }
    static func pace(_ seconds: Double?, includeUnit: Bool = true) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "Unavailable" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60) + (includeUnit ? " /km" : "")
    }
    static func bpm(_ value: Double?) -> String {
        value.map { String(format: "%.0f bpm", $0) } ?? "Unavailable"
    }
    static func benchmark(_ value: RunBenchmark) -> String {
        switch value {
        case .metres400: "400 m"
        case .metres800: "800 m"
        case .kilometre: "1 km"
        case .mile: "1 mile"
        case .fiveKilometres: "5 km"
        case .tenKilometres: "10 km"
        case .halfMarathon: "Half marathon"
        case .marathon: "Marathon"
        }
    }
    static func elevationScale(_ altitudes: [Double]) -> ClosedRange<Double> {
        guard let lowest = altitudes.min(), let highest = altitudes.max() else { return 0...40 }
        let span = highest - lowest
        let padding = max(span * 0.1, (40 - span) / 2)
        let lower = ((lowest - padding) / 5).rounded(.down) * 5
        let upper = ((highest + padding) / 5).rounded(.up) * 5
        return lower...upper
    }
    static func date(_ run: RunRecord) -> String { date(run.startedAt, offsetSeconds: run.localOffsetSeconds) }
    static func date(_ date: Date, offsetSeconds: Int?, showsTime: Bool = true) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium; formatter.timeStyle = showsTime ? .short : .none
        formatter.timeZone = offsetSeconds.flatMap(TimeZone.init(secondsFromGMT:)) ?? .current
        return formatter.string(from: date)
    }
    static func issue(_ issue: RunMetricsIssue) -> String {
        switch issue {
        case .ambiguousClock: "Some sensor timestamps are ambiguous. Affected intervals have no coverage."
        case .invalidTiming: "Timing evidence is inconsistent. Time-dependent results are unavailable."
        case .invalidEvidence: "Some raw observations could not support results."
        case .rejectedGPS: "Some GPS fixes were excluded from the route and distance."
        case .locationGap: "GPS has gaps. Missing distance is not estimated."
        case .insufficientDistance: "Pace needs at least 100 metres of supported distance."
        case .heartRateGap: "Heart rate has gaps. The average uses covered active time."
        case .noHeartRate: "No supported heart-rate duration is available."
        }
    }
}
