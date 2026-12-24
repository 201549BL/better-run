import RecorderCore
import SwiftUI

/// The one row that History and Account show for runs that are only on this iPhone.
struct UnsyncedRunsLink: View {
    let model: AccountModel
    let runs: RunModel
    let signIn: () -> Void

    var body: some View {
        NavigationLink {
            UnsyncedRunsView(model: model, runs: runs, signIn: signIn)
        } label: {
            LabeledContent {
                Text(model.unsynced.count, format: .number)
            } label: {
                Label("Not synced", systemImage: "iphone")
            }
        }
        .accessibilityIdentifier("unsynced.open")
    }
}

struct UnsyncedRunsView: View {
    let model: AccountModel
    let runs: RunModel
    let signIn: () -> Void

    var body: some View {
        List {
            if model.unsynced.isEmpty {
                ContentUnavailableView("Every run is synced", systemImage: "checkmark.circle")
                    .listRowBackground(Color.clear)
            } else {
                actions
                Section {
                    ForEach(model.unsynced) { item in
                        NavigationLink {
                            UnsyncedRunView(model: model, runs: runs, item: item)
                        } label: {
                            row(item)
                        }
                        .accessibilityIdentifier("unsynced.run")
                    }
                }
            }
        }
        .navigationTitle("Not synced")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.unsynced.map { RunRevision($0.run) }) {
            await runs.refreshHistory()
            for item in model.unsynced where !Task.isCancelled { await runs.loadSummary(for: item.run) }
        }
        .refreshable { await model.refreshPending(); model.kick() }
    }

    private var actions: some View {
        Section {
            Text("These runs are only on this iPhone.")
            if model.account == nil {
                if model.isConfigured { Button("Sign in to sync", action: signIn) }
            } else {
                if !model.unassigned.isEmpty {
                    Button(model.unassigned.count == 1 ? "Add run to your account" : "Add \(model.unassigned.count) runs to your account") {
                        Task { await model.addToAccount(model.unassigned) }
                    }
                    .accessibilityIdentifier("unsynced.addAll")
                }
                if !model.pendingForAccount.isEmpty { Button("Retry uploads") { model.kick() } }
            }
        } footer: {
            if model.account != nil, !model.unassigned.isEmpty { Text("A run can’t move to another account once you add it.") }
        }
    }

    private func row(_ item: AccountModel.UnsyncedRun) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(RunFormatting.date(item.run)).font(.headline)
            if let summary = runs.summaries[item.id]?.summary {
                Text([RunFormatting.distance(summary.distanceMetres), RunFormatting.duration(summary.activeSeconds)].joined(separator: " · "))
                    .font(.subheadline).monospacedDigit()
            }
            Text(model.syncStatus(item)).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct UnsyncedRunView: View {
    let model: AccountModel
    let runs: RunModel
    let item: AccountModel.UnsyncedRun
    @State private var detail: RunDetail?
    @State private var issue: String?

    /// Nil once the run has uploaded, which can happen while this is open.
    private var current: AccountModel.UnsyncedRun? { model.unsynced.first { $0.id == item.id } }

    var body: some View {
        List {
            Section {
                Text(current.map(model.syncStatus) ?? "Saved to your account.").foregroundStyle(.secondary)
                if let current, current.account == nil, model.account != nil {
                    Button("Add to your account") { Task { await model.addToAccount([current.run]) } }
                        .accessibilityIdentifier("unsynced.add")
                }
            }
            if let detail {
                RunPage(activity: detail.activity, track: detail.track.metrics)
            } else if let issue {
                Section {
                    Text("Run details could not load. \(issue)").foregroundStyle(.secondary)
                    Button("Retry details") { Task { await load() } }
                }
            } else {
                ProgressView("Loading this run…")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(RunStyle.background)
        .listSectionSpacing(18)
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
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
        .task { await load() }
    }

    private func load() async {
        guard detail == nil else { return }
        issue = nil
        do { detail = try await runs.detail(item.id, reusing: nil) }
        catch is CancellationError {}
        catch { issue = error.localizedDescription }
    }
}

private extension AccountModel {
    func syncStatus(_ item: UnsyncedRun) -> String {
        guard let destination = item.account else {
            return runIssues[item.id] ?? "Not added to an account"
        }
        if destination == account { return runIssues[item.id] ?? "Uploading…" }
        return destination == owner?.did
            ? "Uploads when you sign in again"
            : "Uploads when you sign in to the account it was recorded with"
    }
}
