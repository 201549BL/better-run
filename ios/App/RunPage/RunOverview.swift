import RecorderCore
import RunSpace
import SwiftUI

struct RunLoadFailure {
    let message: String
    /// Nil if trying again can't help.
    let retry: (() -> Void)?
}

/// How tall the parts of an overview are that a card shows before it is pulled up.
struct OverviewHeights: Equatable {
    /// The name, the date and the numbers.
    var summary: CGFloat = 124
    /// The summary and any messages.
    var introduction: CGFloat = 124
    var hasDiagram = true

    /// Down, a card shows the summary. In the middle it ends just below the first diagram.
    func card(on screenHeight: CGFloat, buttons: CGFloat = 0) -> CardHeights {
        let most = screenHeight * 0.62
        guard hasDiagram else { return CardHeights(middle: min(most, introduction + 72 + buttons).rounded()) }
        let middle = min(most, introduction + 64 + RunDiagrams.firstHeight + buttons).rounded()
        let low = (summary + 92).rounded()
        return CardHeights(low: buttons == 0 && low < middle - 60 ? low : nil, middle: middle)
    }
}

/// Everything about a finished run. The shared record gives the totals and is always there. A track, if the run has one,
/// adds what changed along the way. Anything the run doesn't have is left out.
struct RunOverview<Messages: View>: View {
    let activity: ActivityRecord
    let track: TrackMetrics?
    var stage = RunLoadStage.done
    var failure: RunLoadFailure?
    let scene: MapScene
    /// Where the card that holds this rests, or nil if it fills a page of its own.
    let place: CardPlace?
    @Binding var heights: OverviewHeights
    /// Whether there are buttons at the foot of the card. What comes after the first diagram would show behind them.
    var hasButtons = false
    @ViewBuilder let messages: Messages

    private static var splitLimit: Int { 200 }

