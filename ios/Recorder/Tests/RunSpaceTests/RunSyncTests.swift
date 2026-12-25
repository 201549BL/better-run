import Foundation
import os
import Testing
import RecorderCore
@testable import Atproto
@testable import RunSpace

/// Records how long a sync asks to wait, and lets it go on at once.
private final class Waits: Sendable {
    private let asked = OSAllocatedUnfairLock(initialState: [Double]())
    var all: [Double] { asked.withLock { $0 } }
    func wait(_ seconds: Double) async throws {
        asked.withLock { $0.append(seconds) }
        try Task.checkCancellation()
        await Task.yield()
    }
}

private extension Phone {
    func sync(_ session: AtprotoSession? = nil, waits: Waits = Waits()) async throws -> RunSync {
        let session = if let session { session } else { try await signedIn(host) }
        return RunSync(queue: try relaunchedQueue(), recorder: recorder, session: session,
                       device: .init(manufacturer: "Apple", model: "iPhone"), wait: waits.wait)
    }

    /// The workout as History shows it.
    func shown() async throws -> RunSpace.Run {
        var history = RunHistory(copies: try await queue.savedCopies(account: FakeHost.did))
        history.append(try await space.list())
        return try #require(history.entries.first).run
    }
}

private extension RunSync {
    func state(where condition: (State) -> Bool) async throws -> State {
        for await state in states where condition(state) { return state }
        throw CancellationError()
    }
}

private func untilHolding(_ host: FakeHost) async { while await !host.isHolding { await Task.yield() } }

