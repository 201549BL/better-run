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

    enum SignIn: Equatable {
        /// This build has no Better Run server to sign in through.
        case notConfigured
        case signedOut
        /// The session ended, but the runner didn't sign out. New runs still belong to this account,
        /// and wait for the next sign-in.
        case expired(Owner)
        case signedIn(Owner)

        var owner: Owner? {
            switch self {
            case .notConfigured, .signedOut: nil
            case .expired(let owner), .signedIn(let owner): owner
            }
        }
    }

    private(set) var signIn: SignIn {
        didSet {
            guard signIn != oldValue else { return }
            preferences.set(signIn.owner.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.ownerKey)
        }
    }
    /// The signed-in account's DID.
    var account: String? { if case .signedIn(let owner) = signIn { owner.did } else { nil } }
    /// The account that new runs belong to.
    var owner: Owner? { signIn.owner }
    var isConfigured: Bool { signIn != .notConfigured }
    /// A sign-in or sign-out is under way.
    private(set) var accountBusy = false
    private(set) var accountIssue: String?

    private(set) var sync = RunSync.State()
    private var storageIssue: String?

    private var runs = RunHistory()
    var history: [RunHistory.Entry] { runs.entries }
    var historyCursor: RunSpace.Cursor? { runs.cursor }
    var historyLoaded: Bool { runs.isLoaded }
    /// The history is complete for the ring, but the runner's public records couldn't be read.
    var missesPublicRuns: Bool { runs.missesPublicRuns }
    private(set) var loadingHistory = false
    private(set) var historyIssue: String?
    private var historyRefreshPending = false
    private var historyRevision = 0

    private static let ownerKey = "atprotoOwner"
    private let preferences: UserDefaults
    private let directory: URL?
    private let session: AtprotoSession?
    private let space: RunSpace?
    @ObservationIgnored private var queue: RunQueue?
    @ObservationIgnored private var syncing: RunSync?

    init(data: AppData?) {
        directory = data?.directory
        preferences = data?.preferences ?? .standard
        var configured = Bundle.main.object(forInfoDictionaryKey: "BetterRunSignInURL") as? String
        #if DEBUG
        configured = ProcessInfo.processInfo.environment["BETTER_RUN_SIGN_IN_URL"] ?? configured
        #endif
        session = configured.flatMap(AtprotoSession.origin).map { AtprotoSession(origin: $0, store: data?.session ?? KeychainSessionStore()) }
        space = session.map(RunSpace.init)
        let owner = preferences.data(forKey: Self.ownerKey).flatMap { try? JSONDecoder().decode(Owner.self, from: $0) }
        // `boot` reads the session, which says whether it is still good.
        signIn = session == nil ? .notConfigured : owner.map { .expired($0) } ?? .signedOut
    }

    /// Opens what this iPhone has. Recording waits for this, so nothing here may ask a server.
    func boot(_ recorder: Recorder) async {
        do {
            guard let directory else { throw AtprotoError.storage }
            let queue = try RunQueue(directory: directory.appendingPathComponent("PendingRuns", isDirectory: true), recorder: recorder)
            let syncing = RunSync(queue: queue, recorder: recorder, session: session, device: .init(manufacturer: "Apple", model: UIDevice.current.model))
            self.queue = queue
            self.syncing = syncing
            Task { [weak self] in
                for await state in syncing.states { await self?.follow(state) }
            }
        } catch { storageIssue = Self.message(for: error) }
        await followSession()
        await syncing?.refresh()
    }

    func foreground() async {
        await followSession()
        await syncing?.kick()
        await reloadHistory()
    }

    private func follow(_ state: RunSync.State) async {
        let changed = state.changes != sync.changes
        sync = state
        await followSession()
        if changed { Task { await reloadHistory() } }
    }

    // ── Sign in and out ──

    /// Shows whether this iPhone still has a session. It asks no server, so launch can wait for it.
    private func followSession() async {
        guard let session, !accountBusy else { return }
        do {
            let did = try await session.account()
            // A sign-in or sign-out that began meanwhile knows better.
            guard !accountBusy else { return }
            switch (did, signIn) {
            case (let did?, .expired(let owner)) where owner.did == did: signIn = .signedIn(owner)
            case (let did?, _) where account != did: signIn = .signedIn(Owner(did: did, handle: nil))
            case (nil, .signedIn(let owner)):
                signIn = .expired(owner)
                resetHistory()
            default: break
            }
        } catch { accountIssue = Self.message(for: error) }
    }

    func signIn(handle: String, browser: AtprotoSession.Browser) async throws {
        guard let session, account == nil, !accountBusy else { return }
        accountBusy = true
        defer { accountBusy = false }
        let did = try await session.signIn(handle: handle, browser: browser)
        let name = handle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        signIn = .signedIn(Owner(did: did, handle: name.hasPrefix("@") ? String(name.dropFirst()) : name))
        accountIssue = nil
        resetHistory()
        await syncing?.kick()
        Task { await reloadHistory() }
    }

    func signOut() async {
        guard let session, account != nil, !accountBusy else { return }
        accountBusy = true
        defer { accountBusy = false }
        accountIssue = nil
        signIn = .signedOut
        resetHistory()
        do {
            if let syncing { try await syncing.signOut() } else { try await session.signOut() }
        } catch { accountIssue = Self.message(for: error) }
    }

    // ── Runs on this iPhone ──

    var unsynced: [RunSync.UnsyncedRun] { sync.unsynced }
    /// The signed-in account's runs that are waiting to upload.
    var uploads: [RunQueue.Item] { sync.uploads(for: account) }
    /// Runs that no account has claimed. The runner chooses which ones to add.
    var unassigned: [RunRecord] { unsynced.filter { $0.account == nil }.map(\.run) }

    var pendingIssue: String? {
        if let storageIssue { return storageIssue }
        if let error = sync.storageError { return Self.message(for: error) }
        let count = sync.unreadable.count
        guard count > 0 else { return nil }
        return "Better Run can’t read the upload details of \(count == 1 ? "1 run" : "\(count) runs") on this iPhone. If a run is missing from your account, add it again from Not synced."
    }

    func issue(for id: RunID) -> String? {
        switch sync.issues[id] {
        case nil: nil
        case .assign(let error), .upload(let error), .delete(let error), .cleanup(let error): Self.message(for: error)
        case .originalInUse: "Saved to your account. Local cleanup will retry."
        case .changedSinceUpload: "This run was saved again after it was uploaded. The newer recording is still on this iPhone."
        }
    }

    /// A run belongs to the account that was the owner when it started.
    func captureBegan(_ run: RunRecord?, owner: Owner?) async {
        guard let run, run.state.unfinished, let owner else { return }
        await syncing?.add([run], to: owner.did)
    }

    func captureChanged(_ run: RunRecord?) {
        guard let run, let syncing, run.state == .saved || run.state == .discarded else { return }
        Task {
            if run.state == .discarded { await syncing.forget(run.id) }
            await syncing.kick()
        }
    }

    func addToAccount(_ runs: [RunRecord]) async {
        guard let account else { return }
        await syncing?.add(runs, to: account)
        await syncing?.kick()
    }

    /// Looks again at what this iPhone has, and uploads what waits.
    func syncNow() async { await syncing?.kick() }

    func uploadAgain(_ key: String) async throws {
        guard let syncing else { throw AtprotoError.storage }
        try await syncing.uploadAgain(key)
    }

    /// Whether the runner deleted this run and the account hasn't confirmed it yet.
    func isDeleting(_ run: RunSpace.Run) -> Bool { sync.isDeleting(run, for: account) }
    /// Why the account refused to delete it, if it did.
    func deleteIssue(_ run: RunSpace.Run) -> String? {
        sync.deleteError(of: run, for: account).flatMap { $0 as? AtprotoError == .unavailable ? nil : Self.message(for: $0) }
    }

    /// Deletes every private record of the workout, whichever app saved it.
    func deleteRun(_ run: RunSpace.Run) async throws {
        guard let syncing else { throw AtprotoError.storage }
        let requested = account
        do { try await syncing.delete(run) } catch {
            await followSession()
            throw error
        }
        guard account == requested else { return }
        // A page requested before the delete can still contain this run.
        historyRevision += 1
        for key in run.privateKeys { runs.remove(key) }
        if loadingHistory { historyRefreshPending = true }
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
            await followSession()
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
        } catch {
            await followSession()
            throw error
        }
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