    private var isLoading: Bool { stage != .done }
    /// Whether the card's lower edge or its buttons would cut through what comes next.
    private var endsAtFirstDiagram: Bool { place == .middle && (hasButtons || diagrams.isEmpty) }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        summary.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.summary = $0 }
                        VStack(alignment: .leading, spacing: 14) {
                            messages
                            if let failure { retry(failure) }
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 24)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.introduction = $0 }
                    .onChange(of: diagrams.isEmpty, initial: true) { heights.hasDiagram = !$1 }
                    if !diagrams.isEmpty {
                        RunDiagrams(diagrams: diagrams, hills: elevationChart, scene: scene, showsOnlyFirst: endsAtFirstDiagram)
                            .padding(.top, 14)
                            .opacity(place == .low ? 0 : 1)
                    }
                    VStack(alignment: .leading, spacing: 30) { details }
                        .padding(.horizontal, 24).padding(.top, 34)
                        .opacity(place == .low || endsAtFirstDiagram ? 0 : 1)
                }
                .padding(.top, place == nil ? 8 : 30).padding(.bottom, 40)
                .animation(.smooth, value: place)
                .id("content")
            }
            .scrollIndicators(.hidden)
            // A lowered card has room only for the start.
            .onChange(of: place) { if place != .full { scroll.scrollTo("content", anchor: .top) } }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.name).font(.title.bold()).lineLimit(place == nil ? nil : 2).accessibilityAddTraits(.isHeader)
                if let date = activity.dateText { Text(date).font(.subheadline).foregroundStyle(.secondary) }
            }
            RunTotals(activity: activity, track: track, scene: scene)
        }
        .padding(.horizontal, 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.summary")
    }

    private func retry(_ failure: RunLoadFailure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(hasLaps ? "Diagrams couldn’t load." : "Splits and diagrams couldn’t load.").fontWeight(.semibold)
            Text(failure.message).foregroundStyle(.secondary)
            if let retry = failure.retry {
                Button("Try again", action: retry).buttonStyle(.bordered).accessibilityIdentifier("detail.retry")
            }
        }
        .padding(.top, 18)
    }

    // ── Diagrams ──

    private var diagrams: [RunDiagram] {
        [
            RunDiagram(.pace, track?.paceChart, isLoading: isLoading && activity.secondsPerKilometre != nil,
                       summary: track?.elevation?.change.gradeAdjustedPace.map { "\(RunFormatting.pace($0.secondsPerKilometre)) grade-adjusted" }),
            RunDiagram(.heartRate, track?.heartRateChart, isLoading: isLoading && heartRate != nil, summary: heartRate),
            RunDiagram(.elevation, elevationChart, isLoading: isLoading && climb != nil, summary: climb)
        ].compactMap(\.self)
    }

    private var heartRate: String? {
        let values = [activity.metrics?.avgHeartRate.map { "\($0) avg" }, activity.metrics?.maxHeartRate.map { "\($0) max" }].compactMap(\.self)
        return values.isEmpty ? nil : values.joined(separator: " · ") + " bpm"
    }

    private var climb: String? {
        let values = [ActivityRecord.number(activity.elevationGain).map { "\(RunFormatting.elevation($0)) up" },
                      ActivityRecord.number(activity.elevationLoss).map { "\(RunFormatting.elevation($0)) down" }].compactMap(\.self)
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    /// From the track if there is one. The record keeps only the points that shape its route, so it can miss a hill on a straight road.
    private var elevationChart: RunChart? {
        if let chart = track?.elevationChart { return chart }
        let profile = activity.elevationProfile
        return RunChart(altitudes: [profile.map { ($0.metresAlong, $0.altitudeMetres) }], metres: profile.last?.metresAlong ?? 0)
    }

    // ── Details ──

    @ViewBuilder private var details: some View {
        if let notes = activity.description, !notes.isEmpty {
            section("Notes", "notes") { Text(notes).font(.subheadline) }
        }
        if !splits.isEmpty {
            RunSplits(rows: splits, pace: track?.paceChart.map { RunScale($0, .pace) }, stage: hasLaps ? .done : stage, elevationStage: stage,
                      note: (activity.laps?.count ?? 0) > Self.splitLimit ? "Only the first \(Self.splitLimit) splits are shown." : nil)
        }
        if let efforts = track?.bestEfforts, !efforts.isEmpty {
            section("Best efforts in this run", "bestEfforts") {
                ForEach(efforts, id: \.benchmark) { effort in
                    row(RunFormatting.benchmark(effort.benchmark), RunFormatting.duration(effort.elapsedSeconds))
                }
            }
        }
        if !facts.isEmpty {
            section("Details", "details") { ForEach(facts, id: \.title) { row($0.title, $0.value) } }
        }
    }

    private func section(_ title: String, _ identifier: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            rows()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.\(identifier)")
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).foregroundStyle(.primary).fontWeight(.medium).monospacedDigit() }.font(.subheadline)
    }

    private var hasLaps: Bool { !(activity.laps ?? []).isEmpty }

    private var splits: [RunSplitRow] {
        if let laps = activity.laps, !laps.isEmpty { return RunSplitRow.rows(laps.prefix(Self.splitLimit), track: track) }
        if let track { return RunSplitRow.rows(track) }
        return isLoading ? RunSplitRow.placeholders(activity) : []
    }

    private var facts: [(title: String, value: String)] {
        let metrics = activity.metrics, drawn = diagrams.map(\.measure)
        let onFoot = ["run", "walk", "hike"].contains(activity.sport)
        let device = [activity.device?.manufacturer, activity.device?.model].compactMap(\.self).filter { !$0.isEmpty }
        let services = (activity.sources ?? []).map { Self.serviceName($0.service) }
        let rows: [(String, String?)] = [
            ("Heart rate", drawn.contains(.heartRate) ? nil : heartRate),
            ("Elevation", drawn.contains(.elevation) ? nil : climb),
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
}
