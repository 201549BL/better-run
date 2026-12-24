import Atproto
import AuthenticationServices
import Foundation
import Observation
import RecorderCore
import RunSpace
import TrackFiles
import UIKit

/// A run's track, ready to draw and to share. Every run opens through this, whichever app saved it.
nonisolated final class RunTrack: Sendable {
    let metrics: TrackMetrics
    /// The track as a file for other apps. It is removed when this is released.
    let exportURL: URL
    let formatName: String

    init(_ file: RunFile) throws {
        metrics = TrackMetrics(file.track)
        formatName = "." + file.format.rawValue
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = file.track.startedAt.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
                                                           locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        exportURL = folder.appendingPathComponent("Run \(name)\(formatName)")
        try file.data.write(to: exportURL, options: .completeFileProtectionUnlessOpen)
    }

    deinit { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent()) }
}

/// The runner's AT Protocol account, this iPhone's copies of its runs, and the history it holds.
@MainActor @Observable
final class AccountModel {
    struct Owner: Codable, Equatable {
        let did: String
        let handle: String
    }

    /// The signed-in account's DID.
    private(set) var account: String?
    private(set) var pending: [RunQueue.Item] = []
    private(set) var runIssues: [RunID: String] = [:]
    private(set) var unassigned: [RunRecord] = []
    private(set) var history: [RunSpace.Run] = []
    /// The history is complete for the ring, but the runner's public records couldn't be read.
    private(set) var missesPublicRuns = false
    private(set) var historyCursor: RunSpace.Cursor?
    private(set) var historyLoaded = false
    private(set) var loadingHistory = false
    private(set) var accountBusy = false
    /// The last account signed in. It outlives an expired session, so runs recorded meanwhile still
    /// belong to it, and ends when the runner signs out.
    private(set) var owner: Owner? = UserDefaults.standard.data(forKey: ownerKey).flatMap { try? JSONDecoder().decode(Owner.self, from: $0) } {
        didSet { UserDefaults.standard.set(owner.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.ownerKey) }
    }
    var accountIssue: String?
    var pendingIssue: String?
    var historyIssue: String?

    private static let ownerKey = "atprotoOwner"
    private let session: AtprotoSession?
    private let space: RunSpace?
    @ObservationIgnored private var queue: RunQueue?
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var transfer: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    private var retryDelay: Double = 5
    private var rerunTransfer = false
    private var deleting = false
    private var preparedAccount: String?
    private var finishedRunIDs: Set<RunID> = []
    private var historyRefreshPending = false
    private var historyRevision = 0
    /// Every record read so far. `history` shows each workout among them once.
    @ObservationIgnored private var records: [RunSpace.Run] = []

    init() {
        var configured = Bundle.main.object(forInfoDictionaryKey: "BetterRunBackendURL") as? String
        #if DEBUG
        configured = ProcessInfo.processInfo.environment["BETTER_RUN_BACKEND_URL"] ?? configured
        #endif
        session = configured.flatMap(AtprotoSession.origin).map { AtprotoSession(origin: $0, store: KeychainSessionStore()) }
        space = session.map(RunSpace.init)
    }

    var isConfigured: Bool { session != nil }

    var pendingForAccount: [RunQueue.Item] {
        pending.filter { $0.account == account && finishedRunIDs.contains($0.id) && !$0.isDone }
    }

