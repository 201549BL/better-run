import Atproto
import Foundation
import RecorderCore

/// Moves runs between this phone and the runner's account: uploads the ones that wait, finishes deletes,
/// and frees the recorder's originals. It never uploads and deletes at once, so an upload can't write
/// back a run that was just deleted.
public actor RunSync {
    /// Why this phone isn't finished with a run.
    public enum Issue: Sendable {
        /// The run couldn't be given to an account.
        case assign(any Error)
        case upload(any Error)
        case delete(any Error)
        /// The account has the run, or it is deleted, but the recorder's original couldn't be removed.
        case cleanup(any Error)
        /// The recorder is still using the original of a run the account has.
        case originalInUse
        /// The run was saved again after its upload, so the recorder has data the account doesn't.
        case changedSinceUpload
    }

    /// A finished run that no account has confirmed yet.
    public struct UnsyncedRun: Identifiable, Sendable {
        public let run: RunRecord
        /// The DID it uploads to, or nil until the runner adds it to an account.
        public let account: String?
        public var id: RunID { run.id }
    }

    public struct State: Sendable {
        /// Every run this phone has for an account, newest first.
        public fileprivate(set) var items: [RunQueue.Item] = []
        /// The finished runs the recorder still has, newest first.
        public fileprivate(set) var recorded: [RunRecord] = []
        /// Runs whose upload details can't be read.
        public fileprivate(set) var unreadable: [RunID] = []
        public fileprivate(set) var issues: [RunID: Issue] = [:]
        /// Set while this phone's own storage can't be read.
        public fileprivate(set) var storageError: (any Error)?
        /// Goes up when a run reached the account or was deleted from it in the background.
        public fileprivate(set) var changes = 0

        public init() {}

        /// Newest first. History already shows a run that is uploading again.
        public var unsynced: [UnsyncedRun] {
            let tracked = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            return recorded.compactMap { run in
                guard let item = tracked[run.id] else { return UnsyncedRun(run: run, account: nil) }
                guard case .waiting = item.phase else { return nil }
                return UnsyncedRun(run: run, account: item.account)
            }
        }

        /// The account's runs that are ready to upload.
        public func uploads(for account: String?) -> [RunQueue.Item] { items.filter { $0.account == account && isReady($0) } }

        /// Whether the runner deleted this workout and the account hasn't confirmed it yet.
        public func isDeleting(_ run: RunSpace.Run, for account: String?) -> Bool { deletion(of: run, for: account) != nil }

        public func deleteError(of run: RunSpace.Run, for account: String?) -> (any Error)? {
            guard let id = deletion(of: run, for: account), case .delete(let error)? = issues[id] else { return nil }
            return error
        }

        private func deletion(of run: RunSpace.Run, for account: String?) -> RunID? {
            items.first { item in
                guard item.account == account, case .deleting(let keys) = item.phase else { return false }
                return !keys.isDisjoint(with: run.privateKeys)
            }?.id
        }

        fileprivate func isReady(_ item: RunQueue.Item) -> Bool {
            switch item.phase {
            case .waiting: recorded.contains { $0.id == item.id }
            case .uploadingAgain: true
            case .uploaded, .deleting, .deleted: false
            }
        }
    }

    /// Each change to what this phone has and still has to do. Only one task can read it.
    public nonisolated let states: AsyncStream<State>

    private let publisher: AsyncStream<State>.Continuation
    private let queue: RunQueue
    private let recorder: Recorder
    private let session: AtprotoSession?
    private let space: RunSpace?
    private let device: ActivityRecord.Device
    private let wait: @Sendable (_ seconds: Double) async throws -> Void

    private var state = State()
    private var reads = 0
    private var pass: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var retryDelay = shortestDelay
    private var kickedDuringPass = false
    /// Deletes and sign-outs under way. No pass runs beside them.
    private var pauses = 0
    /// The account whose ring is known to exist.
    private var preparedAccount: String?

    private static let shortestDelay = 5.0
    private static let longestDelay = 120.0

    /// Without a session it only keeps track of the runs on this phone.
    public init(queue: RunQueue, recorder: Recorder, session: AtprotoSession?, device: ActivityRecord.Device,
                wait: @escaping @Sendable (_ seconds: Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.queue = queue
        self.recorder = recorder
        self.session = session
        self.device = device
        self.wait = wait
        space = session.map(RunSpace.init)
        (states, publisher) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    // ── What the runner asks for ──

    /// Gives runs to an account. `kick` uploads the finished ones.
    public func add(_ runs: [RunRecord], to account: String) async {
        for run in runs {
            do {
                try await queue.add(run, account: account)
                state.issues[run.id] = nil
            } catch { state.issues[run.id] = .assign(error) }
        }
        await refresh()
    }

    /// Forgets a run that was discarded instead of saved.
    public func forget(_ id: RunID) async {
        do { try await queue.remove(id) } catch { state.issues[id] = .cleanup(error) }
        await refresh()
    }

    /// Deletes every record of a workout. If the account doesn't confirm it, a run this phone has a copy of
    /// is deleted later, without asking again.
    public func delete(_ run: RunSpace.Run) async throws {
        guard let space, let account = try await session?.account() else { throw AtprotoError.signedOut }
        let keys = run.privateKeys
        try await queue.requestDelete(of: keys, account: account)
        try await alone {
            await refresh()
            try await finishDelete(of: keys, account: account, from: space)
        }
    }

    /// Puts this phone's copy of a run back in the account. Only the runner starts this, because the run may
    /// be missing on purpose: they can delete it from another device.
    public func uploadAgain(_ key: String) async throws {
        guard let account = try await session?.account() else { throw AtprotoError.signedOut }
        let id = try await queue.uploadAgain(key: key, account: account)
        state.issues[id] = nil
        // The whole ring may be gone, not only this run.
        preparedAccount = nil
        await refresh()
        kick()
    }

    /// The runs stay on this phone. This doesn't wait for the pass under way, because a request can take minutes
    /// to end, and a relaunch before that would sign the runner in again. What is left of the pass can only act
    /// as the account it began with. The next one starts when it has ended.
    public func signOut() async throws {
        stopPasses()
        Task {
            await pass?.value
            allowPasses()
        }
        try await session?.signOut()
    }

    // ── Passes ──

    /// Does everything that can be done now. Call it whenever something may have changed.
    public func kick() {
        guard pass == nil, pauses == 0 else {
            kickedDuringPass = true
            return
        }
        kickedDuringPass = false
        retry?.cancel()
        retry = nil
        pass = Task {
            await refresh()
            let failedForNow = await work()
            await refresh()
            pass = nil
            if kickedDuringPass { kick() } else if failedForNow { retryLater() }
        }
    }

    private func retryLater() {
        let delay = retryDelay
        retryDelay = min(Self.longestDelay, delay * 2)
        retry = Task {
            do { try await wait(delay) } catch { return }
            // `kick` cancels the retry it replaces, which must not be this one.
            retry = nil
            kick()
        }
    }

    /// Waits for the pass under way to end, and starts one afterwards.
    private func alone(_ body: () async throws -> Void) async throws {
        stopPasses()
        defer { allowPasses() }
        await pass?.value
        try await body()
    }

    private func stopPasses() {
        pauses += 1
        retry?.cancel()
        retry = nil
        pass?.cancel()
    }

    private func allowPasses() {
        pauses -= 1
        if pauses == 0 { kick() }
    }

    /// Returns whether something failed that may work later.
    private func work() async -> Bool {
        // If the keychain can't be read, the account's runs wait as if signed out. The app shows why.
        let account = (try? await session?.account()) ?? nil
        var failedForNow = false
        for item in state.items {
            do {
                try Task.checkCancellation()
                if let account, item.account == account {
                    if state.isReady(item) {
                        guard try await upload(item) else { continue }
                        changed()
                    } else if case .deleting(let keys) = item.phase, let space {
                        try await finishDelete(of: keys, account: account, from: space)
                        changed()
                    }
                }
                state.issues[item.id] = nil
            } catch is CancellationError {
                break
            } catch AtprotoError.signedOut {
                // The session ended, so the rest wait for the next sign-in.
                break
            } catch {
                if case .deleting = item.phase { state.issues[item.id] = .delete(error) } else { state.issues[item.id] = .upload(error) }
                if (error as? AtprotoError)?.isTemporary == true { failedForNow = true }
                // The ring may have been deleted. Look again before the next attempt.
                preparedAccount = nil
                continue
            }
            do {
                switch try await queue.reclaim(item.id) {
                case .freed, .notDue, .keptForItsDetail: break
                case .inUse:
                    state.issues[item.id] = .originalInUse
                    failedForNow = true
                case .changedSinceUpload: state.issues[item.id] = .changedSinceUpload
                }
            } catch { state.issues[item.id] = .cleanup(error) }
        }
        return failedForNow
    }

    private func changed() {
        state.changes += 1
        retryDelay = Self.shortestDelay
    }

    private func upload(_ item: RunQueue.Item) async throws -> Bool {
        guard let session, let space else { return false }
        if preparedAccount != item.account {
            try await space.prepare()
            preparedAccount = item.account
        }
        return try await queue.upload(item.id, to: space, clientID: session.clientID(), device: device)
    }

    private func finishDelete(of keys: Set<String>, account: String, from space: RunSpace) async throws {
        for key in keys.sorted() { try await space.delete(key, for: account) }
        try await queue.confirmDelete(of: keys, account: account)
    }

    // ── State ──

    /// Reads what this phone has again, and publishes it.
    public func refresh() async {
        reads += 1
        let read = reads
        do {
            let contents = try await queue.contents()
            let recorded = try await recorder.savedRuns()
            // A later read has newer answers, and publishes them itself.
            guard read == reads else { return }
            state.items = contents.items
            state.unreadable = contents.unreadable
            state.recorded = recorded
            state.storageError = nil
        } catch {
            guard read == reads else { return }
            state.storageError = error
        }
        publisher.yield(state)
    }
}
