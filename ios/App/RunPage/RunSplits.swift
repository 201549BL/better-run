import SwiftUI
import CoreLocation
import RecorderCore
import RunSpace

struct RunReviewView: View {
    @Bindable var model: RunModel
    let run: RunRecord
    @Environment(\.dismiss) private var dismiss
    @State private var detail: RunDetail?
    @State private var issue: String?
    @State private var confirmDiscard = false

    var body: some View {
        List {
            if let failure = model.issue ?? model.snapshot?.issue.map(RecordingMessage.unsaved) {
                Text(failure).foregroundStyle(.red)
            }
            if let detail {
                RunPage(activity: detail.activity, track: detail.track.metrics)
            } else if issue == nil {
                ProgressView("Loading this run…")
            }
            if let issue {
                Section {
                    Text(issue).foregroundStyle(.red)
                    Button("Retry details") { Task { await load() } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(RunStyle.background)
        .listSectionSpacing(18)
        .navigationTitle("Review run")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back to run") { dismiss() }
                    .disabled(model.busy)
                    .accessibilityIdentifier("record.review.back")
            }
            if let detail {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        RunExportLink(track: detail.track)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Run actions")
                    .accessibilityIdentifier("detail.actions")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            RunMetricRow {
                Button("Discard", role: .destructive) { confirmDiscard = true }
                    .buttonStyle(RecordActionStyle(primary: false))
                    .accessibilityIdentifier("record.discard")
                Button("Save") { model.action(RecordingMessage.save) { try await $0.finish() } }
                    .buttonStyle(RecordActionStyle())
                    .accessibilityIdentifier("record.save")
            }
            .disabled(model.busy)
            .padding(16)
            .background(RunStyle.background)
        }
        .task(id: RunRevision(run)) { await load() }
        .alert("Discard this run?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) {}
            Button("Discard run", role: .destructive) {
                model.action(RecordingMessage.discard) { try await $0.discard() }
            }
        } message: {
            Text("This run won’t appear in History.")
        }
    }

    private func load() async {
        issue = nil
        do {
            let result = try await model.detail(run.id, reusing: detail)
            guard !Task.isCancelled, model.snapshot?.run?.id == run.id,
                  model.snapshot?.run?.state == .reviewing, let result else { return }
            detail = result
        } catch {
            guard !Task.isCancelled else { return }
            issue = RecordingMessage.details(error)
        }
    }
}

struct RunExportLink: View {
    let track: RunTrack

    var body: some View {
        ShareLink(item: track.exportURL) { Label("Export \(track.formatName)", systemImage: "square.and.arrow.up") }
            .accessibilityIdentifier("detail.export")
    }
}

struct RunHeadlineSection: View {
    let activity: ActivityRecord
    let track: TrackMetrics?
    @State private var showExpandedRoute = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 20) {
                route
                VStack(alignment: .leading, spacing: 8) {
                    if let date = activity.dateText {
                        Text(date).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(activity.name).font(.largeTitle.weight(.heavy)).accessibilityAddTraits(.isHeader)
                }
                RunMetricRow {
                    RunMetric(title: "Distance", value: RunFormatting.distance(activity.metres))
                    RunMetric(title: "Avg. pace", value: RunFormatting.pace(activity.secondsPerKilometre))
                    RunMetric(title: activity.timeTitle, value: RunFormatting.duration(activity.activeSeconds))
                }
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.summary")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .sheet(isPresented: $showExpandedRoute) { expandedRoute }
        }
    }

    /// The record's route is one line. A track also knows where the run was paused or lost GPS.
    private var coordinates: [[CLLocationCoordinate2D]] {
        if let segments = track?.routeSegments, !segments.isEmpty {
            return segments.map { $0.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } }
        }
        let route = activity.coordinates
        return route.count > 1 ? [route] : []
    }

    private var route: some View {
        VStack(alignment: .leading, spacing: 12) {
            if coordinates.isEmpty {
                ContentUnavailableView("No route", systemImage: "location.slash", description: Text("This run doesn’t include a route."))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button {
                    showExpandedRoute = true
                } label: {
                    Label("Explore route", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .frame(height: 220)
                        .contentShape(Rectangle())
                        .background {
                            RunRouteMap(coordinates: coordinates, presentation: .preview)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Explore recorded route")
                .accessibilityIdentifier("detail.expandRoute")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.route")
    }

    private var expandedRoute: some View {
        NavigationStack {
            RunRouteMap(coordinates: coordinates, presentation: .explore)
                .frame(maxHeight: .infinity)
                .navigationTitle("Route")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showExpandedRoute = false }
                    }
                }
        }
    }
}

/// How long a run's track has been loading. Fast loads finish in `opening`, before any placeholder shows.
enum RunLoadStage { case opening, waiting, slow, done }

struct RunSplitRow {
    let title: String
    var distance = "No distance"
    var time = "0:00:00"
    var pace = "0:00 /km"
    var climb: (text: String, spoken: String)?
    var gradeAdjustedPace: String?
    var heartRate: String?
    var paceFraction: Double?

    /// Splits as the record lists them. These can be any length, including rests with no distance.
    static func rows(_ laps: some Collection<ActivityRecord.Lap>, track: TrackMetrics? = nil) -> [RunSplitRow] {
        // Laps that are plain kilometres line up with the track's own splits, which know more about each one.
        let details = track.map { track in
            track.splits.count == laps.count && zip(track.splits, laps).allSatisfy { split, lap in
                abs(split.distanceMetres - (ActivityRecord.number(lap.distance) ?? 0)) <= 10
            } ? rows(track) : []
        } ?? []
        let paces = laps.map { ActivityRecord.pace(metres: ActivityRecord.number($0.distance), seconds: $0.seconds) }
        let slowest = paces.lazy.compactMap(\.self).max() ?? 0
        return zip(laps, paces).enumerated().map { index, item in
            let (lap, pace) = item
            var row = RunSplitRow(title: title(index + 1), time: RunFormatting.duration(lap.seconds),
                                  pace: pace.map { RunFormatting.pace($0) } ?? "",
                                  heartRate: lap.avgHeartRate.map { RunFormatting.bpm(Double($0)) },
                                  paceFraction: slowest > 0 ? pace.map { $0 / slowest } : nil)
            if let metres = ActivityRecord.number(lap.distance) { row.distance = RunFormatting.distance(metres) }
            if let gain = ActivityRecord.number(lap.elevationGain) {
                row.climb = ("+\(RunFormatting.elevation(gain))", "Climb \(RunFormatting.elevation(gain))")
            }
            if !details.isEmpty {
                row.climb = details[index].climb ?? row.climb
                row.gradeAdjustedPace = details[index].gradeAdjustedPace
            }
            return row
        }
    }

    /// Kilometre splits worked out from a track, or none if it measured no distance.
    static func rows(_ track: TrackMetrics) -> [RunSplitRow] {
        guard track.splits.contains(where: { $0.distanceMetres > 0 }) else { return [] }
        let slowest = track.splits.compactMap(\.secondsPerKilometre).max() ?? 0
        return track.splits.map { split in
            let elevation = track.elevation?.splits[split.ordinal]
            return RunSplitRow(
                title: title(split.ordinal),
                distance: split.distanceMetres > 0 ? RunFormatting.distance(split.distanceMetres) : "No distance",
                time: RunFormatting.duration(split.activeSeconds),
                pace: split.secondsPerKilometre.map { RunFormatting.pace($0) } ?? "",
                climb: elevation.map {
                    let gain = RunFormatting.elevation($0.gainMetres), loss = RunFormatting.elevation($0.lossMetres)
                    return ("+\(gain) / −\(loss)", "Estimated climb \(gain), descent \(loss)")
                },
                gradeAdjustedPace: elevation?.gradeAdjustedPace.map { RunFormatting.pace($0.secondsPerKilometre) },
                heartRate: track.splitHeartRates[split.ordinal].map { RunFormatting.bpm($0.averageBPM) },
                paceFraction: slowest > 0 ? split.secondsPerKilometre.map { $0 / slowest } : nil)
        }
    }

    /// The rows a track of this run should give, sized like the real ones. Only their titles and distances are meant to be read.
    static func placeholders(_ activity: ActivityRecord) -> [RunSplitRow] {
        // Any app can write any distance.
        guard let metres = activity.metres, metres > 0, metres < 1_000_000 else { return [] }
        let whole = Int(metres / 1_000), rest = metres - Double(whole) * 1_000
        let distances = Array(repeating: 1_000.0, count: whole) + (rest > 0 ? [rest] : [])
        let hasElevation = activity.elevationGain != nil
        return distances.enumerated().map { index, metres in
            RunSplitRow(title: title(index + 1), distance: RunFormatting.distance(metres),
                        climb: hasElevation ? ("+00 m / −00 m", "") : nil, gradeAdjustedPace: hasElevation ? "0:00 /km" : nil,
                        heartRate: activity.metrics?.avgHeartRate == nil ? nil : "000 bpm", paceFraction: 0)
        }
    }

    private static func title(_ ordinal: Int) -> String { "Split \(ordinal)" }
}

struct RunSplitsSection: View {
    let rows: [RunSplitRow]
    var stage = RunLoadStage.done
    var note: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Split")
                    Spacer()
                    Text("Time")
                }.font(.caption).foregroundStyle(.secondary)
                ForEach(rows.indices, id: \.self) { index in
                    row(rows[index])
                    if index != rows.indices.last { Divider() }
                }
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.splits")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } header: {
            HStack {
                Text("Splits")
                Spacer()
                if stage == .slow { Text("Still downloading…").font(.caption) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stage == .done ? "Splits" : "Splits, loading")
            .accessibilityAddTraits(.isHeader)
        }
    }

    private func row(_ split: RunSplitRow) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(split.title).font(.subheadline.weight(.semibold))
                Spacer()
                value(split.time).monospacedDigit()
            }
            HStack {
                Text(split.distance)
                Spacer()
                value(split.pace).fontWeight(.semibold).foregroundStyle(.primary)
            }.font(.subheadline).foregroundStyle(.secondary)
            if let climb = split.climb {
                Label { value(climb.text) } icon: { Image(systemName: "mountain.2") }
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel(climb.spoken)
                    .accessibilityHidden(stage != .done)
            }
            if let pace = split.gradeAdjustedPace {
                LabeledContent("Grade-adjusted pace") { value(pace) }.font(.subheadline)
            }
            if let heartRate = split.heartRate {
                LabeledContent("Average heart rate") { value(heartRate) }.font(.subheadline)
            }
            if let fraction = split.paceFraction {
                ProgressView(value: fraction)
                    .tint(stage == .done ? RunStyle.accent : .clear)
                    .padding(.vertical, 4)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private func value(_ text: String) -> some View {
        if stage == .done {
            Text(text)
        } else {
            LoadingValue(text: text).opacity(stage == .opening ? 0 : 1)
        }
    }
}

private struct Pulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .phaseAnimator(reduceMotion ? [1] : [1, 0.45]) { bar, opacity in
                bar.opacity(opacity)
            } animation: { _ in .easeInOut(duration: 0.8) }
            .accessibilityHidden(true)
    }
}

/// A gently pulsing bar the size of the text it stands in for.
struct LoadingValue: View {
    let text: String

    var body: some View { Text(text).redacted(reason: .placeholder).modifier(Pulse()) }
}

struct LoadingChart: View {
    var body: some View { RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)).modifier(Pulse()) }
}
