import RecorderCore
import SwiftUI

/// A run in progress: its numbers, what is wrong with it, and Pause and Finish. Pulling the card up makes the numbers
/// grow with the finger, so they can be read at arm's length.
struct RunningCard: View {
    let model: RunModel
    /// The height it asks for when it is down.
    @Binding var height: CGFloat
    let screenHeight: CGFloat
    let review: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .title) private var textScale = 1
    @State private var currentHeight: CGFloat = 0
    @State private var noticesHeight: CGFloat = 0

    /// Status, one row of numbers and the buttons, with the space between them.
    private var lowered: CGFloat { 162 + 64 * textScale }
    private var mostNotices: CGFloat { max(60, screenHeight * 0.62 - lowered) }
    /// From 0 when the card is down to 1 a little before it reaches the top.
    private var pulled: Double {
        let full = min(690, screenHeight - 110)
        return currentHeight == 0 ? 0 : min(1, max(0, (currentHeight - height) / max(1, full - height)))
    }

    var body: some View {
        // GPS goes missing without anything else changing.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let stats = model.liveStats(at: context.date)
            if textSize.isAccessibilitySize {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        RunningStatus(model: model, showsHeartRate: true)
                        notices(at: context.date)
                        LiveNumberList(stats: stats)
                    }
                    .padding(.horizontal, 24).padding(.top, 28)
                }
                .safeAreaBar(edge: .bottom) { RunningControls(model: model, review: review) }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    RunningStatus(model: model, showsHeartRate: pulled < 0.5)
                    ScrollView { notices(at: context.date).padding(.top, noticesHeight > 0 ? 8 : 0) }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: min(mostNotices, noticesHeight > 0 ? noticesHeight + 8 : 0))
                    LiveNumbers(stats: stats, bpm: model.freshBPM, pulled: pulled, fullHeight: screenHeight - 292 - noticesHeight)
                        .padding(.top, 12)
                        .animation(.smooth(duration: 0.3), value: pulled)
                }
                .padding(.horizontal, 24).padding(.top, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .bottom) {
                    RunningControls(model: model, review: review).padding(.bottom, 24 + 14 * pulled)
                }
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { currentHeight = $0 }
        .onChange(of: textSize.isAccessibilitySize ? screenHeight * 0.55 : lowered + min(mostNotices, noticesHeight > 0 ? noticesHeight + 8 : 0), initial: true) {
            height = $1.rounded(.up)
        }
    }

    private func notices(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RecordingNotices(model: model)
            if model.hasBacklog {
                RecordingNotice(text: model.backlogExplanation)
            } else if model.capture.locationFailure == nil, model.hasLostGPS(at: date) {
                RecordingNotice(text: "No usable GPS signal. Distance and pace wait until it’s back.", icon: "location.slash.fill")
            }
            if model.snapshot?.issue != nil || (model.state == .finishing && !model.busy) || model.hasBacklog {
                RetrySaveButton(model: model)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noticesHeight = $0 }
    }
}

private struct RunningStatus: View {
    let model: RunModel
    let showsHeartRate: Bool

    var body: some View {
        HStack {
            if model.isPaused {
                Label("Paused", systemImage: "pause.fill").foregroundStyle(.black)
                    .padding(.horizontal, 12).frame(minHeight: 30).background(RunStyle.pause, in: Capsule())
                    .transition(.scale(0.8, anchor: .leading).combined(with: .opacity))
            } else {
                Text(model.state == .finishing ? "Finishing…" : "Running").transition(.opacity)
            }
            Spacer()
            HStack(spacing: 5) {
                if let heartRate = model.liveHeartRate {
                    Image(systemName: "heart.fill").accessibilityHidden(true)
                    Text(heartRate).monospacedDigit().accessibilityLabel("Heart rate, \(heartRate)")
                } else {
                    Text("GPS only").foregroundStyle(.secondary)
                }
            }
            .opacity(showsHeartRate ? 1 : 0)
            .accessibilityHidden(!showsHeartRate)
        }
        .font(.headline)
        .frame(minHeight: 30)
        .animation(.smooth, value: showsHeartRate)
        .animation(.smooth, value: model.isPaused)
    }
}

private struct RunningControls: View {
    let model: RunModel
    let review: () -> Void

    var body: some View {
        let isPaused = model.isPaused
        GlassButtonRow {
            GlassButton(title: isPaused ? "Resume" : "Pause", icon: isPaused ? "play.fill" : "pause.fill", isMain: true) {
                if isPaused {
                    model.action(RecordingMessage.resume) { try await $0.resume() }
                } else {
                    model.action(RecordingMessage.pause) { try await $0.pause() }
                }
            }
            .accessibilityIdentifier(isPaused ? "record.resume" : "record.pause")
            .disabled(model.isUnavailable || !(isPaused ? canResume : model.state == .recording))
            GlassButton(title: "Finish", icon: "flag.checkered") {
                if model.state == .reviewing {
                    review()
                } else {
                    model.action(RecordingMessage.finish) { try await $0.prepareReview() }
                }
            }
            .accessibilityIdentifier("record.finish")
            .disabled(model.isUnavailable || model.state == .finishing)
        }
    }

    private var canResume: Bool {
        if model.needsGPSToResume && !model.capture.usableFix { return false }
        if model.state == .reviewing && model.legacyHeartRate { return false }
        return !(model.hasBacklog && model.snapshot?.issue != nil)
    }
}
