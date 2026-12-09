import AuthenticationServices
import MapKit
import RecorderCore
import RunSync
import SwiftUI

struct BackendHistoryView: View {
    let model: BackendModel
    let showAccount: () -> Void
    let showRecording: () -> Void

    var body: some View {
        List {
            if !model.pendingForAccount.isEmpty {
                Section("Pending upload") {
                    ForEach(model.pendingForAccount) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.startedAt, format: .dateTime.month().day().hour().minute())
                            Text(model.runIssues[item.id] ?? "Waiting for the server to confirm the save.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Button("Retry uploads") { model.kick() }
                }
            }
            if let issue = model.pendingIssue { Text(issue).foregroundStyle(.secondary) }
            Section {
                if model.session == nil {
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
                ForEach(model.history) { run in
                    NavigationLink {
                        BackendRunView(model: model, summary: run, accountID: model.session?.accountID)
                    } label: {
                        HistoryActivity(model: model, run: run, session: model.session)
                    }
                    .buttonStyle(.plain)
                    .navigationLinkIndicatorVisibility(.hidden)
                    .listRowInsets(.init(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("history.run.\(run.id)")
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
        .task(id: model.session?.token) { await model.reloadHistory() }
    }

}

private struct HistoryActivity: View {
    let model: BackendModel
    let run: BackendRunSummary
    let session: BackendSession?
    @State private var route: [[CLLocationCoordinate2D]] = []
    @State private var loadedSession: BackendSession?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let session, loadedSession == session, !route.isEmpty {
                RunRouteMap(coordinates: route, presentation: .preview)
                    .frame(height: 190)
                    .accessibilityIdentifier("history.route")
            } else {
                Group {
                    if loadedSession == session || failed {
                        Label(failed ? "Route preview unavailable" : "No recorded route", systemImage: "location.slash")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        ProgressView("Loading route…").font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(RunStyle.routeSurface)
            }
            activity
        }
        .background(RunStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary, lineWidth: 1) }
        .contentShape(Rectangle())
        .task(id: session) {
            guard let session, loadedSession != session else { return }
            failed = false
            do {
                let points = try await model.historyRoute(run.id, session: session)
                var segments: [[CLLocationCoordinate2D]] = []
                var lastSegment: Int?
                for point in points {
                    let coordinate = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
                    guard let segment = point.segment, CLLocationCoordinate2DIsValid(coordinate) else {
                        lastSegment = nil
                        continue
                    }
                    if segment != lastSegment { segments.append([]) }
                    segments[segments.count - 1].append(coordinate)
                    lastSegment = segment
                }
                route = segments.filter { $0.count > 1 }
                loadedSession = session
            } catch is CancellationError {
            } catch {
                failed = true
            }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "figure.run")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(RunStyle.accent)
                    .frame(width: 42, height: 42)
                    .background(RunStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Outdoor run").font(.title3.bold())
                    Text(Date(timeIntervalSince1970: Double(run.startedAtMs) / 1_000),
                         format: .dateTime.month().day().year().hour().minute())
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            RunMetricRow {
                RunMetric(title: "Distance", value: RunFormatting.distance(run.distanceMetres))
                RunMetric(title: "Avg. pace", value: RunFormatting.pace(run.secondsPerKilometre))
                RunMetric(title: "Active time", value: RunFormatting.duration(run.activeSeconds))
            }
        }
        .padding(16)
    }
}

struct BackendAccountView: View {
    let model: BackendModel
    @State private var confirmDeletion = false
    @State private var selectedImport: RunRecord?

    var body: some View {
        List {
            Section("Account") {
                if model.session != nil {
                    Label("Signed in with Apple", systemImage: "person.crop.circle.badge.checkmark")
                    Button("Sign out") { Task { await model.endSession() } }
                        .disabled(model.accountBusy)
                    Button("Delete account", role: .destructive) { confirmDeletion = true }
                        .disabled(model.accountBusy)
                } else if let challenge = model.challenge {
                    SignInWithAppleButton(.signIn, onRequest: { request in request.nonce = challenge.nonce }, onCompletion: { result in
                        Task { await model.completeSignIn(result, using: challenge) }
                    })
                    .frame(height: 46)
                    .disabled(model.accountBusy)
                    .accessibilityIdentifier("account.signIn")
                } else if model.accountBusy {
                    ProgressView()
                } else if model.isConfigured {
                    Button("Prepare Apple sign-in") { Task { await model.loadChallenge() } }
                } else {
                    Text("The Better Run server is not configured for this build.").foregroundStyle(.secondary)
                }
                if let issue = model.accountIssue { Text(issue).foregroundStyle(.secondary) }
            }
            if !model.unassigned.isEmpty {
                Section {
                    Text(model.session == nil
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
                        .disabled(model.session == nil)
                    }
                } header: {
                    Text("Recordings on this iPhone")
                }
            }
        }
        .navigationTitle("Account")
        .task(id: model.session?.accountID) {
            await model.refreshPending()
            if model.session == nil { await model.loadChallenge() }
        }
        .confirmationDialog("Delete your Better Run account?", isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) { Task { await model.endSession(deleteAccount: true) } }
        } message: {
            Text("This removes your saved runs and pending recordings associated with this account, and signs this iPhone out.")
        }
        .confirmationDialog("Import this recording to your signed-in account?", isPresented: Binding(
            get: { selectedImport != nil },
            set: { if !$0 { selectedImport = nil } }
        ), titleVisibility: .visible, presenting: selectedImport) { run in
            Button("Import run") { Task { await model.importRun(run) } }
        }
    }
}

struct BackendRunView: View {
    let model: BackendModel
    let summary: BackendRunSummary
    let accountID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var loaded: SavedRunDetail?
    @State private var detailSession: BackendSession?
    @State private var issue: String?
    @State private var attempt = 0
    @State private var discardSession: BackendSession?
    @State private var discarding = false
    @State private var discardIssue: String?

    private struct DetailRequest: Equatable {
        let session: BackendSession?
        let attempt: Int
    }

    private var currentSession: BackendSession? {
        guard let session = model.session, session.accountID == accountID else { return nil }
        return session
    }

    var body: some View {
        let request = DetailRequest(session: currentSession, attempt: attempt)
        List {
            if let session = request.session {
                if discarding || discardIssue != nil {
                    Section {
                        if discarding {
                            ProgressView("Discarding run…")
                        } else if let discardIssue {
                            Text(discardIssue).foregroundStyle(.secondary)
                            Button("Try discarding again", role: .destructive) { discardSession = session }
                        }
                    }
                }
                if detailSession == session, let loaded {
                    RunDetailSections(detail: loaded.detail, savedRecording: loaded)
                } else {
                    summarySection
                    if detailSession == session, let issue {
                        Section {
                            Text(issue).foregroundStyle(.secondary)
                            Button("Retry details") { attempt += 1 }
                        }
                    } else {
                        ProgressView("Loading this run…")
                    }
                }
                BackendGuidanceSection(model: model, runID: summary.id)
                    .id(session.token)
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
            if let session = request.session {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Discard run", systemImage: "trash", role: .destructive) { discardSession = session }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Run actions")
                    .disabled(discarding)
                }
            }
        }
        .confirmationDialog("Discard this saved run?", isPresented: Binding(
            get: { discardSession != nil },
            set: { if !$0 { discardSession = nil } }
        ), titleVisibility: .visible, presenting: discardSession) { session in
            Button("Discard run", role: .destructive) { Task { await discard(session) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This permanently removes the run and its recording from your Better Run account.")
        }
        .onChange(of: currentSession) { _, _ in
            discardSession = nil
            discardIssue = nil
        }
        .task(id: request) { await load(request) }
    }

    private var summarySection: some View {
        Section {
            RunMetricRow {
                RunMetric(title: "Distance", value: RunFormatting.distance(summary.distanceMetres))
                RunMetric(title: "Active time", value: RunFormatting.duration(summary.activeSeconds))
                RunMetric(title: "Average pace", value: RunFormatting.pace(summary.secondsPerKilometre))
            }
        } header: {
            Text(Date(timeIntervalSince1970: Double(summary.startedAtMs) / 1_000), format: .dateTime.month().day().hour().minute())
        }
    }

    private func load(_ request: DetailRequest) async {
        guard matches(request) else { return }
        if request.session == detailSession, loaded != nil { return }
        loaded = nil
        issue = nil
        detailSession = request.session
        guard request.session != nil else { return }
        do {
            let detail = try await model.recordingDetail(summary.id)
            guard matches(request) else { return }
            loaded = detail
        } catch is CancellationError {
        } catch {
            guard matches(request) else { return }
            let failure = (error as? BackendIssue) ?? BackendClient.issue(for: error)
            issue = failure == .network ? "The server is unavailable." : BackendModel.message(for: error)
        }
    }

    private func matches(_ request: DetailRequest) -> Bool {
        !Task.isCancelled && request.session == currentSession && request.attempt == attempt
    }

    private func discard(_ session: BackendSession) async {
        guard !discarding, session == currentSession else { return }
        discarding = true
        discardIssue = nil
        defer { discarding = false }
        do {
            try await model.discardRun(summary.id, session: session)
            dismiss()
        } catch is CancellationError {
        } catch {
            guard session == currentSession else { return }
            let failure = (error as? BackendIssue) ?? BackendClient.issue(for: error)
            discardIssue = failure == .network ? "Couldn’t reach the server. The discard couldn’t be confirmed."
                : "Better Run couldn’t discard this run."
        }
    }
}

private struct BackendGuidanceSection: View {
    let model: BackendModel
    let runID: String
    @State private var context = RunGuidanceContext()
    @State private var review: RunGuidance?
    @State private var question: RunGuidanceQuestion?
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Section("Coaching") {
            if let review {
                Text(review.feedback)
                LabeledContent("Next run", value: review.nextRunSuggestion)
            } else if let question {
                answers(for: question)
            } else if let error {
                Text(error).foregroundStyle(.secondary)
                Button("Try again") { Task { await requestGuidance() } }
            } else {
                Button("Get guidance") { Task { await requestGuidance() } }
                Text("Uses the saved run’s metrics and any answers you choose to share.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if busy { ProgressView() }
        }
        .disabled(busy)
    }

    @ViewBuilder private func answers(for question: RunGuidanceQuestion) -> some View {
        switch question {
        case .goal:
            Text("What was your goal for this run?")
            answer("Easy run", goal: .easy)
            answer("Steady run", goal: .steady)
            answer("Workout", goal: .workout)
            answer("Race", goal: .race)
            answer("No goal", goal: .noGoal)
            answer("Skip", goal: .skipped)
        case .effort:
            Text("How hard did this run feel?")
            answer("Easy", effort: .easy)
            answer("Moderate", effort: .moderate)
            answer("Hard", effort: .hard)
            answer("All out", effort: .allOut)
            answer("Skip", effort: .skipped)
        }
    }

    private func answer(_ label: String, goal: RunGuidanceContext.Goal? = nil, effort: RunGuidanceContext.Effort? = nil) -> some View {
        Button(label) {
            if let goal { context.goal = goal }
            if let effort { context.effort = effort }
            question = nil
            Task { await requestGuidance() }
        }
    }

    private func requestGuidance() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            switch try await model.guidance(runID, context: context) {
            case .question(let prompt): question = prompt
            case .review(let coaching): review = coaching
            }
        } catch is CancellationError {
        } catch let issue as RunGuidanceIssue {
            self.error = issue.errorDescription
        } catch {
            let issue = (error as? BackendIssue) ?? BackendClient.issue(for: error)
            self.error = issue == .authentication ? BackendModel.message(for: error) : "Better Run couldn’t load coaching."
        }
    }
}
