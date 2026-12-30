import RecorderCore
import SwiftUI

/// A run that stopped without the runner finishing it. They can resume it, review what was recorded, or discard it.
struct InterruptedRunView: View {
    let model: RunModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize = 72
    @State private var confirmDiscard = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                recorded
                RecordingNotices(model: model)
                if dynamicTypeSize.isAccessibilitySize { controls }
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 12) { controls }
                    .padding(16)
                    .background(RunStyle.background)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { DiagnosticsLink(model: model) }
        }
        .alert("Discard this interrupted recording?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) {}
            Button("Discard interrupted recording", role: .destructive) {
                model.action(RecordingMessage.discard) { try await $0.discard() }
            }
        } message: {
            Text("It will leave recovery and will not appear in saved history. Raw evidence remains in local storage.")
        }
    }

    private var recorded: some View {
        VStack(alignment: .leading, spacing: 24) {
            Label(model.hasBacklog ? "Capture stopped" : "Recording interrupted", systemImage: "exclamationmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RunStyle.wash, in: Capsule())
                .accessibilityIdentifier("record.state")
                .accessibilityValue(model.state?.rawValue ?? "")
            VStack(spacing: 8) {
                RunEyebrow(title: "Active time")
                Text(RunFormatting.duration(model.snapshot?.liveActiveSeconds))
                    .font(.system(size: timerSize, weight: .bold, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                    .accessibilityIdentifier("record.duration")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            RunMetricRow {
                RunMetric(title: "Distance", value: RunFormatting.distance(model.liveSummary?.distanceMetres ?? model.committedDistanceMetres))
                RunMetric(title: "Average pace", value: RunFormatting.pace(model.liveSummary?.secondsPerKilometre))
            }
            .runCard()
            Divider()
            TimelineView(.periodic(from: .now, by: 1)) { _ in heartRate }
            Text(model.hasBacklog ? model.backlogExplanation
                 : "Capture is stopped at the last durable checkpoint. Resume or review the recorded portion. Missing time stays a gap.")
                .font(.subheadline).foregroundStyle(.orange)
            ForEach(timingIssues, id: \.self) { issue in
                Text(RunFormatting.issue(issue)).font(.caption).foregroundStyle(.orange)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 24) {
                    LabeledContent("GPS feed", value: RunFormatting.gpsStatus(model.snapshot?.lastGPS, at: context.date))
                        .font(.subheadline)
                        .padding(.vertical, 14)
                        .accessibilityIdentifier("record.gps")
                    if !model.capture.usableFix { FindGPSButton(model: model, date: context.date) }
                }
            }
            Text("Distance updates as data is saved locally. Missing sensor coverage stays a gap.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var heartRate: some View {
        RunMetricRow {
            RunMetric(title: "Heart rate now", value: model.liveHeartRate ?? "GPS only")
            VStack(alignment: .leading, spacing: 6) {
                Text("Heart-rate source").font(.caption).foregroundStyle(.secondary)
                Text(model.snapshot?.run?.heartRate.source?.name ?? "GPS only")
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var timingIssues: [RunMetricsIssue] {
        guard let run = model.snapshot?.run, let metrics = model.currentMetrics, RunRevision(run).matches(metrics.source) else { return [] }
        return [.invalidTiming, .ambiguousClock].filter { metrics.issues.contains($0) }
    }

    @ViewBuilder private var controls: some View {
        if model.legacyHeartRate {
            Text("This run used legacy HealthKit heart rate. Save its recorded portion, then start a new Bluetooth recording.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { _ in resume }
        }
        Button("Review recorded portion", systemImage: "flag.checkered") {
            model.action(RecordingMessage.finish) { try await $0.prepareReview() }
        }
        .buttonStyle(RecordActionStyle(primary: model.legacyHeartRate))
        .accessibilityIdentifier("record.finish")
        .disabled(model.isUnavailable)
        if model.snapshot?.issue != nil || model.hasBacklog { RetrySaveButton(model: model) }
        Button("Discard interrupted recording", role: .destructive) { confirmDiscard = true }
            .frame(minHeight: 44)
            .disabled(model.isUnavailable)
        if model.busy { ProgressView("Working on the recording…").font(.caption) }
    }

    private var resume: some View {
        Button("Resume interrupted run", systemImage: "play.fill") {
            model.action(RecordingMessage.resume) { try await $0.resume() }
        }
        .buttonStyle(RecordActionStyle())
        .accessibilityIdentifier("record.resume")
        .disabled(model.isUnavailable || !model.capture.usableFix || (model.hasBacklog && model.snapshot?.issue != nil))
    }
}
