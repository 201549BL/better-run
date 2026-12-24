import Atproto
import Foundation
import RecorderCore

/// This phone's copies of an account's runs, and which of them still have to upload.
/// The recorder keeps the original until its upload has been read back. The track file stays
/// here afterwards, so that History works offline, until the runner deletes the run.
public actor RunQueue {
    public struct Item: Codable, Identifiable, Sendable {
        public let id: RunID
        /// The run's record key. It is chosen when the upload is prepared and then kept, so that a retry can't
        /// create a second copy. Another app's key, if that app had already saved the same workout.
        public fileprivate(set) var key: String
        /// The DID of the account that was signed in when the run started, or that imported it.
        public let account: String
        public let startedAt: Date
        fileprivate var prepared: PreparedRun?
        /// What an early build prepared or uploaded: the activity, and the compressed recording beside it.
        fileprivate var upload: EarlyUpload?
        fileprivate var generation: UUID?
        fileprivate var revision: Int?
        /// Nothing is left to upload: the account has the run, or the runner deleted it.
        public fileprivate(set) var isDone = false
        /// Optional, because items written by earlier builds don't have it.
        fileprivate var isDeleted: Bool?
    }

    fileprivate struct EarlyUpload: Codable, Sendable {
        let activity: ActivityRecord
        let recordingSHA256: String
        let fileCID: String
    }

    private let root: URL
    private let recorder: Recorder

    public init(directory: URL, recorder: Recorder) throws {
        try Self.createDirectory(directory)
        root = directory
        self.recorder = recorder
    }

    public func items() throws -> [Item] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
            .compactMap { try load(RunID($0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    /// Assigns a run to an account. A run that already belongs to one stays there.
    public func add(_ run: RunRecord, account: String) throws {
        if let item = try load(run.id) {
            guard item.account == account else { throw RunSpaceError.conflict }
            return
        }
        try Self.createDirectory(directory(run.id))
        try write(Item(id: run.id, key: RecordKey.make(), account: account, startedAt: run.startedAt))
        try Self.synchronize(root)
    }

    /// Uploads a saved run and returns once the host has it. Does nothing for an unfinished run.
    public func upload(_ id: RunID, to space: RunSpace, clientID: String, device: ActivityRecord.Device) async throws -> Bool {
        guard let item = try load(id) else { return false }
        if item.isDone { return true }
        guard let run = try await prepare(item, clientID: clientID, device: device) else { return false }
        let key = try await space.save(run, file: file(id), for: item.account)
        guard var current = try load(id) else { return false }
        current.key = key
        current.isDone = true
        try write(current)
        try? FileManager.default.removeItem(at: earlyFile(id))
        return true
    }

    /// The account's uploaded runs that this phone has a copy of, newest first.
    public func savedCopies(account: String) throws -> [RunSpace.Run] {
        try items().filter { $0.account == account && $0.isDone && $0.isDeleted != true }
            .compactMap { item in (item.prepared?.activity ?? item.upload?.activity).map { .init(key: item.key, activity: $0) } }
    }

    /// The track from this phone's copy, or nil if there is none or it is damaged.
    public func file(for key: String, account: String) throws -> RunFile? {
        guard let item = try items().first(where: { $0.key == key && $0.account == account }), item.isDeleted != true else { return nil }
        if let prepared = item.prepared {
            return prepared.matches(file(item.id)) ? try RunFile(Data(contentsOf: file(item.id))) : nil
        }
        guard let upload = item.upload, let compressed = try? Data(contentsOf: earlyFile(item.id)),
              PreparedRun.cid(compressed) == upload.fileCID else { return nil }
        return try RunFile(recording: Gzip.decompress(compressed))
    }

    /// Frees the recorder's original of a finished item, and this phone's copy too if the runner
    /// deleted the run. Returns false if the recorder is still using it.
    public func reclaim(_ id: RunID) async throws -> Bool {
        guard let item = try load(id), item.isDone else { return false }
        // The clock changed during this run, so the uploaded file may lack parts that only the recorder has.
        if item.prepared?.keepsRecording == true, item.isDeleted != true { return true }
        if let saved = try await recorder.savedRuns().first(where: { $0.id == id }) {
            // A run saved again since the upload has data the host doesn't.
            if let revision = item.revision, saved.generation != item.generation || saved.revision != revision { return false }
            guard try await recorder.retireSaved(id, generation: saved.generation, revision: saved.revision) else { return false }
        }
        if item.isDeleted == true { try remove(id) }
        return true
    }

    /// Stops a run that was deleted from the ring from uploading again, and lets `reclaim` remove its copy.
    public func markDeleted(key: String, account: String) throws {
        guard var item = try items().first(where: { $0.key == key && $0.account == account }) else { return }
        item.isDone = true
        item.isDeleted = true
        try write(item)
    }

    /// Forgets a run that was discarded instead of saved.
    public func remove(_ id: RunID) throws {
        guard try load(id) != nil else { return }
        try FileManager.default.removeItem(at: directory(id))
        try Self.synchronize(root)
    }

    /// Fixes what will be uploaded before the first attempt, so that every retry is identical.
    private func prepare(_ item: Item, clientID: String, device: ActivityRecord.Device) async throws -> PreparedRun? {
        let file = file(item.id)
        if let prepared = item.prepared, prepared.matches(file) { return prepared }
        let inspection = try await recorder.inspect(item.id)
        guard inspection.run.state == .saved else { return nil }
        // A key already used in an attempt stays, because that attempt may have reached the account.
        let key = item.prepared == nil && item.upload == nil ? RecordKey.make() : item.key
        let prepared = try await Task.detached(priority: .utility) {
            try PreparedRun(inspection: inspection, key: key, clientID: clientID, device: device, file: file,
                            replacing: item.upload?.recordingSHA256)
        }.value
        guard var current = try load(item.id), !current.isDone else { return nil }
        current.key = key
        current.prepared = prepared
        current.generation = inspection.run.generation
        current.revision = inspection.run.revision
        try write(current)
        return prepared
    }

    // ── Files ──

    private func directory(_ id: RunID) -> URL { root.appendingPathComponent(id.value.uuidString.lowercased(), isDirectory: true) }
    private func file(_ id: RunID) -> URL { directory(id).appendingPathComponent("run.fit") }
    private func earlyFile(_ id: RunID) -> URL { directory(id).appendingPathComponent("recording.json.gz") }
    private func itemFile(_ id: RunID) -> URL { directory(id).appendingPathComponent("item.json") }

    private func load(_ id: RunID) throws -> Item? {
        do { return try JSONDecoder().decode(Item.self, from: Data(contentsOf: itemFile(id))) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func write(_ item: Item) throws {
        try JSONEncoder().encode(item).write(to: itemFile(item.id), options: .atomic)
        try Self.synchronize(itemFile(item.id))
        try Self.synchronize(directory(item.id))
    }

    private static func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private static func synchronize(_ url: URL) throws {
        let handle = open(url.path, O_RDONLY)
        guard handle >= 0 else { throw AtprotoError.storage }
        defer { close(handle) }
        guard fsync(handle) == 0 else { throw AtprotoError.storage }
    }
}
