import Foundation
import Testing
import RecorderCore
import SQLiteRecordingStore

@Test func historyContainsOnlySavedRunsInDeterministicStartOrder() async throws {
    let f = try Fixture()
    try await f.recorder.start(heartRate: .gpsOnly)
    try await f.recorder.finish()
    let first = try #require(await f.recorder.snapshot().run)
    try await f.recorder.start(heartRate: .gpsOnly)
    try await f.recorder.finish()
    let tied = try #require(await f.recorder.snapshot().run)
    f.clock.advance(10)
    try await f.recorder.start(heartRate: .gpsOnly)
    try await f.recorder.finish()
    let newest = try #require(await f.recorder.snapshot().run)
    f.clock.advance(1)
    try await f.recorder.start(heartRate: .gpsOnly)
    let unfinished = try #require(await f.recorder.snapshot().run)

    let records = try await f.recorder.savedRuns()
    #expect(records.map(\.id) == [newest.id] + [first.id, tied.id].sorted { $0.description > $1.description })
    #expect(records.allSatisfy { $0.state == .saved })
    #expect(try SQLiteStore(url: f.url).latest()?.id == unfinished.id)

    let recovered = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await recovered.open()
    #expect(try await recovered.savedRuns().count == 3)
    try await recovered.discard()
    #expect(try await recovered.savedRuns().count == 3)
}

@Test func historicalInspectionDoesNotSelectOrFlushTheActiveRecording() async throws {
    let f = try Fixture()
    try await f.recorder.start(heartRate: .gpsOnly)
    let oldGPS = f.gps(id: "saved-gps")
    try await f.recorder.ingest(locations: [oldGPS], generation: f.generation())
    f.clock.advance(2)
    try await f.recorder.finish()
    let saved = try #require(await f.recorder.snapshot().run)
    f.clock.advance(1)
    try await f.recorder.start(heartRate: .gpsOnly)
    try await f.recorder.ingest(locations: [f.gps(id: "pending-gps")], generation: f.generation())
    f.clock.advance(3)
    let before = await f.recorder.snapshot()

    let historical = try await f.recorder.inspect(saved.id)
    _ = try await f.recorder.savedRuns()
    let after = await f.recorder.snapshot()
    #expect(historical.run.id == saved.id && historical.run.state == .saved)
    #expect(historical.locations.map(\.id) == [oldGPS.id])
    #expect(after.run?.id == before.run?.id && after.run?.generation == before.run?.generation)
    #expect(after.run?.revision == before.run?.revision && after.run?.state == .recording)
    #expect(after.pendingCount == 1 && after.gpsCount == 0 && after.liveActiveSeconds == 3)
    #expect(try await f.recorder.inspect()?.locations.isEmpty == true)
    await #expect(throws: (any Error).self) { try await f.recorder.inspect(RunID()) }
    #expect(await f.recorder.snapshot().run?.id == before.run?.id)
}

@Test func currentReadPairsCommittedEvidenceWithLiveStatusWithoutFlushing() async throws {
    let f = try Fixture()
    #expect(try await f.recorder.readCurrent() == nil)
    try await f.recorder.start(heartRate: .gpsOnly)
    let gps = f.gps(id: "committed-later")
    try await f.recorder.ingest(locations: [gps], generation: f.generation())
    f.clock.advance(4)
    let pending = try #require(await f.recorder.readCurrent())
    #expect(pending.inspection.run.id == pending.status.run?.id)
    #expect(pending.inspection.run.generation == pending.status.run?.generation)
    #expect(pending.inspection.run.revision == pending.status.run?.revision)
    #expect(pending.inspection.locations.isEmpty && pending.status.pendingCount == 1)
    #expect(pending.inspection.run.activeSeconds == 0 && pending.status.liveActiveSeconds == 4)
    try await f.recorder.checkpoint()
    let committed = try #require(await f.recorder.readCurrent())
    #expect(committed.inspection.run.revision > pending.inspection.run.revision)
    #expect(committed.inspection.run.revision == committed.status.run?.revision)
    #expect(committed.inspection.locations.map(\.id) == [gps.id])
    #expect(committed.status.pendingCount == 0 && committed.status.gpsCount == 1)
}

@Test func savedReadsRefreshLateRevisionsWithoutExtendingTheBoundary() async throws {
    let f = try Fixture()
    try await f.recorder.start(heartRate: .gpsOnly)
    let start = f.clock.now().utc
    f.clock.advance(5)
    try await f.recorder.finish()
    let before = try #require(await f.recorder.readCurrent())
    f.clock.advance(20)
    try await f.recorder.ingest(locations: [f.gps(start + 2, id: "late")], generation: f.generation())
    let records = try await f.recorder.savedRuns()
    let after = try await f.recorder.inspect(before.inspection.run.id)
    let current = try #require(await f.recorder.readCurrent())
    #expect(records.count == 1 && records[0].revision == after.run.revision)
    #expect(after.run.revision > before.inspection.run.revision)
    #expect(after.run.endedAt == before.inspection.run.endedAt && after.run.activeSeconds == 5)
    #expect(after.locations.map(\.id) == ["late"])
    #expect(current.inspection.run.revision == after.run.revision)
    #expect(current.inspection.run.revision == current.status.run?.revision)
}

@Test func savingFailureIsExcludedFromHistoryUntilDurableRetry() async throws {
    let f = try Fixture()
    try await f.recorder.start(heartRate: .gpsOnly)
    try f.sql("CREATE TRIGGER reject_saved BEFORE UPDATE ON runs WHEN NEW.state='saved' BEGIN SELECT RAISE(ABORT,'injected saved failure'); END;")
    await #expect(throws: (any Error).self) { try await f.recorder.finish() }
    #expect(await f.recorder.snapshot().run?.state == .saving)
    #expect(try await f.recorder.savedRuns().isEmpty)
    try f.sql("DROP TRIGGER reject_saved;")
    try await f.recorder.retry()
    #expect(try await f.recorder.savedRuns().count == 1)
    #expect(try await f.recorder.savedRuns().first?.state == .saved)
}
