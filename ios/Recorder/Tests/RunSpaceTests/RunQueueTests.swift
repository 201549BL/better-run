import CryptoKit
import Foundation
import os
import Testing
@testable import RecorderCore
import SQLiteRecordingStore
@testable import Atproto
@testable import RunSpace

final class Clock: RecordingClock, Sendable {
    private let value = OSAllocatedUnfairLock(initialState: TimeMark(utc: Date(timeIntervalSince1970: 1_700_000_000.25), uptime: 10, epoch: UUID()))
    func now() -> TimeMark { value.withLock { $0 } }
    func advance(_ seconds: Double) { value.withLock { $0.utc += seconds; $0.uptime += seconds } }
}

/// A signed-in phone with one run, recorded for the signed-in account.
struct Phone {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("run-queue-test-" + UUID().uuidString)
    let host = FakeHost()
    let recorder: Recorder
    let queue: RunQueue
    let space: RunSpace
    let id: RunID
    private let clock = Clock()

    init(finished: Bool = true) async throws {
        recorder = Recorder(store: try SQLiteStore(url: directory.appendingPathComponent("recordings.sqlite")), clock: clock)
        queue = try RunQueue(directory: directory.appendingPathComponent("queue"), recorder: recorder)
        space = RunSpace(session: try await signedIn(host))
        try await space.prepare()
        try await recorder.open()
        try await recorder.start(heartRate: .gpsOnly)
        let run = try #require(await recorder.snapshot().run)
        id = run.id
        try await queue.add(run, account: FakeHost.did)
        clock.advance(20)
        if finished { try await recorder.finish() }
    }

    func upload(_ queue: RunQueue? = nil) async throws -> Bool {
        try await (queue ?? self.queue).upload(id, to: space, clientID: "client", device: .init(manufacturer: "Apple", model: "iPhone"))
    }

    func delete(_ key: String) async throws {
        try await queue.requestDelete(of: [key], account: FakeHost.did)
        try await space.delete(key, for: FakeHost.did)
        try await queue.confirmDelete(of: [key], account: FakeHost.did)
    }

    func savedRuns() async throws -> Int { try await recorder.savedRuns().count }

    /// The queue as the next launch opens it.
    func relaunchedQueue() throws -> RunQueue { try RunQueue(directory: directory.appendingPathComponent("queue"), recorder: recorder) }
    var itemFile: URL { directory.appendingPathComponent("queue/\(id.value.uuidString.lowercased())/item.json") }
}

@Test func theOriginalIsFreedOnlyAfterItIsConfirmedAndACopyStays() async throws {
    let phone = try await Phone()
    let recording = try await phone.recorder.inspect(phone.id)
    // The record is written, but the check that reads the file back fails.
    await phone.host.configure { $0.loseReply = "getBlob" }
    await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
    #expect(try await phone.queue.reclaim(phone.id) == .notDue)
    #expect(try await phone.savedRuns() == 1)

    #expect(try await phone.upload())
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
    #expect(try await phone.savedRuns() == 0)
    let run = try #require(try await phone.space.list().runs.first)
    let file = try #require(try await phone.space.file(for: run))
    #expect(file.track.startedAt.timeIntervalSince(recording.run.startedAt).magnitude <= 0.5)
    #expect(file.track.activeSeconds == 20)

    let relaunched = try phone.relaunchedQueue()
    #expect(try await relaunched.savedCopies(account: FakeHost.did) == [run])
    #expect(try await relaunched.file(for: run.key, account: FakeHost.did)?.data == file.data)
    #expect(try await relaunched.savedCopies(account: "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz").isEmpty)
    #expect(try await relaunched.file(for: run.key, account: "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz") == nil)
}

@Test func deletingAnUploadedRunRemovesThePhonesCopy() async throws {
    let phone = try await Phone()
    #expect(try await phone.upload())
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
    let key = try #require(try await phone.queue.savedCopies(account: FakeHost.did).first).key
    try await phone.delete(key)
    #expect(try await phone.queue.savedCopies(account: FakeHost.did).isEmpty)
    #expect(try await phone.queue.file(for: key, account: FakeHost.did) == nil)
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
    #expect(try await phone.queue.items().isEmpty)
}

@Test func aDamagedCopyIsNotShown() async throws {
    let phone = try await Phone()
    #expect(try await phone.upload())
    let key = try #require(try await phone.queue.savedCopies(account: FakeHost.did).first).key
    try Data([1, 2, 3]).write(to: phone.directory.appendingPathComponent("queue/\(phone.id.value.uuidString.lowercased())/run.fit"))
    #expect(try await phone.queue.file(for: key, account: FakeHost.did) == nil)
}

