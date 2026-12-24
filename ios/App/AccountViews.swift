import AuthenticationServices
import MapKit
import RecorderCore
import RunSpace
import SwiftUI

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
                if model.account == nil, !model.history.isEmpty {
                    Text("These are the runs on this iPhone. Sign in from Account to see the rest.")
                        .foregroundStyle(.secondary)
                } else if model.account == nil {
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

private extension ActivityRecord {
    var name: String {
        if let title, !title.isEmpty { return title }
        return sport == "run" ? "Outdoor run" : sport.replacingOccurrences(of: "_", with: " ").capitalized
    }

    var metres: Double? { distance.flatMap(Double.init) }
    var activeSeconds: Double? { (movingTime ?? elapsedTime).map(Double.init) }
    var secondsPerKilometre: Double? {
        guard let metres, let activeSeconds, metres > 0 else { return nil }
        return activeSeconds / metres * 1_000
    }
}

private struct HistoryActivity: View {
    let activity: ActivityRecord
    let isOnlyOnPhone: Bool
    private let route: [CLLocationCoordinate2D]

    init(activity: ActivityRecord, isOnlyOnPhone: Bool) {
        self.activity = activity
        self.isOnlyOnPhone = isOnlyOnPhone
        route = activity.route.map { .init(latitude: $0.latitude, longitude: $0.longitude) }.filter(CLLocationCoordinate2DIsValid)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if route.count > 1 {
                RunRouteMap(coordinates: [route], presentation: .preview)
                    .frame(height: 190)
                    .accessibilityIdentifier("history.route")
            } else {
                Label("No recorded route", systemImage: "location.slash")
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
                    if let start = activity.start {
                        Text(start, format: .dateTime.month().day().year().hour().minute())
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
                RunMetric(title: "Active time", value: RunFormatting.duration(activity.activeSeconds))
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
    @State private var loaded: SavedRunDetail?
    @State private var finished = false
    @State private var issue: String?
    @State private var attempt = 0
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var deleteIssue: String?
    @State private var uploadIssue: String?

    private var signedIn: Bool { account != nil && model.account == account }
    /// Signed out, a run on this iPhone can still be read. Another account's can't.
    private var isReadable: Bool { model.account == nil || model.account == account }
    private var isOnlyOnPhone: Bool { signedIn && model.history.contains { $0.run.key == run.key && $0.isOnlyOnPhone } }

    var body: some View {
        List {
            if isReadable {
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
                if isOnlyOnPhone { onlyOnPhoneSection }
                if let loaded {
                    RunDetailSections(detail: loaded.detail, savedRecording: loaded)
                } else {
                    summarySection
                    if let issue {
                        Section {
                            Text(issue).foregroundStyle(.secondary)
                            Button("Retry details") { attempt += 1 }
                        }
                    } else if finished {
                        Text("This run was saved by another app, so it has no Better Run recording.").foregroundStyle(.secondary)
                    } else {
                        ProgressView("Loading this run…")
                    }
                }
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
            if signedIn {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Delete run", systemImage: "trash", role: .destructive) { confirmingDelete = true }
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
            Text(isOnlyOnPhone
                 ? "Your account doesn’t list this run, so this iPhone may have the last copy. Deleting it can’t be undone."
                 : "This permanently removes the run and its recording from your account and this iPhone.")
        }
        .task(id: attempt) { await load() }
    }

    private var onlyOnPhoneSection: some View {
        Section {
            Label("Only on this iPhone", systemImage: "iphone").font(.headline)
            if let item = model.pendingForAccount.first(where: { $0.key == run.key }) {
                if let issue = model.runIssues[item.id] {
                    Text(issue).foregroundStyle(.secondary)
                    Button("Retry upload") { model.kick() }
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

    private var summarySection: some View {
        Section {
            RunMetricRow {
                RunMetric(title: "Distance", value: RunFormatting.distance(run.activity.metres))
                RunMetric(title: "Active time", value: RunFormatting.duration(run.activity.activeSeconds))
                RunMetric(title: "Average pace", value: RunFormatting.pace(run.activity.secondsPerKilometre))
            }
        } header: {
            if let start = run.activity.start { Text(start, format: .dateTime.month().day().hour().minute()) }
        }
    }

    private func load() async {
        guard isReadable, !finished else { return }
        issue = nil
        do {
            loaded = try await model.recordingDetail(run.key)
            finished = true
        } catch is CancellationError {
        } catch { issue = AccountModel.message(for: error) }
    }

    private func uploadAgain() async {
        uploadIssue = nil
        do { try await model.uploadAgain(run.key) } catch { uploadIssue = AccountModel.message(for: error) }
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
