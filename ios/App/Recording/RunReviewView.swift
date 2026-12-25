import RecorderCore
import SwiftUI

/// A finished run before it is saved. The runner can save it, discard it or go back to it.
struct RunReviewView: View {
    let model: RunModel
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
