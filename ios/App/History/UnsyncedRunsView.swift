import RecorderCore
import RunSpace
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
        .refreshable { await model.syncNow() }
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
                if !model.uploads.isEmpty { Button("Retry uploads") { Task { await model.syncNow() } } }
            }
        } footer: {
            if model.account != nil, !model.unassigned.isEmpty { Text("A run can’t move to another account once you add it.") }
        }
    }

    private func row(_ item: RunSync.UnsyncedRun) -> some View {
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
    let item: RunSync.UnsyncedRun
    @State private var detail: RunDetail?
    @State private var issue: String?

    /// Nil once the run has uploaded, which can happen while this is open.
    private var current: RunSync.UnsyncedRun? { model.unsynced.first { $0.id == item.id } }

    var body: some View {
        Group {
            if let detail {
                RunPage(activity: detail.activity, track: detail.track) { status }
            } else if let issue {
                ContentUnavailableView {
                    Label("Couldn’t load this run", systemImage: "exclamationmark.circle")
                } description: {
                    Text(issue)
                } actions: {
                    Button("Retry details") { Task { await load() } }.buttonStyle(.bordered)
                }
            } else {
                ProgressView("Loading this run…")
            }
        }
        .hidesTabBar()
        .task { await load() }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(current.map(model.syncStatus) ?? "Saved to your account", systemImage: current == nil ? "checkmark.circle" : "iphone")
                .foregroundStyle(.secondary)
            if let current, current.account == nil, model.account != nil {
                Button("Add to your account") { Task { await model.addToAccount([current.run]) } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("unsynced.add")
            }
        }
        .padding(.top, 14)
    }

    private func load() async {
        guard detail == nil else { return }
        issue = nil
        do { detail = try await runs.detail(item.id, reusing: nil) }
        catch is CancellationError {}
        catch { issue = RecordingMessage.details(error) }
    }
}

private extension AccountModel {
    func syncStatus(_ item: RunSync.UnsyncedRun) -> String {
        guard let destination = item.account else {
            return issue(for: item.id) ?? "Not added to an account"
        }
        if destination == account { return issue(for: item.id) ?? "Uploading…" }
        return destination == owner?.did
            ? "Uploads when you sign in again"
            : "Uploads when you sign in to the account it was recorded with"
    }
}
