import Charts
import CoreLocation
import RecorderCore
import RunSpace
import SwiftUI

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

struct RunLoadFailure {
    let message: String
    /// Nil if trying again can't help.
    let retry: (() -> Void)?
}

/// Every run's page, whichever app saved it. The shared record gives the totals and is always there.
/// A track, if the run has one, adds what changed along the way. Anything the run doesn't have is left out.
struct RunPage: View {
    let activity: ActivityRecord
    let track: TrackMetrics?
    var stage = RunLoadStage.done
    var failure: RunLoadFailure?

    private static let splitLimit = 200

    private var isLoading: Bool { stage != .done }

    var body: some View {
        RunHeadlineSection(activity: activity, track: track)
        if let notes = activity.description, !notes.isEmpty {
            card("Notes", "notes") { Text(notes) }
        }
        if let failure { retry(failure) }
        if !splits.isEmpty {
            RunSplitsSection(rows: splits, stage: hasLaps ? .done : stage,
                             note: (activity.laps?.count ?? 0) > Self.splitLimit ? "Only the first \(Self.splitLimit) splits are shown." : nil)
        }
        heartRate
        pace
        elevation
        bestEfforts
        if !details.isEmpty {
            card("Details", "details") {
                ForEach(details, id: \.title) { LabeledContent($0.title, value: $0.value).font(.subheadline) }
            }
        }
    }

    private var hasLaps: Bool { !(activity.laps ?? []).isEmpty }

    private var splits: [RunSplitRow] {
        if let laps = activity.laps, !laps.isEmpty { return RunSplitRow.rows(laps.prefix(Self.splitLimit), track: track) }
        if let track { return RunSplitRow.rows(track) }
        return isLoading ? RunSplitRow.placeholders(activity) : []
    }

