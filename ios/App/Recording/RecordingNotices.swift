import SwiftUI

/// Everything that is wrong with the recording right now. It takes no space when nothing is.
struct RecordingNotices: View {
    let model: RunModel

    var body: some View {
        if let issue = model.issue { RecordingNotice(text: issue, isFailure: true) }
        if let issue = model.snapshot?.issue { RecordingNotice(text: RecordingMessage.unsaved(issue), isFailure: true) }
        if let failure = model.capture.locationFailure { RecordingNotice(text: RecordingMessage.location(failure), icon: "location.slash.fill") }
        if let issue = model.resultsIssue {
            RecordingNotice(text: issue)
            Button("Retry results") { model.retryResults() }.buttonStyle(.bordered)
        }
    }
}

struct RecordingNotice: View {
    let text: String
    var icon = "exclamationmark.circle.fill"
    /// Something didn't happen or isn't saved. Otherwise it is something to know.
    var isFailure = false

    var body: some View {
        Label(text, systemImage: icon)
            .labelIconToTitleSpacing(8)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isFailure ? RunStyle.failure : RunStyle.warning)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RetrySaveButton: View {
    let model: RunModel

    var body: some View {
        Button { model.retry() } label: {
            Label("Retry saving", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityIdentifier("record.retry")
        .disabled(model.isUnavailable)
    }
}
