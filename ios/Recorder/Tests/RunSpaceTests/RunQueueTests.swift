import Foundation
import os
import Testing
import RecorderCore
import SQLiteRecordingStore
@testable import Atproto
@testable import RunSpace

private final class Clock: RecordingClock, Sendable {
    private let value = OSAllocatedUnfairLock(initialState: TimeMark(utc: Date(timeIntervalSince1970: 1_700_000_000.25), uptime: 10, epoch: UUID()))
    func now() -> TimeMark { value.withLock { $0 } }
    func advance(_ seconds: Double) { value.withLock { $0.utc += seconds; $0.uptime += seconds } }
}

/// A signed-in phone with one run, recorded for the signed-in account.
private struct Phone {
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

    func savedRuns() async throws -> Int { try await recorder.savedRuns().count }
}

@Test func theOriginalIsFreedOnlyAfterItIsConfirmedAndACopyStays() async throws {
    let phone = try await Phone()
    let original = try await phone.recorder.inspect(phone.id).json()
    // The records are written, but the check that reads the recording back fails.
    await phone.host.configure { $0.loseReply = "getBlob" }
    await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
    #expect(try await phone.queue.reclaim(phone.id) == false)
    #expect(try await phone.savedRuns() == 1)

    #expect(try await phone.upload())
    #expect(try await phone.queue.reclaim(phone.id))
    #expect(try await phone.savedRuns() == 0)
    let run = try #require(try await phone.space.list().runs.first)
    #expect(try await phone.space.recording(run.key) == original)

    let relaunched = try RunQueue(directory: phone.directory.appendingPathComponent("queue"), recorder: phone.recorder)
    #expect(try await relaunched.savedCopies(account: FakeHost.did) == [run])
    #expect(try await relaunched.recording(run.key, account: FakeHost.did) == original)
    #expect(try await relaunched.savedCopies(account: "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz").isEmpty)
    #expect(try await relaunched.recording(run.key, account: "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz") == nil)
}

@Test func deletingAnUploadedRunRemovesThePhonesCopy() async throws {
    let phone = try await Phone()
    #expect(try await phone.upload())
    #expect(try await phone.queue.reclaim(phone.id))
    let key = try #require(try await phone.queue.savedCopies(account: FakeHost.did).first).key
    try await phone.space.delete(key)
    try await phone.queue.markDeleted(key: key, account: FakeHost.did)
    #expect(try await phone.queue.savedCopies(account: FakeHost.did).isEmpty)
    #expect(try await phone.queue.recording(key, account: FakeHost.did) == nil)
    #expect(try await phone.queue.reclaim(phone.id))
    #expect(try await phone.queue.items().isEmpty)
}

@Test func aDamagedCopyIsNotShown() async throws {
    let phone = try await Phone()
    #expect(try await phone.upload())
    let key = try #require(try await phone.queue.savedCopies(account: FakeHost.did).first).key
    try Data([1, 2, 3]).write(to: phone.directory.appendingPathComponent("queue/\(phone.id.value.uuidString.lowercased())/recording.json.gz"))
    #expect(try await phone.queue.recording(key, account: FakeHost.did) == nil)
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
    let file = phone.directory.appendingPathComponent("queue/\(phone.id.value.uuidString.lowercased())/recording.json.gz")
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
    try await phone.space.delete(key)
    try await phone.queue.markDeleted(key: key, account: FakeHost.did)
    _ = try await phone.upload()
    #expect(await phone.host.records.isEmpty)
    #expect(try await phone.queue.reclaim(phone.id))
    #expect(try await phone.savedRuns() == 0)
}

@Test func aHostWithoutPrivateSpacesIsNotRetriedForever() async throws {
    let phone = try await Phone()
    await phone.host.configure { $0.hasSpaces = false }
    await #expect(throws: AtprotoError.unsupported) { try await phone.space.prepare() }
    #expect(try await phone.savedRuns() == 1)
}
