import SwiftUI

/// Everything that is wrong with the recording right now. It takes no space when nothing is.
struct RecordingNotices: View {
    let model: RunModel

    var body: some View {
        if let issue = model.issue { RecordingNotice(text: issue, color: .red) }
        if let issue = model.snapshot?.issue { RecordingNotice(text: RecordingMessage.unsaved(issue), color: .red) }
        if let failure = model.capture.locationFailure { RecordingNotice(text: RecordingMessage.location(failure), color: .orange) }
        if let issue = model.resultsIssue {
            VStack(alignment: .leading, spacing: 12) {
                RecordingNotice(text: issue, color: .orange)
                Button("Retry results") { model.retryResults() }
                    .buttonStyle(.bordered).controlSize(.large)
            }
        }
    }
}

struct RecordingNotice: View {
    let text: String
    let color: Color

    var body: some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.subheadline).foregroundStyle(color)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RunStyle.wash, in: RoundedRectangle(cornerRadius: 10))
    }
}
