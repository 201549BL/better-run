import RecorderCore
import RunSpace
import SwiftUI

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
            RunSplitsSection(rows: splits, stage: hasLaps ? .done : stage, elevationStage: stage,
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
        let hasTotals = average != nil || maximum != nil, chart = track?.heartRateChart
        if hasTotals || chart != nil {
            card("Heart rate", "heartRate") {
                if let chart {
                    RunChartView(chart: chart, measure: .heartRate, terrain: track?.elevationChart)
                        .accessibilityLabel("Heart rate along the run. Gaps have no readings.")
                } else if isLoading {
                    loadingChart
                }
                if hasTotals {
                    RunMetricRow {
                        RunMetric(title: "Average", value: RunFormatting.bpm(average.map(Double.init)))
                        RunMetric(title: "Maximum", value: RunFormatting.bpm(maximum.map(Double.init)))
                    }
                }
            }
        }
    }

    @ViewBuilder private var pace: some View {
        let chart = track?.paceChart
        if chart != nil || isLoading && activity.secondsPerKilometre != nil {
            card("Pace", "pace") {
                if let chart {
                    RunChartView(chart: chart, measure: .pace, terrain: track?.elevationChart)
                        .accessibilityLabel("Pace along the run, without stops. Faster pace is higher on the chart.")
                } else {
                    loadingChart
                }
                RunMetricRow {
                    RunMetric(title: "Average pace", value: RunFormatting.pace(activity.secondsPerKilometre))
                    if let adjusted = track?.elevation?.change.gradeAdjustedPace {
                        RunMetric(title: "Grade-adjusted", value: RunFormatting.pace(adjusted.secondsPerKilometre))
                    }
                }
            }
        }
    }

    /// From the track if there is one. The record keeps only the points that shape its route, so it can miss a hill on a straight road.
    private var elevationChart: RunChart? {
        if let chart = track?.elevationChart { return chart }
        let profile = activity.elevationProfile
        return RunChart(altitudes: [profile.map { ($0.metresAlong, $0.altitudeMetres) }], metres: profile.last?.metresAlong ?? 0)
    }

    @ViewBuilder private var elevation: some View {
        let gain = ActivityRecord.number(activity.elevationGain), loss = ActivityRecord.number(activity.elevationLoss)
        let hasTotals = gain != nil || loss != nil, chart = elevationChart
        if hasTotals || chart != nil {
            card("Elevation", "elevation") {
                if let chart {
                    RunChartView(chart: chart, measure: .elevation)
                        .accessibilityLabel("Elevation along the run")
                        .accessibilityIdentifier("detail.elevationChart")
                } else if isLoading {
                    loadingChart
                }
                if hasTotals {
                    RunMetricRow {
                        RunMetric(title: "Climbed", value: gain.map(RunFormatting.elevation) ?? "Unavailable")
                        RunMetric(title: "Descended", value: loss.map(RunFormatting.elevation) ?? "Unavailable")
                    }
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
        LoadingChart().opacity(stage == .opening ? 0 : 1).frame(height: RunChartView.height)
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