    private func retry(_ failure: RunLoadFailure) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                Text(hasLaps ? "Charts couldn’t load." : "Splits and charts couldn’t load.").font(.headline)
                Text(failure.message).font(.subheadline).foregroundStyle(.secondary)
                if let retry = failure.retry {
                    Button("Try again", action: retry)
                        .buttonStyle(RecordActionStyle(primary: false))
                        .accessibilityIdentifier("detail.retry")
                }
            }
            .runCard()
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder private var heartRate: some View {
        let average = activity.metrics?.avgHeartRate, maximum = activity.metrics?.maxHeartRate
        let hasTotals = average != nil || maximum != nil, spans = track?.heartRateSpans ?? []
        if hasTotals || !spans.isEmpty {
            card("Heart rate", "heartRate") {
                if hasTotals {
                    RunMetricRow {
                        RunMetric(title: "Average", value: RunFormatting.bpm(average.map(Double.init)))
                        RunMetric(title: "Maximum", value: RunFormatting.bpm(maximum.map(Double.init)))
                    }
                }
                if let track, !spans.isEmpty {
                    Chart {
                        ForEach(spans.indices, id: \.self) { index in
                            RuleMark(xStart: .value("Start active seconds", spans[index].startActiveSeconds),
                                     xEnd: .value("End active seconds", spans[index].endActiveSeconds), y: .value("BPM", spans[index].bpm))
                                .lineStyle(StrokeStyle(lineWidth: 3))
                                .foregroundStyle(RunStyle.accent)
                        }
                    }
                    .chartXScale(domain: 0...max(1, track.activeSeconds))
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxisLabel("Active seconds")
                    .chartYAxisLabel("BPM")
                    .frame(height: 200)
                    .accessibilityLabel("Heart rate over active time. Gaps have no readings.")
                } else if isLoading {
                    loadingChart
                }
            }
        }
    }

    @ViewBuilder private var pace: some View {
        let spans = track?.paceSpans ?? []
        if !spans.isEmpty || isLoading && activity.secondsPerKilometre != nil {
            card("Pace", "pace") {
                RunMetricRow {
                    RunMetric(title: "Average pace", value: RunFormatting.pace(activity.secondsPerKilometre))
                    if let adjusted = track?.elevation?.change.gradeAdjustedPace {
                        RunMetric(title: "Grade-adjusted", value: RunFormatting.pace(adjusted.secondsPerKilometre))
                    }
                }
                if let track, !spans.isEmpty {
                    Chart {
                        ForEach(spans, id: \.startActiveSeconds) { span in
                            RuleMark(xStart: .value("Start active seconds", span.startActiveSeconds),
                                     xEnd: .value("End active seconds", span.endActiveSeconds),
                                     y: .value("Pace", -span.secondsPerKilometre))
                                .foregroundStyle(RunStyle.accent)
                                .lineStyle(StrokeStyle(lineWidth: 3))
                        }
                    }
                    .chartXScale(domain: 0...max(1, track.activeSeconds),
                                 range: .plotDimension(endPadding: 20))
                    .chartYScale(domain: paceScale(spans))
                    .chartYAxis {
                        AxisMarks { mark in
                            AxisGridLine()
                            AxisValueLabel {
                                if let seconds = mark.as(Double.self) {
                                    Text(RunFormatting.pace(-seconds, includeUnit: false)).frame(width: 42, alignment: .leading)
                                }
                            }
                        }
                    }
                    .chartXAxisLabel("Active seconds")
                    .chartYAxisLabel("Min/km")
                    .frame(height: 200)
                    .accessibilityLabel("Pace over active time. Faster pace is higher on the chart.")
                } else {
                    loadingChart
                }
            }
        }
    }

    /// Lines of altitude by distance, from the record if it has them and otherwise from the track.
    private var elevationLines: [[(kilometres: Double, metres: Double)]] {
        let profile = activity.elevationProfile
        if (profile.last?.metresAlong ?? 0) > 0 { return [profile.map { ($0.metresAlong / 1_000, $0.altitudeMetres) }] }
        return (track?.elevation?.segments ?? []).map { $0.map { ($0.metresAlong / 1_000, $0.altitudeMetres) } }
    }

    @ViewBuilder private var elevation: some View {
        let gain = ActivityRecord.number(activity.elevationGain), loss = ActivityRecord.number(activity.elevationLoss)
        let hasTotals = gain != nil || loss != nil, lines = elevationLines
        if hasTotals || !lines.isEmpty {
            card("Elevation", "elevation") {
                if hasTotals {
                    RunMetricRow {
                        RunMetric(title: "Climbed", value: gain.map(RunFormatting.elevation) ?? "Unavailable")
                        RunMetric(title: "Descended", value: loss.map(RunFormatting.elevation) ?? "Unavailable")
                    }
                }
                if !lines.isEmpty {
                    Chart {
                        ForEach(lines.indices, id: \.self) { line in
                            ForEach(lines[line].indices, id: \.self) { index in
                                LineMark(x: .value("Kilometres", lines[line][index].kilometres),
                                         y: .value("Elevation", lines[line][index].metres),
                                         series: .value("Segment", line))
                                    .foregroundStyle(RunStyle.accent)
                            }
                        }
                    }
                    .chartXScale(domain: 0...max(0.001, lines.joined().map(\.kilometres).max() ?? 0), range: .plotDimension(endPadding: 20))
                    .chartYScale(domain: RunFormatting.elevationScale(lines.joined().map(\.metres)))
                    .chartXAxisLabel("Kilometres")
                    .chartYAxisLabel("Metres")
                    .frame(height: 200)
                    .accessibilityLabel("Elevation along the route")
                    .accessibilityIdentifier("detail.elevationChart")
                } else if isLoading {
                    loadingChart
                }
            }
        }
    }

    @ViewBuilder private var bestEfforts: some View {
        if let efforts = track?.bestEfforts, !efforts.isEmpty {
            card("Best efforts in this run", "bestEfforts") {
                ForEach(efforts, id: \.benchmark) { effort in
                    LabeledContent(RunFormatting.benchmark(effort.benchmark), value: RunFormatting.duration(effort.elapsedSeconds))
                        .font(.subheadline)
                }
            }
        }
    }

    private var loadingChart: some View {
        LoadingChart().opacity(stage == .opening ? 0 : 1).frame(height: 200)
    }

    private func paceScale(_ spans: [RunPaceSpan]) -> ClosedRange<Double> {
        let paces = spans.lazy.map(\.secondsPerKilometre)
        guard let fastest = paces.min(), let slowest = paces.max() else { return -600 ... -300 }
        let padding = max(15, (90 - (slowest - fastest)) / 2)
        // Chart coordinates are negated so faster paces appear higher.
        return -(slowest + padding) ... -max(0, fastest - padding)
    }

    private var details: [(title: String, value: String)] {
        let metrics = activity.metrics
        let onFoot = ["run", "walk", "hike"].contains(activity.sport)
        let device = [activity.device?.manufacturer, activity.device?.model].compactMap(\.self).filter { !$0.isEmpty }
        let services = (activity.sources ?? []).map { Self.serviceName($0.service) }
        let rows: [(String, String?)] = [
            ("Elapsed time", activity.elapsedTime.map { RunFormatting.duration(Double($0)) }),
            ("Official time", activity.officialTimeMs.map { RunFormatting.duration(Double($0) / 1_000) }),
            // On foot the format counts two steps as one cycle.
            ("Average cadence", onFoot ? ActivityRecord.number(metrics?.avgCadence).map {
                ($0 * 2).formatted(.number.precision(.fractionLength(0))) + " steps/min"
            } : nil),
            ("Average power", metrics?.avgPower.map { "\($0) W" }),
            ("Energy", metrics?.calories.map { "\($0) kcal" }),
            ("Place", activity.location),
            ("Device", device.joined(separator: " ")),
            ("Source", services.joined(separator: ", ")),
            // Self-declared, so it is shown as plain text and never as a link.
            ("Saved with", activity.createdWith.flatMap { URL(string: $0.clientId)?.host() })
        ]
        return rows.compactMap { title, value in value.flatMap { $0.isEmpty ? nil : (title, $0) } }
    }

    private static func serviceName(_ service: String) -> String {
        switch service {
        case "file": "Uploaded file"
        case "manual": "Entered by hand"
        case "coros": "COROS"
        default: service.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func card(_ title: String, _ identifier: String, @ViewBuilder content: () -> some View) -> some View {
        Section(title) {
            VStack(alignment: .leading, spacing: 14, content: content)
                .runCard()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("detail.\(identifier)")
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
    }
}
