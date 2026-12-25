import RecorderCore
import SwiftUI

/// Start, Pause, Resume and Finish, in the drawer.
struct RecordingControls: View {
    let model: RunModel
    let showReview: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmStartWithoutBelt = false

    var body: some View {
        VStack(spacing: 12) {
            RunMetricRow {
                // A GPS fix gets too old to use without anything else changing.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    primary
                }
                if model.isInProgress {
                    finish.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: model.isInProgress)
            if model.snapshot?.issue != nil || (model.state == .finishing && !model.busy) || model.hasBacklog {
                RetrySaveButton(model: model)
            }
        }
        .alert("Heart-rate belt isn’t ready", isPresented: $confirmStartWithoutBelt) {
            Button("Start without heart rate") { model.startGPS() }
            Button("Wait", role: .cancel) {}
        } message: {
            Text("Wait for a live reading or start the run with GPS only.")
        }
    }

    private enum PrimaryAction: String {
        case start, pause, resume
    }

    private var primaryAction: PrimaryAction {
        if !model.isInProgress { return .start }
        return model.isPaused ? .resume : .pause
    }

    /// One button for the whole run, so it changes size and label in place.
    private var primary: some View {
        let action = primaryAction
        return Button { perform(action) } label: {
            HStack(spacing: 7) {
                if action != .start {
                    Image(systemName: action == .pause ? "pause.fill" : "play.fill").transition(.identity)
                }
                Text(title(action))
            }
            .contentTransition(.identity)
        }
        .buttonStyle(RecordActionStyle(onInstrument: true, minimumHeight: 64))
        .accessibilityIdentifier("record.\(action.rawValue)")
        .disabled(!canPerform(action))
    }

    private func title(_ action: PrimaryAction) -> String {
        switch action {
        case .start: model.capture.heartRateSnapshot.source == nil ? "Start without heart rate" : "Start"
        case .pause: "Pause"
        case .resume: "Resume"
        }
    }

    private func perform(_ action: PrimaryAction) {
        switch action {
        case .start:
            if model.capture.heartRateSnapshot.source == nil {
                model.startGPS()
            } else if model.capture.selectedSourceIsFresh {
                model.startSelected()
            } else {
                confirmStartWithoutBelt = true
            }
        case .pause: model.action(RecordingMessage.pause) { try await $0.pause() }
        case .resume: model.action(RecordingMessage.resume) { try await $0.resume() }
        }
    }

    private func canPerform(_ action: PrimaryAction) -> Bool {
        guard !model.isUnavailable else { return false }
        switch action {
        case .start: return model.state != .starting && model.capture.usableFix
        case .pause: return model.state != .finishing
        case .resume:
            if model.needsGPSToResume && !model.capture.usableFix { return false }
            if model.state == .reviewing && model.legacyHeartRate { return false }
            return !(model.hasBacklog && model.snapshot?.issue != nil)
        }
    }

    private var finish: some View {
        Button("Finish", systemImage: "flag.checkered") {
            if model.state == .reviewing {
                showReview()
            } else {
                model.action(RecordingMessage.finish) { try await $0.prepareReview() }
            }
        }
        .buttonStyle(RecordActionStyle(primary: model.legacyHeartRate, onInstrument: true, minimumHeight: 64))
        .accessibilityIdentifier("record.finish")
        .disabled(model.isUnavailable || model.state == .finishing)
    }
}

struct RetrySaveButton: View {
    let model: RunModel

    var body: some View {
        Button { model.retry() } label: {
            Label("Retry local save and retained data", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .accessibilityIdentifier("record.retry")
        .disabled(model.isUnavailable)
    }
}
