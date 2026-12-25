import Atproto
import CryptoKit
import Foundation
import RecorderCore
import TrackFiles

public enum RunSpaceError: Error, Equatable, Sendable {
    /// Only a saved run can be uploaded.
    case unfinished
    /// The stored data doesn't match what was uploaded.
    case damaged
    /// The run belongs to another account, or another recording already uses its key.
    case conflict
    /// This phone's storage is full.
    case phoneFull
    /// This phone couldn't read or write one of its own files, for this reason.
    case phoneStorage(String)
}

/// The runner's private ring on their own PDS, where every run lives.
///
/// A run is one shared activity record with its track file attached, so any app can read all of it.
/// The ring is still a draft in for-my.space, so its address is defined only here and in the
/// Worker's OAuth scope. https://tangled.org/larakin.systems/for-my/pulls/20
public struct RunSpace: Sendable {
    static let ringType = "space.for-my.ring"
    static let ringKey = "private"
    /// Where the first builds stored a run's recording. Still read and deleted, but never written.
    static let recordingCollection = "app.better-run.recording"
    static let maximumRecordingBytes = 64 * 1024 * 1024

    public struct Run: Equatable, Sendable {
        public let key: String
        public let activity: ActivityRecord
        /// From the runner's public records instead of the ring. Better Run only reads those.
        public let isPublic: Bool
        /// Other records of the same workout.
        public internal(set) var copies: [Run] = []

        init(key: String, activity: ActivityRecord, isPublic: Bool = false) {
            self.key = key; self.activity = activity; self.isPublic = isPublic
        }

        /// Every record of the workout that Better Run may delete.
        public var privateKeys: Set<String> { Set(([self] + copies).filter { !$0.isPublic }.map(\.key)) }

        private var trackHolder: Run? {
            let records = [self] + copies
            return records.first { $0.activity.file != nil } ?? records.first { !$0.isPublic && $0.activity.hasSeparateRecording }
        }
        public var hasTrack: Bool { trackHolder != nil }
        fileprivate var track: Run? { trackHolder }
    }

    /// Where the next page starts, in the ring and in the public records.
    public struct Cursor: Equatable, Sendable {
        let ring: String?
        let shared: String?
    }

    public struct Page: Sendable {
        public let runs: [Run]
        /// Every key the ring listed, in its order, including those of records that can't be read.
        public let ringKeys: [String]
        public let cursor: Cursor?
        /// The ring was read, but the public records couldn't be.
        public let missesPublicRuns: Bool
    }

    private struct Recording: Decodable {
        let file: ActivityRecord.Blob
        /// The size and hash of the JSON before compression.
        let bytes: Int
        let sha256: String
    }

    private struct Stored: Decodable { let value: JSONValue }

    private let session: AtprotoSession

    public init(session: AtprotoSession) { self.session = session }

    // ── Ring ──

    /// Creates the ring if the runner has none. Another app may have made it, so an existing
    /// ring's members and settings are left alone.
    public func prepare() async throws {
        let account = try await account()
        do {
            _ = try await session.call("com.atproto.space.getSpace", as: account, query: ["space": address(account)])
        } catch AtprotoError.rejected(_, name: "SpaceNotFound") {
            do {
                _ = try await session.call("com.atproto.space.createSpace", as: account, body: .json(.object([
                    "spaceType": .string(Self.ringType),
                    "skey": .string(Self.ringKey),
                    "policy": .object(["$type": .string("com.atproto.memberspace.policy")]),
                ])))
            } catch AtprotoError.rejected(_, name: "SpaceAlreadyExists") {}
        }
    }

    // ── Runs ──

