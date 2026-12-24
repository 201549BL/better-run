import Atproto
import CryptoKit
import Foundation

public enum RunSpaceError: Error, Equatable, Sendable {
    /// Only a saved run can be uploaded.
    case unfinished
    /// The stored data doesn't match what was uploaded.
    case damaged
    /// Another recording already uses this run's key.
    case conflict
}

/// The runner's private ring on their own PDS, where every run lives.
///
/// A run is two records under one key: the shared activity, and Better Run's original recording.
/// The ring is still a draft in for-my.space, so its address is defined only here and in the
/// Worker's OAuth scope. https://tangled.org/larakin.systems/for-my/pulls/20
public struct RunSpace: Sendable {
    static let ringType = "space.for-my.ring"
    static let ringKey = "private"
    static let recordingCollection = "app.better-run.recording"
    static let maximumRecordingBytes = 64 * 1024 * 1024

    public struct Run: Equatable, Sendable {
        public let key: String
        public let activity: ActivityRecord
    }

    public struct Page: Sendable {
        public let runs: [Run]
        /// Every record's key in the order listed, including records that can't be read.
        public let keys: [String]
        public let cursor: String?
    }

    private struct Recording: Codable, Equatable {
        struct Subject: Codable, Equatable { let uri: String; let cid: String }
        struct File: Codable, Equatable {
            struct Link: Codable, Equatable {
                let link: String
                enum CodingKeys: String, CodingKey { case link = "$link" }
            }
            let type: String
            let ref: Link
            let mimeType: String
            let size: Int
            enum CodingKeys: String, CodingKey { case type = "$type", ref, mimeType, size }
        }
        var type = RunSpace.recordingCollection
        let subject: Subject
        let file: File
        /// The recorder's format version, and the size and hash of the JSON before compression.
        let format: Int
        let bytes: Int
        let sha256: String
        let createdAt: String
        enum CodingKeys: String, CodingKey { case type = "$type", subject, file, format, bytes, sha256, createdAt }
    }

    private struct Stored: Decodable { let uri: String; let cid: String; let value: JSONValue }
    private struct Written: Decodable { let uri: String; let cid: String }

    private let session: AtprotoSession

    public init(session: AtprotoSession) { self.session = session }

    // ── Ring ──

    /// Creates the ring if the runner has none. Another app may have made it, so an existing
    /// ring's members and settings are left alone.
    public func prepare() async throws {
        let space = try await address(account())
        do {
            _ = try await session.call("com.atproto.space.getSpace", query: ["space": space])
        } catch AtprotoError.rejected(_, name: "SpaceNotFound") {
            do {
                _ = try await session.call("com.atproto.space.createSpace", body: .json(.object([
                    "spaceType": .string(Self.ringType),
                    "skey": .string(Self.ringKey),
                    "policy": .object(["$type": .string("com.atproto.memberspace.policy")]),
                ])))
            } catch AtprotoError.rejected(_, name: "SpaceAlreadyExists") {}
        }
    }

    // ── Runs ──

    /// Uploads a run and reads it back, so the recorder's original can go. Safe to repeat until it succeeds.
    /// `account` is the one the run belongs to, in case the runner has since switched.
    public func save(_ run: PreparedRun, file: URL, for owner: String) async throws {
        let account = try await account()
        guard account == owner else { throw AtprotoError.signedOut }
        let existing = try await record(ActivityRecord.collection, key: run.key, account: account)
        if let existing {
            let hash = try? existing.value.decoded(as: ActivityRecord.self).sources?.first?.originalFileSha256
            guard hash == run.recordingSHA256 else { throw RunSpaceError.conflict }
        }

        struct Uploaded: Decodable { let blob: Recording.File }
        let blob = try decode(Uploaded.self, from: await session.call(
            "com.atproto.repo.uploadBlob", body: .file(file, type: "application/gzip")
        )).blob
        guard blob.ref.link == run.fileCID else { throw RunSpaceError.damaged }

        // An earlier attempt may have written the activity, and the runner may have edited it since.
        let subject: Recording.Subject
        if let existing {
            subject = .init(uri: existing.uri, cid: existing.cid)
        } else {
            let written = try await put(ActivityRecord.collection, key: run.key, record: JSONValue(encoding: run.activity), account: account)
            subject = .init(uri: written.uri, cid: written.cid)
        }
        let recording = Recording(subject: subject, file: blob, format: run.recordingFormat, bytes: run.recordingBytes,
                                  sha256: run.recordingSHA256, createdAt: run.activity.createdAt)
        _ = try await put(Self.recordingCollection, key: run.key, record: JSONValue(encoding: recording), account: account)

        guard let activity = try await record(ActivityRecord.collection, key: run.key, account: account),
              activity.cid == subject.cid, let stored = try await self.recording(run.key),
              PreparedRun.hex(SHA256.hash(data: stored)) == run.recordingSHA256 else { throw RunSpaceError.damaged }
    }

