import RunSpace
import SwiftUI
import TrackFiles

/// One run from the runner's account, whichever app recorded it.
struct SavedRunView: View {
    let model: AccountModel
    let run: RunSpace.Run
    let account: String?
    @Environment(\.dismiss) private var dismiss
    @State private var loaded: RunTrack?
    @State private var finished = false
    @State private var stage = RunLoadStage.opening
    @State private var failure: RunLoadFailure?
    @State private var attempt = 0
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var deleteIssue: String?
    @State private var uploadIssue: String?

    private var signedIn: Bool { account != nil && model.account == account }
    /// Signed out, a run on this iPhone can still be read. Another account's can't.
    private var isReadable: Bool { model.account == nil || model.account == account }
    private var canDelete: Bool { signedIn && !run.isPublic }
    /// The runner deleted the run, but the reply was lost. The app keeps trying.
    private var isWaitingToDelete: Bool { model.isDeleting(run) }
    private var isOnlyOnPhone: Bool { signedIn && model.history.contains { $0.run.key == run.key && $0.isOnlyOnPhone } }

    var body: some View {
        Group {
            if isReadable {
                RunPage(activity: run.activity, track: loaded, stage: expectsTrack && failure == nil ? stage : .done, failure: failure,
                        askToDelete: canDelete && !deleting ? { confirmingDelete = true } : nil) { messages }
            } else {
                ContentUnavailableView("Sign in to see this run.", systemImage: "person.crop.circle")
            }
        }
        .hidesTabBar()
        .task(id: attempt) { await load() }
        .task(id: attempt) { await trackLoading() }
    }

    private var messages: some View {
        VStack(alignment: .leading, spacing: 18) {
            if deleting {
                ProgressView("Deleting run…").padding(.top, 18)
            } else if isWaitingToDelete {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.deleteIssue(run) ?? "Your account hasn’t confirmed that this run is deleted. Better Run tries again by itself.")
                    Button("Try again now") { Task { await model.syncNow() } }
                }
                .padding(.top, 18)
            } else if let deleteIssue {
                VStack(alignment: .leading, spacing: 8) {
                    Text(deleteIssue)
                    Button("Try deleting again", role: .destructive) { confirmingDelete = true }
                }
                .padding(.top, 18)
            }
            if isOnlyOnPhone { onlyOnPhone.padding(.top, 18) }
        }
        .buttonStyle(.bordered)
        .alert("Delete this run?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete run", role: .destructive) { Task { await delete() } }
        } message: {
            Text(deleteConsequence)
        }
    }

    private var deleteConsequence: String {
        if isOnlyOnPhone {
            return "Your account doesn’t list this run, so this iPhone may have the last copy. Deleting it can’t be undone."
        }
        let removed = run.privateKeys.count == 1
            ? "This permanently removes the run and its track from your private runs and this iPhone."
            : "More than one app saved this run. This permanently removes all \(run.privateKeys.count) private copies and their tracks, also from this iPhone."
        return run.copies.contains(where: \.isPublic) ? removed + " Your public copy stays." : removed
    }

    private var onlyOnPhone: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Only on this iPhone", systemImage: "iphone").fontWeight(.semibold)
            if let item = model.uploads.first(where: { $0.key == run.key }) {
                if let issue = model.issue(for: item.id) {
                    Text(issue).foregroundStyle(.secondary)
                    Button("Retry upload") { Task { await model.syncNow() } }
                } else {
                    ProgressView("Uploading…")
                }
            } else {
                Text(uploadIssue ?? "This run isn’t in your account any more. It may have been deleted from another device.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Upload again") { Task { await uploadAgain() } }
                        .accessibilityIdentifier("run.uploadAgain")
                    Button("Delete run", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .disabled(deleting)
    }

    /// A track that hasn't arrived yet. Runs without one are complete already.
    private var expectsTrack: Bool { run.hasTrack && !finished }

    private func load() async {
        guard isReadable, expectsTrack else { return }
        failure = nil
        do {
            let result = try await model.track(for: run)
            withAnimation(.easeOut(duration: 0.25)) {
                loaded = result
                finished = true
            }
        } catch is CancellationError {
        } catch let error as TrackFileError {
            failure = RunLoadFailure(message: AccountMessage.open(error), retry: nil)
        } catch {
            failure = RunLoadFailure(message: AccountMessage.open(error)) { attempt += 1 }
        }
    }

    /// Shows placeholders only if the track isn't there almost at once, and says so if it takes a while.
    private func trackLoading() async {
        guard expectsTrack else { return }
        stage = .opening
        for (delay, next) in [(Duration.milliseconds(250), RunLoadStage.waiting), (.seconds(4), .slow)] {
            do { try await Task.sleep(for: delay) } catch { return }
            withAnimation(.easeOut(duration: 0.2)) { stage = next }
        }
    }

    private func uploadAgain() async {
        uploadIssue = nil
        do { try await model.uploadAgain(run.key) } catch { uploadIssue = AccountMessage.uploadAgain(error) }
    }

    private func delete() async {
        guard canDelete, !deleting else { return }
        deleting = true
        deleteIssue = nil
        defer { deleting = false }
        do {
            try await model.deleteRun(run)
            dismiss()
        } catch is CancellationError {
        } catch { deleteIssue = AccountMessage.delete(error) }
    }
}