    /// Uploads a run and reads it back, so the recorder's original can go. Safe to repeat until it succeeds.
    /// `owner` is the account the run belongs to, in case the runner has since switched.
    /// Returns the workout's key, which is another record's if an app had already saved the same workout.
    public func save(_ run: PreparedRun, file: URL, for owner: String) async throws -> String {
        let account = try await account()
        guard account == owner else { throw AtprotoError.signedOut }
        let existing = try await record(ActivityRecord.collection, key: run.key, account: account)
        // A record that can't be read isn't this run, so it's a conflict below.
        let saved = try? existing?.value.decoded(as: ActivityRecord.self).sources?.first?.originalFileSha256
        guard existing == nil || saved == run.fileSHA256 || saved != nil && saved == run.replacedSHA256 else { throw RunSpaceError.conflict }

        struct Uploaded: Decodable { let blob: ActivityRecord.Blob }
        let blob = try decode(Uploaded.self, from: await session.call(
            "com.atproto.repo.uploadBlob", as: account, body: .file(file, type: RunDocument.mimeType)
        )).blob
        guard blob.ref.link == run.fileCID else { throw RunSpaceError.damaged }

        if existing == nil, let copy = try await copy(of: run) { return copy }
        // An earlier attempt may have written the activity, and the runner may have edited it since.
        if existing == nil || saved != run.fileSHA256 {
            var activity = run.activity
            // The host may have its own name for the file's type, and the record has to use the same one.
            activity.sources?[0].file = blob
            var record = try JSONValue(encoding: activity)
            if case .object(let old)? = existing?.value, case .object(let new) = record {
                record = .object(old.merging(new) { _, new in new })
            }
            try await put(ActivityRecord.collection, key: run.key, record: record, account: account)
        }

        guard let written = try await record(ActivityRecord.collection, key: run.key, account: account)?.value.decoded(as: ActivityRecord.self),
              let attached = written.file, attached.ref.link == run.fileCID else { throw RunSpaceError.damaged }
        _ = try await contents(of: attached, isPublic: false, account: account)
        return run.key
    }

    /// The key of another record of the same workout in the ring. Nothing saved before the run started can be one.
    private func copy(of run: PreparedRun) async throws -> String? {
        let earliest = RecordKey.encode(microseconds: UInt64(max(0, (run.activity.start ?? .distantPast).timeIntervalSince1970 - 86_400) * 1_000_000), clock: 0)
        var saved: [Run] = [], cursor: String?
        repeat {
            let page = try await ring(after: cursor, limit: 100)
            saved += page.runs
            cursor = page.runs.last.map { $0.key < earliest } == true ? nil : page.cursor
        } while cursor != nil
        let group = Workouts.grouped(saved + [Run(key: run.key, activity: run.activity)]).first { $0.contains { $0.key == run.key } }
        return group?.first { $0.key != run.key }?.key
    }

    /// Every run in the ring and in the runner's public records, a page of each at a time. Includes runs other
    /// apps saved, and skips records it can't read. `RunHistory` puts the pages together.
    public func list(after cursor: Cursor? = nil, limit: Int = 50) async throws -> Page {
        async let shared: Result<Records, any Error> = {
            guard cursor == nil || cursor?.shared != nil else { return .success(Records()) }
            do { return .success(try await publicRuns(after: cursor?.shared, limit: limit)) } catch { return .failure(error) }
        }()
        let ring = cursor == nil || cursor?.ring != nil ? try await ring(after: cursor?.ring, limit: limit) : Records()
        let found = await shared
        try Task.checkCancellation()
        // The page says that the public runs are missing.
        let open = (try? found.get()) ?? Records()
        let next = Cursor(ring: ring.cursor, shared: open.cursor)
        return Page(runs: ring.runs + open.runs, ringKeys: ring.keys, cursor: next == Cursor(ring: nil, shared: nil) ? nil : next,
                    missesPublicRuns: (try? found.get()) == nil)
    }

    /// Each workout once, newest first, whichever apps saved it and wherever.
    static func merged(_ runs: [Run]) -> [Run] {
        Workouts.grouped(runs).map { group in
            var run = group[0]
            run.copies = Array(group.dropFirst())
            return run
        }
    }

