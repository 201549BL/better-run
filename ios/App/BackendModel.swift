import AuthenticationServices
import Foundation
import Observation
import RecorderCore
import RunSync

nonisolated final class SavedRunDetail: Sendable {
    let detail: RunDetail
    let exportURL: URL

    init(_ copy: VerifiedBackendCopy) {
        detail = RunDetail(inspection: copy.inspection, metrics: copy.metrics)
        exportURL = copy.fileURL
    }

    deinit {
        try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent())
    }
}

@MainActor @Observable
final class BackendModel {
    private(set) var session: BackendSession?
    private(set) var pending: [BackendQueue.Item] = []
    private(set) var runIssues: [RunID: String] = [:]
    private(set) var unassigned: [RunRecord] = []
    private(set) var savedRunIDs: Set<RunID> = []
    private(set) var history: [BackendRunSummary] = []
    private(set) var historyCursor: String?
    private(set) var historyLoaded = false
    private(set) var loadingHistory = false
    private(set) var accountBusy = false
    private(set) var challenge: BackendChallenge?
    var accountIssue: String?
    var pendingIssue: String?
    var historyIssue: String?

    private let client: BackendClient?
    private let keychain = BackendKeychain()
    @ObservationIgnored private var queue: BackendQueue?
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var transfer: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    private var knownOwner: BackendOwner?
    private var retryDelay: Double = 5
    private var rerunTransfer = false
    private var finishedRunIDs: Set<RunID> = []
    private var historyRefreshPending = false
    private var historyRevision = 0

    init() {
        let configured = Bundle.main.object(forInfoDictionaryKey: "BetterRunBackendURL") as? String
        #if DEBUG
        let origin = ProcessInfo.processInfo.environment["BETTER_RUN_BACKEND_URL"] ?? configured
        client = origin.flatMap(URL.init(string:)).flatMap { try? BackendClient(origin: $0, allowLoopbackHTTP: true) }
        #else
        client = configured.flatMap(URL.init(string:)).flatMap { try? BackendClient(origin: $0) }
        #endif
    }

    var isConfigured: Bool { client != nil }
    var captureOwner: BackendOwner? { knownOwner }

    var pendingForAccount: [BackendQueue.Item] {
        guard let client, let session else { return [] }
        let owner = BackendOwner(origin: client.origin, accountID: session.accountID)
        return pending.filter { $0.owner == owner && finishedRunIDs.contains($0.id) && !$0.isConfirmed && !$0.isDeleting }
    }

