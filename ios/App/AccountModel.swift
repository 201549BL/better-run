import Atproto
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
        /// Nil if only the session is known, as after the app is reinstalled: iOS keeps the keychain.
        let handle: String?
    }

    /// A finished run that no account has confirmed yet.
    struct UnsyncedRun: Identifiable {
        let run: RunRecord
        /// The DID it uploads to, or nil until the runner adds it to an account.
        let account: String?
        var id: RunID { run.id }
    }

    /// The signed-in account's DID.
    private(set) var account: String?
    private(set) var pending: [RunQueue.Item] = []
    private(set) var runIssues: [RunID: String] = [:]
    /// Newest first.
    private(set) var unsynced: [UnsyncedRun] = []
    private var runs = RunHistory()
    var history: [RunHistory.Entry] { runs.entries }
    var historyCursor: RunSpace.Cursor? { runs.cursor }
    var historyLoaded: Bool { runs.isLoaded }
    /// The history is complete for the ring, but the runner's public records couldn't be read.
    var missesPublicRuns: Bool { runs.missesPublicRuns }
    private(set) var loadingHistory = false
    private(set) var accountBusy = false
    /// The last account signed in. It outlives an expired session, so runs recorded meanwhile still
    /// belong to it, and ends when the runner signs out.
    private(set) var owner: Owner? {
        didSet { preferences.set(owner.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.ownerKey) }
    }
    var accountIssue: String?
    var pendingIssue: String?
    var historyIssue: String?

    private static let ownerKey = "atprotoOwner"
    private let preferences: UserDefaults
    private let directory: URL?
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

    init(data: AppData?) {
        directory = data?.directory
        preferences = data?.preferences ?? .standard
        owner = preferences.data(forKey: Self.ownerKey).flatMap { try? JSONDecoder().decode(Owner.self, from: $0) }
        var configured = Bundle.main.object(forInfoDictionaryKey: "BetterRunSignInURL") as? String
        #if DEBUG
        configured = ProcessInfo.processInfo.environment["BETTER_RUN_SIGN_IN_URL"] ?? configured
        #endif
        session = configured.flatMap(AtprotoSession.origin).map { AtprotoSession(origin: $0, store: data?.session ?? KeychainSessionStore()) }
        space = session.map(RunSpace.init)
    }

    var isConfigured: Bool { session != nil }

    var pendingForAccount: [RunQueue.Item] {
        pending.filter { $0.account == account && isReady($0) && !$0.isDone && !$0.isDeleting }
    }

    /// Whether the runner deleted this run and the account hasn't confirmed it yet.
    func isDeleting(_ key: String) -> Bool { pending.contains { $0.key == key && $0.account == account && $0.isDeleting } }

    /// Whether there is a finished recording to upload.
    private func isReady(_ item: RunQueue.Item) -> Bool { finishedRunIDs.contains(item.id) || item.isUploadingAgain }

    /// Opens what this iPhone has. Recording waits for this, so nothing here may ask a server.
    func boot(_ recorder: Recorder) async {
        self.recorder = recorder
        do {
            guard let directory else { throw AtprotoError.storage }
            queue = try RunQueue(directory: directory.appendingPathComponent("PendingRuns", isDirectory: true), recorder: recorder)
        } catch { pendingIssue = Self.message(for: error) }
        await restoreAccount()
        await refreshPending()
    }

    func foreground() async {
        await restoreAccount()
        kick()
        await reloadHistory()
    }

    /// Reads the session kept on this iPhone. It asks no server, so launch can wait for it.
    private func restoreAccount() async {
        guard account == nil, let session else { return }
        do {
            guard let did = try await session.account(), account == nil else { return }
            account = did
            // New runs go to the owner, so it has to follow the session.
            if owner?.did != did { owner = Owner(did: did, handle: nil) }
        } catch { accountIssue = Self.message(for: error) }
    }

    // ── Sign in and out ──

    func signIn(handle: String, browser: AtprotoSession.Browser) async throws {
        guard let session, account == nil, !accountBusy else { return }
        accountBusy = true
        defer { accountBusy = false }
        let did = try await session.signIn(handle: handle, browser: browser)
        let name = handle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        owner = Owner(did: did, handle: name.hasPrefix("@") ? String(name.dropFirst()) : name)
        account = did
        accountIssue = nil
        resetHistory()
        await refreshPending()
        kick()
        Task { await reloadHistory() }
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

    /// Runs that no account has claimed. The runner chooses which ones to add.
    var unassigned: [RunRecord] { unsynced.filter { $0.account == nil }.map(\.run) }

    func addToAccount(_ runs: [RunRecord]) async {
        guard let queue, let account else { return }
        for run in runs {
            do {
                try await queue.add(run, account: account)
                runIssues[run.id] = nil
            } catch { runIssues[run.id] = Self.message(for: error) }
        }
        await refreshPending()
        kick()
    }

    func refreshPending() async {
        guard let queue, let recorder else { return }
        do {
            let items = try await queue.items()
            let unreadable = try await queue.unreadableItems().count
            pendingIssue = unreadable == 0 ? nil : "Better Run can’t read the upload details of \(unreadable == 1 ? "1 run" : "\(unreadable) runs") on this iPhone. If a run is missing from your account, add it again from Not synced."
            let tracked = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            let local = try await recorder.savedRuns()
            pending = items
            finishedRunIDs = Set(local.map(\.id))
            // History already shows a run that is uploading again.
            unsynced = local.filter { tracked[$0.id].map { !$0.isDone && !$0.isUploadingAgain && !$0.isDeleting } ?? true }
                .map { UnsyncedRun(run: $0, account: tracked[$0.id]?.account) }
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
                        if item.isDeleting {
                            guard item.account == account, let space else { continue }
                            try await queue.delete(key: item.key, account: item.account, from: space)
                            receivedSave = true
                        }
                        var done = item.isDone || item.isDeleting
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
        guard let queue, let session, let space, isReady(item) else { return false }
        if preparedAccount != item.account {
            try await space.prepare()
            preparedAccount = item.account
        }
        return try await queue.upload(item.id, to: space, clientID: session.clientID(),
                                      device: .init(manufacturer: "Apple", model: UIDevice.current.model))
    }

    /// Puts this iPhone's copy of a run back in the account. Only the runner starts this, because the
    /// run may be missing on purpose: they can delete it from another device.
    func uploadAgain(_ key: String) async throws {
        guard let queue, let account else { throw AtprotoError.signedOut }
        let id = try await queue.uploadAgain(key: key, account: account)
        runIssues[id] = nil
        // The whole ring may be gone, not only this run.
        preparedAccount = nil
        await refreshPending()
        kick()
    }

    // ── History ──

    func reloadHistory() async {
        guard let account else {
            await showCopies()
            return
        }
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

    /// Signed out, History is what this iPhone has.
    private func showCopies() async {
        let revision = historyRevision
        guard let copies = try? await queue?.savedCopies(account: nil), account == nil, historyRevision == revision else { return }
        runs = RunHistory(copies: copies)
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
        let copies = cursor == nil ? (try? await queue?.savedCopies(account: requested)) ?? [] : []
        guard account == requested, historyRevision == revision else { return }
        if !historyLoaded { runs = RunHistory(copies: copies) }
        do {
            let page = try await space.list(after: cursor)
            guard account == requested, historyRevision == revision else { return }
            if cursor == nil { runs = RunHistory(copies: copies) }
            runs.append(page)
        } catch {
            guard account == requested, historyRevision == revision else { return }
            historyIssue = Self.message(for: error)
            expireSessionIfNeeded(error, account: requested)
        }
    }

    /// The run's track, from this iPhone's copy if it has one. Nil if no app saved a track with the run.
    func track(for run: RunSpace.Run) async throws -> RunTrack? {
        let requested = account
        do {
            var file: RunFile?
            for key in [run.key] + run.copies.map(\.key) where file == nil {
                file = try? await queue?.file(for: key, account: requested)
            }
            if file == nil {
                guard let space, requested != nil else { throw AtprotoError.signedOut }
                file = try await space.file(for: run)
            }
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
            try await queue.delete(key: key, account: requested, from: space)
        } catch { expireSessionIfNeeded(error, account: requested); throw error }
        guard account == requested else { return }
        // A page requested before the delete can still contain this run.
        historyRevision += 1
        runs.remove(key)
        if loadingHistory { historyRefreshPending = true }
    }

    private func resetHistory() {
        runs = RunHistory()
        historyIssue = nil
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