@Suite(.timeLimit(.minutes(1))) struct RunSyncTests {
    @Test func aFinishedRunUploadsAndFreesTheOriginal() async throws {
        let phone = try await Phone(), sync = try await phone.sync()
        await sync.refresh()
        #expect(try await sync.state { _ in true }.unsynced.map(\.account) == [FakeHost.did])
        await sync.kick()
        let state = try await sync.state { $0.recorded.isEmpty }
        #expect(state.items.map(\.phase.name) == ["uploaded"])
        #expect(state.changes == 1)
        #expect(state.unsynced.isEmpty && state.issues.isEmpty)
        #expect(await phone.host.records.count == 1)
    }

    @Test func aRunStillBeingRecordedWaits() async throws {
        let phone = try await Phone(finished: false), sync = try await phone.sync()
        await sync.kick()
        #expect(try await sync.state { !$0.items.isEmpty }.uploads(for: FakeHost.did).isEmpty)
        #expect(await phone.host.records.isEmpty)
    }

    @Test func anUnreachableHostIsTriedAgainLessAndLessOften() async throws {
        let phone = try await Phone(), waits = Waits()
        let session = try await signedIn(phone.host)
        await phone.host.configure { $0.isDown = true }
        let sync = try await phone.sync(session, waits: waits)
        await sync.kick()
        while waits.all.count < 7 { await Task.yield() }
        await phone.host.configure { $0.isDown = false }
        let state = try await sync.state { $0.recorded.isEmpty }
        #expect(waits.all.prefix(7) == [5, 10, 20, 40, 80, 120, 120])
        #expect(state.issues.isEmpty)
        #expect(await phone.host.records.count == 1)
    }

    @Test func aRefusedUploadIsNotTriedForever() async throws {
        let phone = try await Phone(), waits = Waits(), sync = try await phone.sync(waits: waits)
        await phone.host.configure { $0.refusals = ["com.atproto.repo.uploadBlob": 413] }
        await sync.kick()
        let state = try await sync.state { !$0.issues.isEmpty }
        guard case .upload(let error)? = state.issues[phone.id] else { Issue.record("no upload issue"); return }
        #expect(error as? AtprotoError == .rejected(status: 413, name: "Refused"))
        #expect(waits.all.isEmpty)
        #expect(state.unsynced.count == 1)
    }

    @Test func aDeletedRunIsNotWrittenBackByItsUpload() async throws {
        let phone = try await Phone()
        // The run reached the account once, so History shows it while it is still uploading.
        await phone.host.configure { $0.loseReply = "putRecord" }
        await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
        let run = try await phone.shown(), sync = try await phone.sync()
        // Without its record, the retry has to write it again.
        await phone.host.configure { $0.loseSpaces(); $0.held = "putRecord" }
        await sync.kick()
        await untilHolding(phone.host)

        let delete = Task { try await sync.delete(run) }
        // A delete that doesn't wait for the write reaches the host well within this time.
        for _ in 0..<50 where await !phone.host.calls.contains("com.atproto.space.deleteRecord") { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await !phone.host.calls.contains("com.atproto.space.deleteRecord"))
        await phone.host.release()
        try await delete.value
        let state = try await sync.state { $0.items.isEmpty }
        #expect(state.recorded.isEmpty)
        #expect(await phone.host.records.isEmpty)
    }

    @Test func aDeleteWhoseReplyIsLostIsFinishedWithoutAskingAgain() async throws {
        let phone = try await Phone()
        // The run reached the account, but the phone never heard that it did.
        await phone.host.configure { $0.loseReply = "getBlob" }
        await #expect(throws: AtprotoError.unavailable) { try await phone.upload() }
        let run = try await phone.shown(), sync = try await phone.sync()
        await phone.host.configure { $0.loseReply = "deleteRecord" }
        await #expect(throws: AtprotoError.unavailable) { try await sync.delete(run) }
        let state = try await sync.state { $0.items.isEmpty }
        #expect(state.recorded.isEmpty)
        #expect(state.changes == 1)
        #expect(await phone.host.records.isEmpty)
    }

    @Test func aRefusedDeleteStaysRequestedAcrossLaunches() async throws {
        let phone = try await Phone()
        #expect(try await phone.upload())
        let run = try await phone.shown(), refused = AtprotoError.rejected(status: 403, name: "Refused")
        await phone.host.configure { $0.refusals = ["com.atproto.space.deleteRecord": 403] }
        let sync = try await phone.sync()
        await #expect(throws: refused) { try await sync.delete(run) }

        let relaunched = try await phone.sync()
        await relaunched.kick()
        let waiting = try await relaunched.state { $0.deleteError(of: run, for: FakeHost.did) != nil }
        #expect(waiting.deleteError(of: run, for: FakeHost.did) as? AtprotoError == refused)
        #expect(waiting.isDeleting(run, for: FakeHost.did))
        #expect(waiting.unsynced.isEmpty)

        await phone.host.configure { $0.refusals = [:] }
        await relaunched.kick()
        _ = try await relaunched.state { $0.items.isEmpty }
        #expect(await phone.host.records.isEmpty)
    }

    @Test func deletingAWorkoutRemovesEveryPrivateRecordOfIt() async throws {
        let phone = try await Phone()
        let activity = try RunDocument(await phone.recorder.inspect(phone.id)).activity
        #expect(try await phone.upload())
        // The other apps imported this run's own file, so all three are the same workout.
        var other = activity
        other.sources = [.init(service: "watch", originalFileSha256: try await phone.shown().activity.sources?.first?.originalFileSha256)]
        let shared = try JSONValue(encoding: other)
        await phone.host.overwrite(ActivityRecord.collection, RecordKey.make(), shared)
        await phone.host.configure { $0.publicRecords["3kpublic"] = shared }
        let run = try await phone.shown(), sync = try await phone.sync()
        #expect(run.privateKeys.count == 2 && run.copies.count == 2)

        // The first record goes, and then the connection. The other one must still follow.
        await phone.host.configure { $0.loseReply = "deleteRecord" }
        await #expect(throws: AtprotoError.unavailable) { try await sync.delete(run) }
        _ = try await sync.state { $0.items.isEmpty }
        #expect(await phone.host.records.isEmpty)
        #expect(await phone.host.publicRecords.count == 1)
        #expect(try await phone.shown().isPublic)
    }

    /// History loads in pages, so a later delete can know fewer records of the workout than the first.
    @Test func aSecondDeleteDoesNotForgetWhatTheFirstAskedFor() async throws {
        let phone = try await Phone()
        #expect(try await phone.upload())
        let own = try #require(try await phone.queue.items().first).key, other = RecordKey.make()
        await phone.host.overwrite(ActivityRecord.collection, other, try #require(await phone.host.records["\(ActivityRecord.collection)/\(own)"]))
        try await phone.queue.requestDelete(of: [own, other], account: FakeHost.did)

        try await phone.queue.requestDelete(of: [own], account: FakeHost.did)
        try await phone.queue.confirmDelete(of: [own], account: FakeHost.did)
        guard case .deleting(let left)? = try await phone.queue.items().first?.phase else { Issue.record("the delete was forgotten"); return }
        #expect(left == [other])

        let sync = try await phone.sync()
        await sync.kick()
        _ = try await sync.state { $0.items.isEmpty && $0.changes == 1 }
        #expect(await phone.host.records["\(ActivityRecord.collection)/\(other)"] == nil)
    }

    @Test func aRunOnlyTheAccountHasCanBeDeleted() async throws {
        let phone = try await Phone(finished: false)
        let key = RecordKey.make()
        await phone.host.overwrite(ActivityRecord.collection, key, .object([
            "sport": .string("run"), "startedAt": .string("2026-12-01T08:00:00.000Z"), "createdAt": .string("2026-12-01T09:00:00.000Z"),
        ]))
        let run = try await phone.shown(), sync = try await phone.sync()
        try await sync.delete(run)
        #expect(await phone.host.records.isEmpty)
        #expect(try await phone.queue.items().map(\.phase.name) == ["waiting"])
    }

    @Test func signingOutDuringAnUploadKeepsTheRunForTheNextSignIn() async throws {
        let phone = try await Phone(), session = try await signedIn(phone.host), sync = try await phone.sync(session)
        await phone.host.configure { $0.held = "uploadBlob" }
        await sync.kick()
        await untilHolding(phone.host)
        // It doesn't wait for the upload, which can take minutes.
        try await sync.signOut()
        #expect(try await session.account() == nil)
        await phone.host.release()
        await sync.refresh()
        let state = try await sync.state { !$0.items.isEmpty }
        #expect(state.unsynced.map(\.account) == [FakeHost.did])
        #expect(state.issues.isEmpty)
        #expect(await phone.host.records.isEmpty)

        try await session.signIn(handle: "runner.host.test") { _, callback in await phone.host.approve(callback) }
        await sync.kick()
        _ = try await sync.state { $0.recorded.isEmpty }
        #expect(await phone.host.records.count == 1)
    }

    /// A write is never cancelled, so on a weak signal it can hold up the pass for minutes.
    @Test func signingOutDuringAWriteIsRememberedAtOnce() async throws {
        let phone = try await Phone(), store = MemoryStore()
        let session = try await signedIn(phone.host, store: store), sync = try await phone.sync(session)
        await phone.host.configure { $0.held = "putRecord" }
        await sync.kick()
        await untilHolding(phone.host)

        try await sync.signOut()
        #expect(store.read() == nil)
        #expect(await phone.host.isHolding)

        // The runner signs in again before the write has its reply. The next upload waits for that, and then
        // finds the record instead of making a second copy.
        try await session.signIn(handle: "runner.host.test") { _, callback in await phone.host.approve(callback) }
        await sync.kick()
        await phone.host.release()
        let state = try await sync.state { $0.recorded.isEmpty }
        #expect(state.issues.isEmpty)
        #expect(await phone.host.records.count == 1)
        #expect(await phone.host.calls.filter { $0 == "com.atproto.space.putRecord" }.count == 1)
    }

    @Test func anExpiredSessionLeavesTheRunsWaiting() async throws {
        let phone = try await Phone(), session = try await signedIn(phone.host), waits = Waits()
        let sync = try await phone.sync(session, waits: waits)
        await phone.host.configure { $0.expireAccessToken(); $0.tokenError = "invalid_grant" }
        await sync.kick()
        while try await session.account() != nil { await Task.yield() }
        await sync.refresh()
        let state = try await sync.state { !$0.items.isEmpty }
        #expect(state.unsynced.count == 1)
        #expect(state.issues.isEmpty)
        #expect(waits.all.isEmpty)
    }

    @Test func withoutAServerTheRunsAreStillListed() async throws {
        let phone = try await Phone()
        let sync = RunSync(queue: phone.queue, recorder: phone.recorder, session: nil, device: .init(manufacturer: nil, model: nil))
        await sync.kick()
        #expect(try await sync.state { !$0.recorded.isEmpty }.unsynced.count == 1)
        await #expect(throws: AtprotoError.signedOut) { try await sync.uploadAgain("key") }
    }

    @Test func aRunWithoutAnAccountUploadsOnceItIsAdded() async throws {
        let phone = try await Phone(), sync = try await phone.sync()
        try await phone.queue.remove(phone.id)
        await sync.refresh()
        let unassigned = try await sync.state { _ in true }.unsynced
        #expect(unassigned.map(\.account) == [nil])
        await sync.add(unassigned.map(\.run), to: FakeHost.did)
        await sync.kick()
        _ = try await sync.state { $0.recorded.isEmpty }
        #expect(await phone.host.records.count == 1)
    }
}
