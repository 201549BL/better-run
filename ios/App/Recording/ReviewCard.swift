import RecorderCore
import SwiftUI

/// A finished run before it is saved, and just after. The runner saves it, discards it or goes back to it.
struct ReviewCard: View {
    let model: RunModel
    let scene: MapScene
    let place: CardPlace
    let isSaved: Bool
    @Binding var detail: RunDetail?
    @Binding var heights: OverviewHeights
    /// Leaves the saved run.
    let done: () -> Void
    @State private var issue: String?
    @State private var asksToDiscard = false

    var body: some View {
        Group {
            if let detail {
                RunOverview(activity: detail.activity, track: detail.track.metrics, scene: scene, place: place, heights: $heights, hasButtons: true) { messages }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if issue == nil { ProgressView("Loading this run…") }
                        messages
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24).padding(.top, 60)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .safeAreaBar(edge: .bottom) { buttons }
        .ignoresSafeArea(edges: .bottom)
        .task(id: isSaved ? nil : model.snapshot?.run.map(RunRevision.init)) { await load() }
        .alert("Discard this run?", isPresented: $asksToDiscard) {
            Button("Cancel", role: .cancel) {}
            Button("Discard run", role: .destructive) {
                model.action(RecordingMessage.discard) { try await $0.discard() }
            }
        } message: {
            Text("This run won’t appear in History.")
        }
    }

    @ViewBuilder private var messages: some View {
        if isSaved {
            Label("Saved on this iPhone", systemImage: "checkmark.circle.fill")
                .labelIconToTitleSpacing(6)
                .foregroundStyle(.secondary).padding(.top, 14)
                .accessibilityIdentifier("record.saved")
        }
        if let failure = model.issue ?? model.snapshot?.issue.map(RecordingMessage.unsaved) {
            RecordingNotice(text: failure, isFailure: true).padding(.top, 14)
        }
        if let issue {
            RecordingNotice(text: issue, isFailure: true).padding(.top, 14)
            Button("Retry details") { Task { await load() } }.buttonStyle(.bordered)
        }
    }

    private var buttons: some View {
        GlassButtonRow {
            if isSaved {
                GlassButton(title: "Done", isMain: true, action: done)
                    .accessibilityIdentifier("record.done")
            } else {
                GlassButton(title: "Discard") { asksToDiscard = true }
                    .accessibilityIdentifier("record.discard")
                GlassButton(title: "Save", isMain: true) { model.action(RecordingMessage.save) { try await $0.finish() } }
                    .accessibilityIdentifier("record.save")
            }
        }
        .disabled(model.busy && !isSaved)
        .padding(.top, 12).padding(.bottom, place == .full ? 38 : 24)
    }

    private func load() async {
        guard !isSaved, let run = model.snapshot?.run else { return }
        issue = nil
        do {
            let result = try await model.detail(run.id, reusing: detail)
            guard !Task.isCancelled, model.snapshot?.run?.id == run.id, model.state == .reviewing, let result else { return }
            detail = result
        } catch {
            guard !Task.isCancelled else { return }
            issue = RecordingMessage.details(error)
        }
    }
}
