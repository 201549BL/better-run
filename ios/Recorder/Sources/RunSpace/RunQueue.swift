import Atproto
import Foundation
import RecorderCore

/// This phone's copies of an account's runs, and what still has to happen to them.
/// The recorder keeps the original until its upload has been read back. The track file stays
/// here afterwards, so that History works offline, until the runner deletes the run.
public actor RunQueue {
    public struct Item: Identifiable, Sendable {
        public let id: RunID
        /// The run's record key. It is chosen when the upload is prepared and then kept, so that a retry can't
        /// create a second copy. Another app's key, if that app had already saved the same workout.
        public fileprivate(set) var key: String
        /// The DID of the account that was signed in when the run started, or that imported it.
        public let account: String
        public let startedAt: Date
        public fileprivate(set) var phase: Phase

        /// This phone's copy of the run, once there is one.
        fileprivate var copy: Copy? {
            switch phase {
            case .waiting(let copy): copy
            case .uploaded(let copy), .uploadingAgain(let copy): copy
            case .deleting, .deleted: nil
            }
        }

        fileprivate var isUploadable: Bool {
            switch phase {
            case .waiting, .uploadingAgain: true
            case .uploaded, .deleting, .deleted: false
            }
        }
    }

    public enum Phase: Sendable {
        /// Not in the account yet, as far as this phone knows. It has a copy once an upload has been prepared.
        case waiting(Copy?)
        /// The account has it.
        case uploaded(Copy)
        /// The account lost a run it once had, and the runner asked for this phone's copy to go back.
        /// The recorder's original is gone by then.
        case uploadingAgain(Copy)
        /// The runner deleted it, and the account hasn't confirmed that yet. The keys are those of
        /// every record of the workout that has to go, because another app may have saved it too.
        case deleting(keys: Set<String>)
        /// The account has confirmed the delete. What this phone has is still to be removed.
        case deleted
    }

    /// What this phone keeps of a run once an upload has been prepared.
    public struct Copy: Sendable {
        fileprivate enum Content: Sendable {
            /// The track file, and an early build's copy of the same run until this one has replaced it.
            case prepared(PreparedRun, replacing: EarlyUpload?)
            /// What an early build prepared or uploaded: the activity, and the compressed recording beside it.
            case early(EarlyUpload)
        }

        fileprivate var content: Content
        /// Which version of the recording it was made from. Nil if the build that made it didn't keep this.
        fileprivate let generation: UUID?
        fileprivate let revision: Int?

        fileprivate var activity: ActivityRecord {
            switch content {
            case .prepared(let run, _): run.activity
            case .early(let early): early.activity
            }
        }

        fileprivate var early: EarlyUpload? {
            switch content {
            case .prepared(_, let early): early
            case .early(let early): early
            }
        }
    }

    fileprivate struct EarlyUpload: Codable, Sendable {
        let activity: ActivityRecord
        let recordingSHA256: String
        let fileCID: String
    }

    /// What became of the recorder's original of a run that is finished with.
    public enum Reclaimed: Equatable, Sendable {
        case freed
        /// The clock changed during this run, so the uploaded file may lack parts that only the recorder has.
        case keptForItsDetail
        /// The run was saved again after the upload, so the recorder has data the account doesn't.
        case changedSinceUpload
        /// The recorder is still using it. It can be freed later.
        case inUse
        /// The run isn't finished with yet.
        case notDue
    }

    private let root: URL
    private let recorder: Recorder

    public init(directory: URL, recorder: Recorder) throws {
        try Self.createDirectory(directory)
        root = directory
        self.recorder = recorder
    }

    /// Every run this phone can read, newest first. `unreadableItems` lists the others.
    public func items() throws -> [Item] { try contents().items }

    /// Runs whose upload details can't be read. Their recordings and track files are left alone.
    public func unreadableItems() throws -> [RunID] { try contents().unreadable }

    func contents() throws -> (items: [Item], unreadable: [RunID]) {
        var items: [Item] = [], unreadable: [RunID] = []
        for name in try Self.onDisk({ try FileManager.default.contentsOfDirectory(atPath: root.path) }) {
            guard let id = UUID(uuidString: name).map(RunID.init) else { continue }
            // One damaged file must not hide or stop the other runs.
            do { if let item = try load(id) { items.append(item) } } catch { unreadable.append(id) }
        }
        return (items.sorted { $0.startedAt > $1.startedAt }, unreadable)
    }

    // ── Uploads ──

    /// Assigns a run to an account. A run that already belongs to one stays there.
    public func add(_ run: RunRecord, account: String) throws {
        do {
            if let item = try load(run.id) {
                guard item.account == account else { throw RunSpaceError.conflict }
                return
            }
        } catch is DecodingError {
            // Nothing says where this run belongs any more. If an earlier upload reached the account,
            // the next one finds that record instead of making a second.
        }
        try Self.createDirectory(directory(run.id))
        try write(Item(id: run.id, key: RecordKey.make(), account: account, startedAt: run.startedAt, phase: .waiting(nil)))
        try Self.onDisk { try Self.synchronize(root) }
    }

    /// Uploads a saved run and returns once the host has it. Returns false if there is nothing to upload:
    /// the run is unfinished, or the runner deleted it.
    public func upload(_ id: RunID, to space: RunSpace, clientID: String, device: ActivityRecord.Device) async throws -> Bool {
        guard let item = try load(id) else { return false }
        switch item.phase {
        case .deleting, .deleted: return false
        case .uploaded: return true
        case .waiting, .uploadingAgain: break
        }
        guard let (run, copy) = try await prepare(item, clientID: clientID, device: device) else { return false }
        let key = try await space.save(run, file: file(id), for: item.account)
        // The runner may have deleted the run meanwhile. The delete then follows this upload.
        guard var current = try load(id), current.isUploadable else { return false }
        current.key = key
        var uploaded = copy
        // A FIT file that couldn't hold the whole run doesn't replace the recording.
        if !run.keepsRecording { uploaded.content = .prepared(run, replacing: nil) }
        current.phase = .uploaded(uploaded)
        try write(current)
        // A leftover copy does no harm.
        if !run.keepsRecording { try? FileManager.default.removeItem(at: earlyFile(id)) }
        return true
    }

    /// Queues this phone's copy of a run that is no longer in the account.
    public func uploadAgain(key: String, account: String) throws -> RunID {
        guard var item = try items().first(where: { $0.key == key && $0.account == account }), let copy = item.copy,
              isIntact(copy, of: item.id) else { throw RunSpaceError.damaged }
        guard case .uploaded = item.phase else { return item.id }
        item.phase = .uploadingAgain(copy)
        try write(item)
        return item.id
    }

    // ── Copies ──

    /// The runs that have been uploaded and that this phone has a copy of, newest first.
    /// Without an account, it returns every account's.
    public func savedCopies(account: String?) throws -> [RunSpace.Run] {
        try items().compactMap { item in
            guard account == nil || item.account == account else { return nil }
            switch item.phase {
            case .uploaded(let copy), .uploadingAgain(let copy): return .init(key: item.key, activity: copy.activity)
            case .waiting, .deleting, .deleted: return nil
            }
        }
    }

    /// The track from this phone's copy, or nil if there is none or it is damaged.
    public func file(for key: String, account: String?) throws -> RunFile? {
        guard let item = try items().first(where: { $0.key == key && (account == nil || $0.account == account) }) else { return nil }
        switch item.copy?.content {
        case .prepared(let run, _): return run.matches(file(item.id)) ? try RunFile(Data(contentsOf: file(item.id))) : nil
        case .early(let early): return try earlyRecording(early, of: item.id).map { try RunFile(recording: $0) }
        case nil: return nil
        }
    }

    private func isIntact(_ copy: Copy, of id: RunID) -> Bool {
        switch copy.content {
        case .prepared(let run, _): run.matches(file(id))
        case .early(let early): earlyRecording(early, of: id) != nil
        }
    }

    /// The recording JSON an early build kept as this phone's copy, or nil if there is none or it is damaged.
    private func earlyRecording(_ early: EarlyUpload, of id: RunID) -> Data? {
        guard let compressed = try? Data(contentsOf: earlyFile(id)), PreparedRun.cid(compressed) == early.fileCID else { return nil }
        return try? Gzip.decompress(compressed)
    }

    // ── Deletes ──

    /// Saves that the runner deleted a workout, which can have several records, before anything is sent.
    /// If a reply is then lost, this phone doesn't upload it again, and `items` still lists what has to go.
    public func requestDelete(of keys: Set<String>, account: String) throws {
        for var item in try items() where item.account == account && keys.contains(item.key) {
            switch item.phase {
            case .waiting, .uploaded, .uploadingAgain: item.phase = .deleting(keys: keys)
            case .deleting(let earlier): item.phase = .deleting(keys: earlier.union(keys))
            case .deleted: continue
            }
            try write(item)
        }
    }

    /// The account no longer has any of these records. Once every record the runner asked to delete is gone,
    /// `reclaim` removes what this phone has of the workout.
    public func confirmDelete(of keys: Set<String>, account: String) throws {
        for var item in try items() where item.account == account {
            guard case .deleting(let waiting) = item.phase, !waiting.isDisjoint(with: keys) else { continue }
            let left = waiting.subtracting(keys)
            item.phase = left.isEmpty ? .deleted : .deleting(keys: left)
            try write(item)
        }
    }

    /// Frees the recorder's original of an uploaded run. For a deleted run, removes everything this phone has.
    public func reclaim(_ id: RunID) async throws -> Reclaimed {
        guard let item = try load(id) else { return .freed }
        let original = try await recorder.savedRuns().first { $0.id == id }
        switch item.phase {
        case .waiting, .uploadingAgain, .deleting: return .notDue
        case .uploaded(let copy):
            guard let original else { return .freed }
            if case .prepared(let run, _) = copy.content, run.keepsRecording { return .keptForItsDetail }
            if let revision = copy.revision, original.generation != copy.generation || original.revision != revision {
                return .changedSinceUpload
            }
            return try await retire(original) ? .freed : .inUse
        case .deleted:
            if let original, try await !retire(original) { return .inUse }
            try remove(id)
            return .freed
        }
    }

    private func retire(_ original: RunRecord) async throws -> Bool {
        try await recorder.retireSaved(original.id, generation: original.generation, revision: original.revision)
    }

    /// Forgets a run that was discarded instead of saved.
    public func remove(_ id: RunID) throws {
        guard FileManager.default.fileExists(atPath: directory(id).path) else { return }
        try Self.onDisk {
            try FileManager.default.removeItem(at: directory(id))
            try Self.synchronize(root)
        }
    }

    /// Fixes what will be uploaded before the first attempt, so that every retry is identical.
    private func prepare(_ item: Item, clientID: String, device: ActivityRecord.Device) async throws -> (PreparedRun, Copy)? {
        let file = file(item.id), early = item.copy?.early
        if let copy = item.copy, case .prepared(let run, _) = copy.content, run.matches(file) { return (run, copy) }
        // The recorder freed a run that uploads again, so an early build's copy is the only recording of it.
        var recording: Data?
        if case .uploadingAgain = item.phase { recording = early.flatMap { earlyRecording($0, of: item.id) } }
        let inspection = if let recording { try RecordingInspection(json: recording) } else { try await recorder.inspect(item.id) }
        guard inspection.run.state == .saved else { return nil }
        // A key already used in an attempt stays, because that attempt may have reached the account.
        let key = item.copy == nil ? RecordKey.make() : item.key
        let run = try await Task.detached(priority: .utility) {
            try PreparedRun(inspection: inspection, key: key, clientID: clientID, device: device, file: file,
                            replacing: early?.recordingSHA256)
        }.value
        let copy = Copy(content: .prepared(run, replacing: early), generation: inspection.run.generation, revision: inspection.run.revision)
        guard var current = try load(item.id) else { return nil }
        switch current.phase {
        case .waiting: current.phase = .waiting(copy)
        case .uploadingAgain: current.phase = .uploadingAgain(copy)
        case .uploaded, .deleting, .deleted: return nil
        }
        current.key = key
        try write(current)
        return (run, copy)
    }

    // ── Files ──

    private func directory(_ id: RunID) -> URL { root.appendingPathComponent(id.value.uuidString.lowercased(), isDirectory: true) }
    private func file(_ id: RunID) -> URL { directory(id).appendingPathComponent("run.fit") }
    private func earlyFile(_ id: RunID) -> URL { directory(id).appendingPathComponent("recording.json.gz") }
    private func itemFile(_ id: RunID) -> URL { directory(id).appendingPathComponent("item.json") }

    private func load(_ id: RunID) throws -> Item? {
        let body: Data
        do { body = try Data(contentsOf: itemFile(id)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        catch { throw Self.storageError(error) }
        return try JSONDecoder().decode(StoredItem.self, from: body).item
    }

    private func write(_ item: Item) throws {
        let body = try JSONEncoder().encode(StoredItem(item))
        try Self.onDisk {
            try body.write(to: itemFile(item.id), options: .atomic)
            try Self.synchronize(itemFile(item.id))
            try Self.synchronize(directory(item.id))
        }
    }

    private static func createDirectory(_ url: URL) throws {
        try onDisk {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var url = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
    }

    private static func synchronize(_ url: URL) throws {
        let handle = open(url.path, O_RDONLY)
        guard handle >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(handle) }
        guard fsync(handle) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    /// Turns whatever the file system throws into what a caller can act on.
    static func onDisk<Value>(_ work: () throws -> Value) throws(RunSpaceError) -> Value {
        do { return try work() } catch { throw storageError(error) }
    }

    private static func storageError(_ error: any Error) -> RunSpaceError {
        switch error {
        case CocoaError.fileWriteOutOfSpace, POSIXError.ENOSPC: .phoneFull
        default: .phoneStorage(String(describing: error))
        }
    }
}

/// `item.json`, as every build has written it. Field and phase names must not change.
private struct StoredItem: Codable {
    enum Phase: String, Codable { case waiting, uploaded, uploadingAgain, deleting, deleted }

    let id: RunID
    let key: String
    let account: String
    let startedAt: Date
    /// Missing in items from earlier builds, which had the flags below instead.
    var phase: Phase?
    /// The records to delete. Missing in items from earlier builds, which deleted only `key`.
    var deletes: Set<String>?
    var prepared: PreparedRun?
    var generation: UUID?
    var revision: Int?
    var upload: RunQueue.EarlyUpload?
    var isDone: Bool?
    var isDeleted: Bool?
    var deleteRequested: Bool?
    var uploadsAgain: Bool?

    init(_ item: RunQueue.Item) {
        id = item.id; key = item.key; account = item.account; startedAt = item.startedAt
        phase = switch item.phase {
        case .waiting: .waiting
        case .uploaded: .uploaded
        case .uploadingAgain: .uploadingAgain
        case .deleting: .deleting
        case .deleted: .deleted
        }
        upload = item.copy?.early
        if case .prepared(let run, _) = item.copy?.content { prepared = run }
        generation = item.copy?.generation
        revision = item.copy?.revision
        if case .deleting(let keys) = item.phase { deletes = keys }
    }

    var item: RunQueue.Item {
        get throws {
            let content: RunQueue.Copy.Content? = if let prepared { .prepared(prepared, replacing: upload) } else { upload.map { .early($0) } }
            let copy = content.map { RunQueue.Copy(content: $0, generation: generation, revision: revision) }
            func needed() throws -> RunQueue.Copy {
                guard let copy else {
                    throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "An uploaded run without a copy"))
                }
                return copy
            }
            let phase: RunQueue.Phase = switch self.phase ?? earlierPhase {
            case .waiting: .waiting(copy)
            case .uploaded: .uploaded(try needed())
            case .uploadingAgain: .uploadingAgain(try needed())
            case .deleting: .deleting(keys: deletes ?? [key])
            case .deleted: .deleted
            }
            return .init(id: id, key: key, account: account, startedAt: startedAt, phase: phase)
        }
    }

    private var earlierPhase: Phase {
        if isDeleted == true { return .deleted }
        if deleteRequested == true { return .deleting }
        if isDone == true { return .uploaded }
        return uploadsAgain == true ? .uploadingAgain : .waiting
    }
}
