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