    /// Newest first. Includes runs other apps saved, and skips records it can't read.
    public func list(after cursor: String? = nil, limit: Int = 50) async throws -> Page {
        struct Records: Decodable {
            struct Item: Decodable { let rkey: String; let value: JSONValue? }
            let cursor: String?
            let records: [Item]
        }
        var query = try await repository(account())
        query["collection"] = ActivityRecord.collection
        query["limit"] = String(limit)
        query["cursor"] = cursor
        do {
            let page = try decode(Records.self, from: await session.call("com.atproto.space.listRecords", query: query))
            return Page(runs: page.records.compactMap { item in
                (try? item.value?.decoded(as: ActivityRecord.self)).map { Run(key: item.rkey, activity: $0) }
            }, keys: page.records.map(\.rkey), cursor: page.cursor)
        } catch AtprotoError.rejected(_, name: "SpaceNotFound") {
            // Nothing has been saved to this account yet. The first upload creates the ring.
            return Page(runs: [], keys: [], cursor: nil)
        } catch let error as AtprotoError where Self.isMissing(error) { return Page(runs: [], keys: [], cursor: nil) }
    }

    /// The original recording JSON, or nil for a run another app saved.
    public func recording(_ key: String) async throws -> Data? {
        let account = try await account()
        guard let stored = try await record(Self.recordingCollection, key: key, account: account) else { return nil }
        let recording = try stored.value.decoded(as: Recording.self)
        guard recording.bytes <= Self.maximumRecordingBytes else { throw RunSpaceError.damaged }
        var query = repository(account)
        query["cid"] = recording.file.ref.link
        let file = try await session.call("com.atproto.space.getBlob", query: query, maximumBytes: Self.maximumRecordingBytes).body
        let json = try Gzip.decompress(file)
        guard json.count == recording.bytes, PreparedRun.hex(SHA256.hash(data: json)) == recording.sha256 else { throw RunSpaceError.damaged }
        return json
    }

    /// Deletes both records. The activity goes last, so an interrupted delete still shows in History and can be repeated.
    /// Succeeds if they are already gone.
    public func delete(_ key: String) async throws {
        let account = try await account()
        for collection in [Self.recordingCollection, ActivityRecord.collection] {
            let address = repository(account).merging(["collection": collection, "rkey": key]) { first, _ in first }
            do {
                _ = try await session.call("com.atproto.space.deleteRecord", body: .json(.object(address.mapValues(JSONValue.string))))
            } catch AtprotoError.rejected(_, name: "SpaceNotFound") {
            } catch let error as AtprotoError where Self.isMissing(error) {}
        }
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
            return try decode(Stored.self, from: await session.call("com.atproto.space.getRecord", query: query))
        } catch let error as AtprotoError where Self.isMissing(error) { return nil }
    }

    private func put(_ collection: String, key: String, record: JSONValue, account: String) async throws -> Written {
        var body = repository(account).merging(["collection": collection, "rkey": key]) { first, _ in first }.mapValues(JSONValue.string)
        body["record"] = record
        return try decode(Written.self, from: await session.call("com.atproto.space.putRecord", body: .json(.object(body))))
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
