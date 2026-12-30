import RecorderCore
import SwiftUI

/// Finds a heart-rate belt, shows that it works, or forgets it.
struct BeltPicker: View {
    let model: RunModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let snapshot = model.capture.heartRateSnapshot
        NavigationStack {
            List {
                if let issue = model.issue { RecordingNotice(text: issue, isFailure: true) }
                if let problem = snapshot.problem { RecordingNotice(text: RecordingMessage.heartRate(problem)) }
                if let source = snapshot.source {
                    selected(source)
                } else if snapshot.phase == .browsing {
                    nearby(snapshot.candidates)
                } else {
                    Section {
                        if snapshot.phase == .waiting { ProgressView("Waiting for Bluetooth…") } else { findBelts("Find heart-rate belts") }
                    } footer: {
                        Text("Wear your belt in open connection mode.")
                    }
                }
            }
            .navigationTitle("Heart-rate belt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }.accessibilityIdentifier("belt.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func selected(_ source: CaptureSource) -> some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                LabeledContent {
                    Text(model.beltStatus).monospacedDigit()
                } label: {
                    Label(source.name, systemImage: "heart.fill")
                }
            }
        }
        Section {
            findBelts("Choose a different belt")
            Button("Forget belt", role: .destructive) {
                model.action(RecordingMessage.belt) { _ in try model.capture.forgetHeartRateBelt() }
            }
            .disabled(model.isUnavailable)
        }
    }

    private func nearby(_ candidates: [HeartRateLinkSnapshot.Candidate]) -> some View {
        Section {
            if candidates.isEmpty { ProgressView("Looking for nearby belts…") }
            ForEach(candidates) { candidate in
                Button {
                    model.action(RecordingMessage.belt) { _ in try model.capture.previewHeartRate(candidate.source) }
                } label: {
                    LabeledContent {
                        Text("Connect").foregroundStyle(RunStyle.accent)
                    } label: {
                        Text(candidate.source.name).foregroundStyle(Color.primary)
                        if candidates.filter({ $0.source.name == candidate.source.name }).count > 1 {
                            Text(candidate.source.id.suffix(8)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(model.isUnavailable)
            }
        } header: {
            Text("Nearby belts")
        } footer: {
            Text("Wear your belt and switch it to open connection mode.")
        }
    }

    private func findBelts(_ title: String) -> some View {
        Button(title) {
            model.action(RecordingMessage.belt) { _ in model.capture.prepareLocation(); try model.capture.browseHeartRate() }
        }
        .disabled(model.isUnavailable)
    }
}

extension RunModel {
    /// The chosen belt before a run.
    var beltStatus: String {
        let snapshot = capture.heartRateSnapshot
        if let bpm = freshBPM { return RunFormatting.bpm(bpm) }
        guard snapshot.source != nil else { return "No belt" }
        if snapshot.problem != nil { return "Not connected" }
        return snapshot.phase == .listening ? "Waiting for a reading" : "Connecting…"
    }
}
