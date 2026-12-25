import MapKit
import RunSpace
import SwiftUI
import TrackFiles

struct HistoryView: View {
    let model: AccountModel
    let runs: RunModel
    let signIn: () -> Void
    let showRecording: () -> Void

    var body: some View {
        List {
            if !model.unsynced.isEmpty {
                Section { UnsyncedRunsLink(model: model, runs: runs, signIn: signIn) }
                    .listRowBackground(RunStyle.wash)
            }
            if let issue = model.pendingIssue { Text(issue).foregroundStyle(.secondary) }
            Section {
                if model.account == nil, !model.history.isEmpty {
                    Text("These are the runs on this iPhone. Sign in to see the rest.")
                        .foregroundStyle(.secondary)
                    if model.isConfigured {
                        Button("Sign in", action: signIn).accessibilityIdentifier("history.signIn")
                    }
                } else if model.account == nil {
                    ContentUnavailableView {
                        Label("Your activities", systemImage: "figure.run")
                    } description: {
                        Text(model.isConfigured
                             ? "Sign in to see the runs saved in your account."
                             : "The Better Run server is not configured for this build.")
                    } actions: {
                        if model.isConfigured {
                            Button("Sign in", action: signIn)
                                .buttonStyle(.borderedProminent)
                                .tint(RunStyle.action)
                                .accessibilityIdentifier("history.signIn")
                        }
                    }
                    .listRowBackground(Color.clear)
                } else if let issue = model.historyIssue {
                    Text(issue).foregroundStyle(.secondary)
                    Button("Try again") { Task { await model.reloadHistory() } }
                } else if model.historyLoaded, model.history.isEmpty {
                    ContentUnavailableView {
                        Label("No saved runs yet", systemImage: "figure.run")
                    } description: {
                        Text("Your completed uploads will appear here.")
                    } actions: {
                        Button("Open Record", action: showRecording)
                            .buttonStyle(.borderedProminent)
                            .tint(RunStyle.action)
                    }
                    .listRowBackground(Color.clear)
                } else if model.history.isEmpty {
                    ProgressView("Loading activities…")
                        .listRowBackground(Color.clear)
                }
                ForEach(model.history, id: \.run.key) { entry in
                    NavigationLink {
                        SavedRunView(model: model, run: entry.run, account: model.account)
                    } label: {
                        HistoryActivity(activity: entry.run.activity, isOnlyOnPhone: entry.isOnlyOnPhone)
                    }
                    .buttonStyle(.plain)
                    .navigationLinkIndicatorVisibility(.hidden)
                    .listRowInsets(.init(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("history.run.\(entry.run.key)")
                }
                if model.missesPublicRuns {
                    Text("Your public activities couldn’t be loaded. Pull down to try again.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if model.historyCursor != nil {
                    Button("Load more runs") { Task { await model.loadMoreHistory() } }
                        .disabled(model.loadingHistory)
                }
            }
        }
        .navigationTitle("History")
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(RunStyle.background)
        .refreshable { await model.reloadHistory(); await model.syncNow() }
        .task(id: model.account) { await model.reloadHistory() }
    }

}

private struct HistoryActivity: View {
    let activity: ActivityRecord
    let isOnlyOnPhone: Bool
    private let route: [CLLocationCoordinate2D]

    init(activity: ActivityRecord, isOnlyOnPhone: Bool) {
        self.activity = activity
        self.isOnlyOnPhone = isOnlyOnPhone
        route = activity.coordinates
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if route.count > 1 {
                RunRouteMap(coordinates: [route], presentation: .preview)
                    .frame(height: 190)
                    .accessibilityIdentifier("history.route")
            } else {
                Label("No route", systemImage: "location.slash")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(RunStyle.routeSurface)
            }
            summary
        }
        .background(RunStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary, lineWidth: 1) }
        .contentShape(Rectangle())
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "figure.run")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(RunStyle.accent)
                    .frame(width: 42, height: 42)
                    .background(RunStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(activity.name).font(.title3.bold())
                    if let date = activity.dateText {
                        Text(date)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if isOnlyOnPhone {
                        // A Label here would take the list's wide icon spacing.
                        HStack(spacing: 6) {
                            Image(systemName: "iphone").accessibilityHidden(true)
                            Text("Only on this iPhone")
                        }
                        .font(.subheadline.weight(.medium)).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            RunMetricRow {
                RunMetric(title: "Distance", value: RunFormatting.distance(activity.metres))
                RunMetric(title: "Avg. pace", value: RunFormatting.pace(activity.secondsPerKilometre))
                RunMetric(title: activity.timeTitle, value: RunFormatting.duration(activity.activeSeconds))
            }
        }
        .padding(16)
    }
}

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
        List {
            if isReadable {
                if deleting || isWaitingToDelete || deleteIssue != nil {
                    Section {
                        if deleting {
                            ProgressView("Deleting run…")
                        } else if isWaitingToDelete {
                            Text(model.deleteIssue(run).map { "This run isn’t deleted yet. \($0)" }
                                 ?? "Your account hasn’t confirmed that this run is deleted. Better Run tries again by itself.")
                                .foregroundStyle(.secondary)
                            Button("Try again now") { Task { await model.syncNow() } }
                        } else if let deleteIssue {
                            Text(deleteIssue).foregroundStyle(.secondary)
                            Button("Try deleting again", role: .destructive) { confirmingDelete = true }
                        }
                    }
                }
                if isOnlyOnPhone { onlyOnPhoneSection }
                RunPage(activity: run.activity, track: loaded?.metrics,
                        stage: expectsTrack && failure == nil ? stage : .done, failure: failure)
            } else {
                Text("Sign in to see this run.")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(RunStyle.background)
        .listSectionSpacing(18)
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Better Run only reads public records, and signed out it only reads.
            if loaded != nil || canDelete {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let loaded { RunExportLink(track: loaded) }
                        if canDelete {
                            Button("Delete run", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Run actions")
                    .disabled(deleting)
                }
            }
        }
        .confirmationDialog("Delete this run?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete run", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteConsequence)
        }
        .task(id: attempt) { await load() }
        .task(id: attempt) { await trackLoading() }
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

    private var onlyOnPhoneSection: some View {
        Section {
            Label("Only on this iPhone", systemImage: "iphone").font(.headline)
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
                Button("Upload again") { Task { await uploadAgain() } }
                    .accessibilityIdentifier("run.uploadAgain")
                Button("Delete run", role: .destructive) { confirmingDelete = true }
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
            failure = RunLoadFailure(message: AccountModel.message(for: error), retry: nil)
        } catch {
            failure = RunLoadFailure(message: AccountModel.message(for: error)) { attempt += 1 }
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
        do { try await model.uploadAgain(run.key) } catch { uploadIssue = AccountModel.message(for: error) }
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
        } catch { deleteIssue = "Better Run couldn’t confirm that the run was deleted." }
    }
}