@Test func aRelaunchRetriesTheSameUploadFromAMovedFolder() async throws {
    let phone = try await Phone()
    await phone.host.configure { $0.loseReply = "putRecord" }
    await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
    let moved = phone.directory.appendingPathComponent("moved")
    try FileManager.default.moveItem(at: phone.directory.appendingPathComponent("queue"), to: moved)
    let relaunched = try RunQueue(directory: moved, recorder: phone.recorder)
    #expect(try await phone.upload(relaunched))
    #expect(try await phone.space.list().runs.count == 1)
}

@Test func aDamagedUploadFileIsMadeAgain() async throws {
    let phone = try await Phone()
    await phone.host.configure { $0.loseReply = "uploadBlob" }
    await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
    let file = phone.directory.appendingPathComponent("queue/\(phone.id.value.uuidString.lowercased())/run.fit")
    try Data([1, 2, 3]).write(to: file)
    #expect(try await phone.upload())
}

@Test func anUnfinishedRunWaits() async throws {
    let phone = try await Phone(finished: false)
    #expect(try await phone.upload() == false)
    #expect(await phone.host.records.isEmpty)
}

@Test func aRunStaysWithTheAccountItWasRecordedFor() async throws {
    let phone = try await Phone()
    let run = try #require(try await phone.recorder.savedRuns().first)
    await #expect(throws: RunSpaceError.conflict) { try await phone.queue.add(run, account: "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz") }
    let file = phone.directory.appendingPathComponent("other")
    let prepared = try PreparedRun(inspection: await phone.recorder.inspect(phone.id), key: RecordKey.make(), clientID: "client",
                                   device: .init(manufacturer: nil, model: nil), file: file)
    await #expect(throws: AtprotoError.signedOut) { try await phone.space.save(prepared, file: file, for: "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz") }
    #expect(await phone.host.records.isEmpty)
}

@Test func aDeletedRunIsNotUploadedAgain() async throws {
    let phone = try await Phone()
    await phone.host.configure { $0.loseReply = "getBlob" }
    await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
    let key = try #require(try await phone.space.list().runs.first).key
    try await phone.delete(key)
    _ = try await phone.upload()
    #expect(await phone.host.records.isEmpty)
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
    #expect(try await phone.savedRuns() == 0)
}

@Test func aHostWithoutPrivateSpacesIsNotRetriedForever() async throws {
    let phone = try await Phone()
    await phone.host.configure { $0.hasSpaces = false }
    await #expect(throws: AtprotoError.unsupported) { try await phone.space.prepare() }
    #expect(try await phone.savedRuns() == 1)
}

/// Puts the phone's item back to how an early build left it after preparing an upload.
private func makeEarly(_ phone: Phone, done: Bool) async throws -> (key: String, recording: RecordingInspection, compressed: Data, activity: ActivityRecord) {
    let recording = try await phone.recorder.inspect(phone.id), json = try recording.json(), compressed = try Gzip.compress(json)
    let folder = phone.directory.appendingPathComponent("queue/\(phone.id.value.uuidString.lowercased())")
    try compressed.write(to: folder.appendingPathComponent("recording.json.gz"))
    var activity = try RunDocument(recording).activity
    activity.sources = [.init(service: "better_run", originalFileSha256: PreparedRun.hex(SHA256.hash(data: json)))]
    let file = folder.appendingPathComponent("item.json")
    var item = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let key = try #require(item["key"] as? String)
    item["phase"] = nil
    item["isDone"] = done
    item["upload"] = ["key": key, "activity": try JSONSerialization.jsonObject(with: JSONEncoder().encode(activity)),
                      "recordingFormat": recording.run.formatVersion, "recordingBytes": json.count,
                      "recordingSHA256": PreparedRun.hex(SHA256.hash(data: json)), "fileCID": PreparedRun.cid(compressed)]
    try JSONSerialization.data(withJSONObject: item).write(to: file)
    return (key, recording, compressed, activity)
}

@Test func anUploadAnEarlyBuildLeftHalfwayIsFinishedInTheNewFormat() async throws {
    let phone = try await Phone(), early = try await makeEarly(phone, done: false)
    var edited = early.activity
    edited.title = "Lunch run"
    await phone.host.overwrite(ActivityRecord.collection, early.key, try JSONValue(encoding: edited))
    #expect(try await phone.upload())
    let runs = try await phone.space.list().runs
    #expect(runs.map(\.key) == [early.key])
    #expect(runs.first?.activity.title == "Lunch run")
    #expect(runs.first?.activity.file != nil)
    #expect(try await phone.queue.file(for: early.key, account: FakeHost.did)?.format == .fit)
}

@Test func aCopyFromAnEarlyBuildStillOpens() async throws {
    let phone = try await Phone(), early = try await makeEarly(phone, done: true)
    #expect(try await phone.queue.savedCopies(account: FakeHost.did).map(\.key) == [early.key])
    #expect(try await phone.queue.file(for: early.key, account: FakeHost.did)?.data == RunDocument(early.recording).file)
}