    func boot(_ recorder: Recorder) async {
        self.recorder = recorder
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            queue = try BackendQueue(directory: base.appendingPathComponent("PendingSaves", isDirectory: true), recorder: recorder)
        } catch { pendingIssue = Self.message(for: error) }
        restoreSession()
        await refreshPending()
        kick()
        if let client, let current = session {
            Task {
                do { try await client.verifyAccount(current) }
                catch { expireSessionIfNeeded(error, token: current.token) }
            }
        }
    }

    func restoreSession() {
        guard let client else { return }
        do {
            guard let credential = try keychain.read(), credential.origin == client.origin else { return }
            knownOwner = BackendOwner(origin: client.origin, accountID: credential.session.accountID)
            if credential.session.expiresAt > Date().timeIntervalSince1970 { session = credential.session }
        } catch { accountIssue = Self.message(for: error) }
    }

    func loadChallenge() async {
        guard let client, session == nil, !accountBusy else { return }
        challenge = nil
        accountIssue = nil
        accountBusy = true
        defer { accountBusy = false }
        do { challenge = try await client.challenge() }
        catch { accountIssue = Self.message(for: error) }
    }

    func completeSignIn(_ result: Result<ASAuthorization, any Error>, using challenge: BackendChallenge) async {
        guard let client, session == nil, !accountBusy else { return }
        accountBusy = true
        accountIssue = nil
        defer { accountBusy = false }
        do {
            let authorization = try result.get()
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let identity = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
                  let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else {
                throw BackendIssue.authentication
            }
            let signedIn = try await client.signIn(challengeID: challenge.challengeID, identityToken: identity, authorizationCode: code)
            try keychain.replace(.init(origin: client.origin, session: signedIn))
            knownOwner = BackendOwner(origin: client.origin, accountID: signedIn.accountID)
            session = signedIn
            self.challenge = nil
            resetHistory()
            kick()
            await reloadHistory()
        } catch {
            if (error as? ASAuthorizationError)?.code != .canceled { accountIssue = Self.message(for: error) }
            self.challenge = nil
        }
    }

    func endSession(deleteAccount: Bool = false) async {
        guard let client, let current = session, !accountBusy else { return }
        accountBusy = true
        accountIssue = nil
        defer { accountBusy = false }
        do {
            if deleteAccount { try await client.deleteAccount(current) }
            else { try await client.signOut(current) }
            clearSession()
            if deleteAccount {
                try await queue?.markDeleted(BackendOwner(origin: client.origin, accountID: current.accountID))
                kick()
            }
            try keychain.replace(nil)
        } catch { accountIssue = Self.message(for: error) }
    }

    func captureBegan(_ run: RunRecord?, owner: BackendOwner?) async {
        guard let queue, let run, run.state.unfinished, let owner else { return }
        do { try await queue.associate(run, owner: owner) }
        catch { pendingIssue = Self.message(for: error) }
    }

    func captureChanged(_ run: RunRecord?) {
        guard let run, run.state == .saved || run.state == .discarded else { return }
        Task {
            if run.state == .discarded { try? await queue?.removeDiscarded(run.id) }
            await refreshPending()
            kick()
        }
    }

    func importRun(_ run: RunRecord) async {
        guard let queue, let client, let session else { return }
        let owner = BackendOwner(origin: client.origin, accountID: session.accountID)
        do {
            try await queue.associate(run, owner: owner)
            try await queue.seal(run.id)
            runIssues[run.id] = nil
            await refreshPending()
            kick()
        } catch {
            runIssues[run.id] = Self.message(for: error)
            await refreshPending()
        }
    }

    func refreshPending() async {
        guard let queue, let recorder else { return }
        do {
            let items = try await queue.items()
            let tracked = Set(items.map(\.id))
            let local = try await recorder.savedRuns()
            pending = items
            finishedRunIDs = Set(local.map(\.id))
            unassigned = local.filter { !tracked.contains($0.id) }
        } catch { pendingIssue = Self.message(for: error) }
    }

    func kick() {
        guard let queue else { return }
        if transfer != nil {
            rerunTransfer = true
            return
        }
        rerunTransfer = false
        retry?.cancel()
        retry = nil
        transfer = Task { [weak self] in
            guard let self else { return }
            var shouldRetry = false
            var receivedSave = false
            do {
                let saved = try await recorder?.savedRuns() ?? []
                let savedIDs = Set(saved.map(\.id))
                for item in try await queue.items() {
                    try Task.checkCancellation()
                    do {
                        if item.isDeleting {
                            if try await queue.reclaimDeleted(item.id) { runIssues[item.id] = nil }
                            continue
                        }
                        var confirmed = item.isConfirmed
                        if !confirmed && savedIDs.contains(item.id) {
                            try await queue.seal(item.id)
                            if let client, let session, item.owner == BackendOwner(origin: client.origin, accountID: session.accountID) {
                                confirmed = try await queue.upload(item.id, with: client, session: session)
                            }
                        }
                        try Task.checkCancellation()
                        if confirmed {
                            let newSave = savedRunIDs.insert(item.id).inserted
                            receivedSave = receivedSave || newSave
                            if try await queue.reclaim(item.id) {
                                runIssues[item.id] = nil
                            } else {
                                runIssues[item.id] = "Saved to the cloud. Local cleanup will retry."
                                shouldRetry = true
                            }
                        } else {
                            runIssues[item.id] = nil
                        }
                    } catch is CancellationError { break }
                    catch {
                        runIssues[item.id] = Self.message(for: error)
                        shouldRetry = shouldRetry || Self.isTransient(error)
                        expireSessionIfNeeded(error, token: session?.token)
                    }
                }
            } catch is CancellationError {}
            catch { pendingIssue = Self.message(for: error) }
            await refreshPending()
            transfer = nil
            if receivedSave {
                retryDelay = 5
                await reloadHistory()
            }
            if rerunTransfer {
                kick()
            } else if shouldRetry {
                let wait = retryDelay
                retryDelay = min(120, wait * 2)
                retry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    self?.kick()
                }
            }
        }
    }

    func reloadHistory() async {
        guard let client, let session else { return }
        if loadingHistory {
            historyRefreshPending = true
            return
        }
        await loadHistory(client, session: session, cursor: nil)
    }

    func loadMoreHistory() async {
        guard let client, let session, let historyCursor, !loadingHistory else { return }
        await loadHistory(client, session: session, cursor: historyCursor)
    }

    private func loadHistory(_ client: BackendClient, session current: BackendSession, cursor: String?) async {
        let revision = historyRevision
        loadingHistory = true
        historyIssue = nil
        defer {
            if session == current {
                loadingHistory = false
                if historyRefreshPending {
                    historyRefreshPending = false
                    Task { await reloadHistory() }
                }
            }
        }
        do {
            let page = try await client.history(current, cursor: cursor)
            guard session == current, historyRevision == revision else { return }
            if cursor == nil { history = page.items }
            else {
                let seen = Set(history.map(\.id))
                history += page.items.filter { !seen.contains($0.id) }
            }
            historyCursor = page.nextCursor
            historyLoaded = true
        } catch {
            guard session == current, historyRevision == revision else { return }
            historyIssue = Self.message(for: error)
            expireSessionIfNeeded(error, token: current.token)
        }
    }

    func discardRun(_ id: String, session requested: BackendSession) async throws {
        guard let client, session == requested else { throw CancellationError() }
        do {
            try await client.discardRun(id, session: requested)
        } catch {
            expireSessionIfNeeded(error, token: requested.token)
            throw error
        }
        guard session == requested else { throw CancellationError() }
        // A page requested before the discard can still contain this run.
        historyRevision += 1
        history.removeAll { $0.id == id }
        if loadingHistory { historyRefreshPending = true }
    }

    func historyRoute(_ id: String, session requested: BackendSession) async throws -> [BackendRunDetail.Point] {
        guard let client, session == requested else { throw CancellationError() }
        do {
            let run = try await client.detail(id, session: requested)
            try Task.checkCancellation()
            guard session == requested else { throw CancellationError() }
            return run.detail.route
        } catch {
            expireSessionIfNeeded(error, token: requested.token)
            throw error
        }
    }

    func recordingDetail(_ id: String) async throws -> SavedRunDetail {
        guard let client, let current = session else { throw BackendIssue.authentication }
        do {
            let copy = try await client.download(id, session: current, into: FileManager.default.temporaryDirectory)
            let saved = SavedRunDetail(copy)
            try Task.checkCancellation()
            guard session == current else { throw CancellationError() }
            return saved
        } catch { expireSessionIfNeeded(error, token: current.token); throw error }
    }

    func guidance(_ id: String, context: RunGuidanceContext) async throws -> RunGuidanceTurn {
        guard let client, let current = session else { throw BackendIssue.authentication }
        do {
            let result = try await client.guidance(id, session: current, context: context)
            guard session == current else { throw CancellationError() }
            return result
        } catch { expireSessionIfNeeded(error, token: current.token); throw error }
    }

    private func expireSessionIfNeeded(_ error: any Error, token: String?) {
        guard Self.issue(for: error) == .authentication, let session, session.token == token else { return }
        transfer?.cancel()
        retry?.cancel()
        self.session = nil
        challenge = nil
        resetHistory()
        accountIssue = "Sign in again to continue."
    }

    private func clearSession() {
        transfer?.cancel()
        retry?.cancel()
        session = nil
        knownOwner = nil
        challenge = nil
        resetHistory()
    }

    private func resetHistory() {
        history = []
        historyCursor = nil
        historyIssue = nil
        historyLoaded = false
        loadingHistory = false
        historyRefreshPending = false
    }

    static func message(for error: any Error) -> String {
        switch issue(for: error) {
        case .authentication: "Sign in again to continue."
        case .network: "The server is unavailable. Pending recordings will retry."
        case .conflict: "This run has different data in the cloud. Its recording is still on this iPhone."
        case .storage: "Pending recordings could not be accessed."
        case .configuration: "The Better Run server URL is missing or invalid."
        case .integrity, .artifact: "Better Run could not verify this recording."
        case .sizeLimit: "This recording exceeds the upload limit. Its recording is still on this iPhone."
        default: "Better Run could not complete the request."
        }
    }

    private static func issue(for error: any Error) -> BackendIssue? {
        if let issue = error as? BackendIssue { return issue }
        return BackendClient.issue(for: error)
    }

    private static func isTransient(_ error: any Error) -> Bool { issue(for: error) == .network }
}