    private struct Records {
        var runs: [Run] = []
        var keys: [String] = []
        var cursor: String?
    }

    private func ring(_ collection: String = ActivityRecord.collection, after cursor: String?, limit: Int) async throws -> Records {
        struct Page: Decodable {
            struct Item: Decodable { let rkey: String; let value: JSONValue? }
            let cursor: String?
            let records: [Item]
        }
        let account = try await account()
        var query = repository(account)
        query["collection"] = collection
        query["limit"] = String(limit)
        query["cursor"] = cursor
        do {
            let page = try decode(Page.self, from: await session.call("com.atproto.space.listRecords", as: account, query: query))
            return Records(runs: page.records.compactMap { item in
                (try? item.value?.decoded(as: ActivityRecord.self)).map { Run(key: item.rkey, activity: $0) }
            }, keys: page.records.map(\.rkey), cursor: page.cursor)
        } catch AtprotoError.rejected(_, name: "SpaceNotFound") {
            // Nothing has been saved to this account yet. The first upload creates the ring.
            return Records()
        } catch let error as AtprotoError where Self.isMissing(error) { return Records() }
    }

    private func publicRuns(after cursor: String?, limit: Int) async throws -> Records {
        struct Page: Decodable {
            struct Item: Decodable { let uri: String; let value: JSONValue }
            let cursor: String?
            let records: [Item]
        }
        var query = ["repo": try await account(), "collection": ActivityRecord.collection, "limit": String(limit)]
        query["cursor"] = cursor
        let page = try decode(Page.self, from: await session.publicCall("com.atproto.repo.listRecords", query: query))
        return Records(runs: page.records.compactMap { item in
            guard let key = item.uri.split(separator: "/").last, let activity = try? item.value.decoded(as: ActivityRecord.self) else { return nil }
            return Run(key: String(key), activity: activity, isPublic: true)
        }, cursor: page.cursor)
    }

    /// The run's track, or nil if no record of it has one.
    public func file(for run: Run) async throws -> RunFile? {
        guard let holder = run.track else { return nil }
        let account = try await account()
        if let file = holder.activity.file {
            return try RunFile(await contents(of: file, isPublic: holder.isPublic, account: account))
        }
        return try await earlyRecording(holder.key, account: account).map { try RunFile(recording: $0) }
    }

    /// The JSON an early build stored beside a run's activity.
    private func earlyRecording(_ key: String, account: String) async throws -> Data? {
        guard let stored = try await record(Self.recordingCollection, key: key, account: account) else { return nil }
        let recording = try stored.value.decoded(as: Recording.self)
        guard recording.bytes <= Self.maximumRecordingBytes else { throw RunSpaceError.damaged }
        let json = try Gzip.decompress(await contents(of: recording.file, isPublic: false, account: account))
        guard json.count == recording.bytes, PreparedRun.hex(SHA256.hash(data: json)) == recording.sha256 else { throw RunSpaceError.damaged }
        return json
    }

    private func contents(of file: ActivityRecord.Blob, isPublic: Bool, account: String) async throws -> Data {
        let data: Data
        if isPublic {
            data = try await session.publicCall("com.atproto.sync.getBlob", query: ["did": account, "cid": file.ref.link],
                                                maximumBytes: Self.maximumRecordingBytes).body
        } else {
            var query = repository(account)
            query["cid"] = file.ref.link
            data = try await session.call("com.atproto.space.getBlob", as: account, query: query, maximumBytes: Self.maximumRecordingBytes).body
        }
        guard PreparedRun.cid(data) == file.ref.link else { throw RunSpaceError.damaged }
        return data
    }

    /// Deletes the activity, and first the recording an early build may have stored beside it, so an interrupted
    /// delete still shows in History and can be repeated.
    /// `owner` is the account it is deleted from, in case the runner has since switched. Succeeds if they are already gone.
    public func delete(_ key: String, for owner: String) async throws {
        for collection in [Self.recordingCollection, ActivityRecord.collection] {
            try await deleteRecord(collection, key: key, account: owner)
        }
    }