@Test func aRunAnotherAppAlreadySavedIsNotSavedTwice() async throws {
    let phone = try await Phone()
    var other = try RunDocument(await phone.recorder.inspect(phone.id)).activity
    other.sources = [.init(service: "watch")]
    let key = RecordKey.make()
    await phone.host.overwrite(ActivityRecord.collection, key, try JSONValue(encoding: other))
    #expect(try await phone.upload())
    #expect(try await phone.space.list().runs.map(\.key) == [key])
    // Their record has no track, so this phone's own copy fills it in.
    #expect(try await phone.queue.file(for: key, account: FakeHost.did) != nil)
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
}

/// Uploads the phone's run, then loses the account's whole ring.
private func phoneWithALostRun() async throws -> (Phone, key: String, original: Data) {
    let phone = try await Phone()
    let original = try RunDocument(await phone.recorder.inspect(phone.id)).file
    #expect(try await phone.upload())
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
    await phone.host.loseSpaces()
    return (phone, try #require(try await phone.queue.savedCopies(account: FakeHost.did).first).key, original)
}

@Test func aRunTheAccountLostUploadsAgainOnlyWhenAsked() async throws {
    let (phone, key, original) = try await phoneWithALostRun()
    var history = RunHistory(copies: try await phone.queue.savedCopies(account: FakeHost.did))
    history.append(try await phone.space.list())
    #expect(history.entries.map(\.isOnlyOnPhone) == [true])
    #expect(try await phone.upload())
    #expect(await phone.host.records.isEmpty)

    #expect(try await phone.queue.uploadAgain(key: key, account: FakeHost.did) == phone.id)
    // The request survives a relaunch, and the run stays in History meanwhile.
    let relaunched = try phone.relaunchedQueue()
    #expect(try await relaunched.items().map(\.phase.name) == ["uploadingAgain"])
    #expect(try await relaunched.savedCopies(account: FakeHost.did).map(\.key) == [key])

    try await phone.space.prepare()
    #expect(try await phone.upload(relaunched))
    #expect(try await relaunched.items().map(\.phase.name) == ["uploaded"])
    let runs = try await phone.space.list().runs
    #expect(runs.map(\.key) == [key])
    #expect(try await phone.space.file(for: try #require(runs.first))?.data == original)
    #expect(try await relaunched.reclaim(phone.id) == .freed)
    #expect(try await relaunched.file(for: key, account: FakeHost.did)?.data == original)
}

@Test func aRunTheAccountLostCanBeDeletedFromThePhone() async throws {
    let (phone, key, _) = try await phoneWithALostRun()
    _ = try await phone.queue.uploadAgain(key: key, account: FakeHost.did)
    try await phone.delete(key)
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
    #expect(try await phone.queue.items().isEmpty)
}

@Test func aDamagedCopyIsNotUploadedAgain() async throws {
    let (phone, key, _) = try await phoneWithALostRun()
    try Data([1, 2, 3]).write(to: phone.directory.appendingPathComponent("queue/\(phone.id.value.uuidString.lowercased())/run.fit"))
    await #expect(throws: RunSpaceError.damaged) { try await phone.queue.uploadAgain(key: key, account: FakeHost.did) }
}

@Test func copiesCanBeReadSignedOut() async throws {
    let (phone, key, original) = try await phoneWithALostRun()
    #expect(try await phone.queue.savedCopies(account: nil).map(\.key) == [key])
    #expect(try await phone.queue.file(for: key, account: nil)?.data == original)
}

@Test func aLostRunFromAnEarlyBuildUploadsAgainInTheNewFormat() async throws {
    let phone = try await Phone(), early = try await makeEarly(phone, done: true)
    #expect(try await phone.queue.reclaim(phone.id) == .freed)
    #expect(try await phone.savedRuns() == 0)
    _ = try await phone.queue.uploadAgain(key: early.key, account: FakeHost.did)
    #expect(try await phone.upload())
    let run = try #require(try await phone.space.list().runs.first)
    #expect(run.key == early.key)
    #expect(try await phone.space.file(for: run)?.data == RunDocument(early.recording).file)
    #expect(await phone.host.records.keys.allSatisfy { !$0.hasPrefix(RunSpace.recordingCollection) })
    #expect(try await phone.queue.file(for: early.key, account: FakeHost.did)?.format == .fit)
}

@Test func aDamagedItemDoesNotHideOrStopTheOtherRuns() async throws {
    let phone = try await Phone(), damaged = RunID()
    let folder = phone.directory.appendingPathComponent("queue/\(damaged.value.uuidString.lowercased())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{\"id\":".utf8).write(to: folder.appendingPathComponent("item.json"))
    #expect(try await phone.queue.items().map(\.id) == [phone.id])
    #expect(try await phone.queue.unreadableItems() == [damaged])
    #expect(try await phone.upload())
    #expect(try await phone.queue.savedCopies(account: FakeHost.did).count == 1)
}

@Test func aRunWithADamagedItemCanBeAddedAgainWithoutASecondCopy() async throws {
    let phone = try await Phone()
    await phone.host.configure { $0.loseReply = "getBlob" }
    await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
    let item = phone.directory.appendingPathComponent("queue/\(phone.id.value.uuidString.lowercased())/item.json")
    try Data("{".utf8).write(to: item)
    #expect(try await phone.queue.items().isEmpty)

    try await phone.queue.add(try #require(try await phone.recorder.savedRuns().first), account: FakeHost.did)
    #expect(try await phone.queue.unreadableItems().isEmpty)
    #expect(try await phone.upload())
    #expect(try await phone.space.list().runs.count == 1)
}

/// Files written by the builds of 24 December, before each run had one phase.
@Test(arguments: [
    ("compressed-recording", "waiting", "waiting"), ("compressed-recording", "halfway", "waiting"),
    ("compressed-recording", "uploaded", "uploaded"), ("compressed-recording", "uploading-again", "uploadingAgain"),
    ("compressed-recording", "deleted", "deleted"),
    ("track-file", "waiting", "waiting"), ("track-file", "halfway", "waiting"),
    ("track-file", "uploaded", "uploaded"), ("track-file", "uploading-again", "uploadingAgain"),
    ("track-file", "delete-requested", "deleting"), ("track-file", "deleted", "deleted"),
])
func itemsFromEarlierBuildsKeepTheirMeaning(build: String, name: String, phase: String) async throws {
    let phone = try await Phone()
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QueueItems/\(build)-\(name).json")
    try Data(contentsOf: fixture).write(to: phone.itemFile)
    let item = try #require(try await phone.queue.items().first)
    #expect(item.phase.name == phase)
    #expect(item.account == FakeHost.did)
    let isCopy = ["uploaded", "uploadingAgain"].contains(phase)
    #expect(try await phone.queue.savedCopies(account: FakeHost.did).map(\.key) == (isCopy ? [item.key] : []))
    if case .deleting(let keys) = item.phase { #expect(keys == [item.key]) }
}

@Test func everyPhaseIsReadBackAsItWasWritten() async throws {
    let phone = try await Phone()
    #expect(try await phone.relaunchedQueue().items().map(\.phase.name) == ["waiting"])
    #expect(try await phone.upload())
    #expect(try await phone.relaunchedQueue().items().map(\.phase.name) == ["uploaded"])
    let key = try #require(try await phone.queue.items().first).key
    _ = try await phone.queue.uploadAgain(key: key, account: FakeHost.did)
    #expect(try await phone.relaunchedQueue().items().map(\.phase.name) == ["uploadingAgain"])
    try await phone.queue.requestDelete(of: [key, "3kzzzzzzzzzzz"], account: FakeHost.did)
    guard case .deleting(let keys)? = try await phone.relaunchedQueue().items().first?.phase else { Issue.record("not deleting"); return }
    #expect(keys == [key, "3kzzzzzzzzzzz"])
    try await phone.queue.confirmDelete(of: keys, account: FakeHost.did)
    #expect(try await phone.relaunchedQueue().items().map(\.phase.name) == ["deleted"])
}

extension RunQueue.Phase {
    var name: String {
        switch self {
        case .waiting: "waiting"
        case .uploaded: "uploaded"
        case .uploadingAgain: "uploadingAgain"
        case .deleting: "deleting"
        case .deleted: "deleted"
        }
    }
}

@Test func aFileProblemOnThisPhoneIsNotMistakenForTheKeychain() async throws {
    let phone = try await Phone(finished: false), queue = phone.directory.appendingPathComponent("queue")
    try FileManager.default.removeItem(at: queue)
    try Data().write(to: queue)
    let run = try #require(await phone.recorder.snapshot().run)
    for attempt in [{ _ = try await phone.queue.items() }, { try await phone.queue.add(run, account: FakeHost.did) }] as [() async throws -> Void] {
        do {
            try await attempt()
            Issue.record("It should fail")
        } catch {
            guard case RunSpaceError.phoneStorage = error else { Issue.record("\(error)"); continue }
        }
    }
    #expect(throws: RunSpaceError.phoneFull) { try RunQueue.onDisk { throw CocoaError(.fileWriteOutOfSpace) } }
    #expect(throws: RunSpaceError.phoneFull) { try RunQueue.onDisk { throw POSIXError(.ENOSPC) } }
}