    func boot(_ recorder: Recorder) async {
        self.recorder = recorder
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            queue = try RunQueue(directory: base.appendingPathComponent("PendingRuns", isDirectory: true), recorder: recorder)
        } catch { pendingIssue = Self.message(for: error) }
        await refreshPending()
        await foreground()
    }

    func foreground() async {
        if account == nil, let session {
            do { account = try await session.account() } catch { accountIssue = Self.message(for: error) }
        }
        kick()
        await reloadHistory()
    }

    // ── Sign in and out ──

    func signIn(handle: String, browser: AtprotoSession.Browser) async {
        guard let session, account == nil, !accountBusy else { return }
        accountBusy = true
        accountIssue = nil
        defer { accountBusy = false }
        do {
            let did = try await session.signIn(handle: handle, browser: browser)
            owner = Owner(did: did, handle: handle.trimmingCharacters(in: .whitespacesAndNewlines))
            account = did
            resetHistory()
            await refreshPending()
            kick()
            await reloadHistory()
        } catch is CancellationError {
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
        } catch { accountIssue = Self.message(for: error) }
    }

    func signOut() async {
        guard let session, account != nil, !accountBusy else { return }
        accountBusy = true
        accountIssue = nil
        defer { accountBusy = false }
        endSession()
        owner = nil
        do { try await session.signOut() } catch { accountIssue = Self.message(for: error) }
    }

    private func endSession() {
        transfer?.cancel()
        retry?.cancel()
        account = nil
        preparedAccount = nil
        resetHistory()
    }

    private func expireSessionIfNeeded(_ error: any Error, account expired: String?) {
        guard error as? AtprotoError == .signedOut, account != nil, account == expired else { return }
        endSession()
        accountIssue = Self.message(for: error)
    }

    // ── Runs on this iPhone ──

    func captureBegan(_ run: RunRecord?, owner: Owner?) async {
        guard let queue, let run, run.state.unfinished, let owner else { return }
        do { try await queue.add(run, account: owner.did) }
        catch { pendingIssue = Self.message(for: error) }
    }

    func captureChanged(_ run: RunRecord?) {
        guard let run, run.state == .saved || run.state == .discarded else { return }
        Task {
            if run.state == .discarded { try? await queue?.remove(run.id) }
            await refreshPending()
            kick()
        }
    }

    func importRun(_ run: RunRecord) async {
        guard let queue, let account else { return }
        do {
            try await queue.add(run, account: account)
            runIssues[run.id] = nil
        } catch { runIssues[run.id] = Self.message(for: error) }
        await refreshPending()
        kick()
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

    /// Uploads waiting runs, one transfer at a time, and frees the originals of confirmed ones.
    func kick() {
        guard let queue, !deleting else { return }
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
                for item in try await queue.items() {
                    try Task.checkCancellation()
                    do {
                        var done = item.isDone
                        if !done, item.account == account {
                            done = try await upload(item)
                            receivedSave = receivedSave || done
                        }
                        runIssues[item.id] = nil
                        if done, try await !queue.reclaim(item.id) {
                            runIssues[item.id] = "Saved to your account. Local cleanup will retry."
                            shouldRetry = true
                        }
                    } catch is CancellationError { break }
                    catch {
                        runIssues[item.id] = Self.message(for: error)
                        shouldRetry = shouldRetry || error as? AtprotoError == .unavailable
                        // The ring may have been deleted. Look again before the next attempt.
                        preparedAccount = nil
                        expireSessionIfNeeded(error, account: item.account)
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

    private func upload(_ item: RunQueue.Item) async throws -> Bool {
        guard let queue, let session, let space, finishedRunIDs.contains(item.id) else { return false }
        if preparedAccount != item.account {
            try await space.prepare()
            preparedAccount = item.account
        }
        return try await queue.upload(item.id, to: space, clientID: session.clientID(),
                                      device: .init(manufacturer: "Apple", model: UIDevice.current.model))
    }

    // ── History ──

    func reloadHistory() async {
        guard let account else { return }
        if loadingHistory {
            historyRefreshPending = true
            return
        }
        await loadHistory(account, cursor: nil)
    }

    func loadMoreHistory() async {
        guard let account, let historyCursor, !loadingHistory else { return }
        await loadHistory(account, cursor: historyCursor)
    }

    private func loadHistory(_ requested: String, cursor: RunSpace.Cursor?) async {
        guard let space else { return }
        let revision = historyRevision
        loadingHistory = true
        historyIssue = nil
        defer {
            if account == requested {
                loadingHistory = false
                if historyRefreshPending {
                    historyRefreshPending = false
                    Task { await reloadHistory() }
                }
            }
        }
        // Show this iPhone's copies until the account answers, or instead of it when offline.
        if history.isEmpty, let copies = try? await queue?.savedCopies(account: requested),
           account == requested, historyRevision == revision { show(copies) }
        do {
            let page = try await space.list(after: cursor)
            guard account == requested, historyRevision == revision else { return }
            show(cursor == nil ? page.runs : records + page.runs)
            missesPublicRuns = page.missesPublicRuns || (cursor != nil && missesPublicRuns)
            historyCursor = page.cursor
            historyLoaded = true
        } catch {
            guard account == requested, historyRevision == revision else { return }
            historyIssue = Self.message(for: error)
            expireSessionIfNeeded(error, account: requested)
        }
    }

    /// The run's track, from this iPhone's copy if it has one. Nil if no app saved a track with the run.
    func track(for run: RunSpace.Run) async throws -> RunTrack? {
        guard let space, let requested = account else { throw AtprotoError.signedOut }
        do {
            var file: RunFile?
            for key in [run.key] + run.copies.map(\.key) where file == nil {
                file = try? await queue?.file(for: key, account: requested)
            }
            if file == nil { file = try await space.file(for: run) }
            guard let file else { return nil }
            let track = try await Task.detached(priority: .userInitiated) { try RunTrack(file) }.value
            try Task.checkCancellation()
            guard account == requested else { throw CancellationError() }
            return track
        } catch { expireSessionIfNeeded(error, account: requested); throw error }
    }

    func deleteRun(_ key: String) async throws {
        guard let space, let queue, let requested = account, !deleting else { throw CancellationError() }
        // An upload that is still being confirmed could write the run back after it is deleted.
        deleting = true
        transfer?.cancel()
        await transfer?.value
        defer {
            deleting = false
            kick()
        }
        do {
            try await space.delete(key)
            try await queue.markDeleted(key: key, account: requested)
        } catch { expireSessionIfNeeded(error, account: requested); throw error }
        guard account == requested else { return }
        // A page requested before the delete can still contain this run.
        historyRevision += 1
        show(records.filter { $0.key != key || $0.isPublic })
        if loadingHistory { historyRefreshPending = true }
    }

    private func show(_ runs: [RunSpace.Run]) {
        records = runs
        history = RunSpace.merged(runs)
    }

    private func resetHistory() {
        show([])
        missesPublicRuns = false
        historyCursor = nil
        historyIssue = nil
        historyLoaded = false
        loadingHistory = false
        historyRefreshPending = false
    }

    static func message(for error: any Error) -> String {
        switch error {
        case AtprotoError.signedOut: "Sign in again to continue."
        case AtprotoError.unavailable: "Your account’s server can’t be reached. Pending runs will retry."
        case AtprotoError.unsupported: "Your account’s server doesn’t support private storage yet. Your runs stay on this iPhone."
        case AtprotoError.identity: "Better Run couldn’t find that account. Check the handle."
        case AtprotoError.denied: "Sign-in wasn’t approved."
        case AtprotoError.storage: "Better Run couldn’t use this iPhone’s secure storage."
        case AtprotoError.rejected(status: 403, _): "Better Run isn’t allowed to store runs in this account. Sign out, then sign in again."
        case AtprotoError.rejected(status: 413, _): "This recording is larger than your account’s server accepts. It’s still on this iPhone."
        case RunSpaceError.conflict: "This run has different data in your account. Its recording is still on this iPhone."
        case RunSpaceError.damaged: "Better Run could not verify this run’s file."
        case is TrackFileError: "Better Run can’t read the file saved with this run."
        default: "Better Run could not complete the request."
        }
    }
}