    // ── Runs from the first builds ──

    /// The keys of the runs whose recording an early build stored beside the activity.
    public func earlyRuns() async throws -> [String] {
        var keys: [String] = [], cursor: String?
        repeat {
            let page = try await ring(Self.recordingCollection, after: cursor, limit: 100)
            keys += page.keys
            cursor = page.cursor
        } while cursor != nil
        return keys
    }

    /// Saves an early build's run again as one record with a track file, and then deletes the recording beside it.
    /// `keep` gets that recording first, because the file can't hold all of it, and nothing changes if it throws.
    /// Safe to repeat until it succeeds.
    public func convert(_ key: String, keep: (Data) throws -> Void) async throws {
        let account = try await account()
        guard let recording = try await earlyRecording(key, account: account) else { return }
        try keep(recording)
        let old = try await record(ActivityRecord.collection, key: key, account: account)?.value.decoded(as: ActivityRecord.self)
        if let old, old.file != nil {
            // An earlier attempt got this far.
            guard try await file(for: Run(key: key, activity: old)) != nil else { throw RunSpaceError.damaged }
        } else {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            // The system empties the temporary folder itself.
            defer { try? FileManager.default.removeItem(at: file) }
            var run = try PreparedRun(inspection: RecordingInspection(json: recording), key: key, clientID: await session.clientID(),
                                      device: old?.device ?? .init(manufacturer: "Apple", model: "iPhone"), file: file,
                                      replacing: PreparedRun.hex(SHA256.hash(data: recording)))
            if let old { run.activity.createdAt = old.createdAt }
            _ = try await save(run, file: file, for: account)
        }
        try await deleteRecord(Self.recordingCollection, key: key, account: account)
    }

    // ── Records ──

    private func account() async throws -> String {
        guard let account = try await session.account() else { throw AtprotoError.signedOut }
        return account
    }

    private func address(_ account: String) -> String { "at:space/\(account)/\(Self.ringType)/\(Self.ringKey)" }

    private func repository(_ account: String) -> [String: String] { ["space": address(account), "repo": account] }

    private func record(_ collection: String, key: String, account: String) async throws -> Stored? {
        let query = repository(account).merging(["collection": collection, "rkey": key]) { first, _ in first }
        do {
            return try decode(Stored.self, from: await session.call("com.atproto.space.getRecord", as: account, query: query))
        } catch let error as AtprotoError where Self.isMissing(error) { return nil }
    }

    private func put(_ collection: String, key: String, record: JSONValue, account: String) async throws {
        var body = repository(account).merging(["collection": collection, "rkey": key]) { first, _ in first }.mapValues(JSONValue.string)
        body["record"] = record
        let written = JSONValue.object(body)
        // A cancelled write could still land after a delete that follows it, so this always waits for the reply.
        _ = try await Task { try await session.call("com.atproto.space.putRecord", as: account, body: .json(written)) }.value
    }

    private func deleteRecord(_ collection: String, key: String, account: String) async throws {
        let address = repository(account).merging(["collection": collection, "rkey": key]) { first, _ in first }
        do {
            _ = try await session.call("com.atproto.space.deleteRecord", as: account, body: .json(.object(address.mapValues(JSONValue.string))))
        } catch AtprotoError.rejected(_, name: "SpaceNotFound") {
        } catch let error as AtprotoError where Self.isMissing(error) {}
    }

    /// A ring nobody has written to yet has no repo, which means the same as no record.
    private static func isMissing(_ error: AtprotoError) -> Bool {
        guard case .rejected(_, let name?) = error else { return false }
        return ["RecordNotFound", "RepoNotFound"].contains(name)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from response: AtprotoResponse) throws -> Value {
        do { return try JSONDecoder().decode(type, from: response.body) } catch { throw AtprotoError.invalidResponse }
    }
}
