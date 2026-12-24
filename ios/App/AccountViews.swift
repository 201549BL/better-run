import AuthenticationServices
import MapKit
import RecorderCore
import RunSpace
import SwiftUI
import TrackFiles

struct HistoryView: View {
    let model: AccountModel
    let showAccount: () -> Void
    let showRecording: () -> Void

    var body: some View {
        List {
            if !model.pendingForAccount.isEmpty {
                Section("Pending upload") {
                    ForEach(model.pendingForAccount) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.startedAt, format: .dateTime.month().day().hour().minute())
                            Text(model.runIssues[item.id] ?? "Waiting for your account to confirm the save.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Button("Retry uploads") { model.kick() }
                }
            }
            if let issue = model.pendingIssue { Text(issue).foregroundStyle(.secondary) }
            Section {
                if model.account == nil {
                    ContentUnavailableView {
                        Label("Your activities", systemImage: "figure.run")
                    } description: {
                        Text("Sign in from Account to see your saved runs.")
                    } actions: {
                        Button("Open Account", action: showAccount)
                            .buttonStyle(.borderedProminent)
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
                    }
                    .listRowBackground(Color.clear)
                } else if model.history.isEmpty {
                    ProgressView("Loading activities…")
                        .listRowBackground(Color.clear)
                }
                ForEach(model.history, id: \.key) { run in
                    NavigationLink {
                        SavedRunView(model: model, run: run, account: model.account)
                    } label: {
                        HistoryActivity(activity: run.activity)
                    }
                    .buttonStyle(.plain)
                    .navigationLinkIndicatorVisibility(.hidden)
                    .listRowInsets(.init(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("history.run.\(run.key)")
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
        .refreshable { await model.reloadHistory(); await model.refreshPending(); model.kick() }
        .task(id: model.account) { await model.reloadHistory() }
    }

}

private struct HistoryActivity: View {
    let activity: ActivityRecord
    private let route: [CLLocationCoordinate2D]

    init(activity: ActivityRecord) {
        self.activity = activity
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

struct AccountView: View {
    let model: AccountModel
    @AppStorage("atprotoHandle") private var handle = ""
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var selectedImport: RunRecord?

    var body: some View {
        List {
            Section {
                if model.account != nil {
                    Label(model.owner?.handle ?? "Signed in", systemImage: "person.crop.circle.badge.checkmark")
                    Button("Sign out") { Task { await model.signOut() } }
                        .disabled(model.accountBusy)
                } else if model.isConfigured {
                    TextField("Handle, like name.bsky.social", text: $handle)
                        .textContentType(.username)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(signIn)
                        .accessibilityIdentifier("account.handle")
                    Button(action: signIn) {
                        if model.accountBusy { ProgressView().accessibilityLabel("Signing in") } else { Text("Sign in") }
                    }
                    .disabled(model.accountBusy || handle.isEmpty)
                    .accessibilityIdentifier("account.signIn")
                } else {
                    Text("The Better Run server is not configured for this build.").foregroundStyle(.secondary)
                }
                if let issue = model.accountIssue { Text(issue).foregroundStyle(.secondary) }
            } footer: {
                if model.isConfigured {
                    Text("Better Run uses your Bluesky or other AT Protocol account. Your runs are stored in its private space, not on a Better Run server. They stay there if you sign out. This iPhone keeps a copy too.")
                }
            }
            if !model.unassigned.isEmpty {
                Section {
                    Text(model.account == nil
                         ? "Sign in, then choose which recordings to add to History."
                         : "Choose which recordings to add to History.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(model.unassigned, id: \.id) { run in
                        Button {
                            selectedImport = run
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(run.startedAt, format: .dateTime.month().day().hour().minute())
                                Text(model.runIssues[run.id] ?? "Import to this account")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(model.account == nil)
                    }
                } header: {
                    Text("Recordings on this iPhone")
                }
            }
        }
        .navigationTitle("Account")
        .task(id: model.account) { await model.refreshPending() }
        .confirmationDialog("Import this recording to your signed-in account?", isPresented: Binding(
            get: { selectedImport != nil },
            set: { if !$0 { selectedImport = nil } }
        ), titleVisibility: .visible, presenting: selectedImport) { run in
            Button("Import run") { Task { await model.importRun(run) } }
        }
    }

    private func signIn() {
        let webAuthentication = webAuthentication
        Task {
            await model.signIn(handle: handle) { page, callback in
                guard let host = callback.host() else { throw CancellationError() }
                return try await webAuthentication.authenticate(using: page, callback: .https(host: host, path: callback.path()),
                                                                additionalHeaderFields: [:])
            }
        }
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

    private var signedIn: Bool { account != nil && model.account == account }

    var body: some View {
        List {
            if signedIn {
                if deleting || deleteIssue != nil {
                    Section {
                        if deleting {
                            ProgressView("Deleting run…")
                        } else if let deleteIssue {
                            Text(deleteIssue).foregroundStyle(.secondary)
                            Button("Try deleting again", role: .destructive) { confirmingDelete = true }
                        }
                    }
                }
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
            // Better Run only reads public records, so there may be nothing to do with one.
            if signedIn, loaded != nil || !run.isPublic {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let loaded { RunExportLink(track: loaded) }
                        if !run.isPublic {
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
            Text("This permanently removes the run and its track from your private runs and this iPhone.")
        }
        .task(id: attempt) { await load() }
        .task(id: attempt) { await trackLoading() }
    }

    /// A track that hasn't arrived yet. Runs without one are complete already.
    private var expectsTrack: Bool { run.hasTrack && !finished }

    private func load() async {
        guard signedIn, expectsTrack else { return }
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

    private func delete() async {
        guard signedIn, !deleting else { return }
        deleting = true
        deleteIssue = nil
        defer { deleting = false }
        do {
            try await model.deleteRun(run.key)
            dismiss()
        } catch is CancellationError {
        } catch { deleteIssue = "Better Run couldn’t confirm that the run was deleted." }
    }
}
