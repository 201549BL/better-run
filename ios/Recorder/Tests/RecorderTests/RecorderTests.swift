import Foundation
import Testing
import RecorderCore
import SQLiteRecordingStore
import CSQLite

final class TestClock: RecordingClock, @unchecked Sendable {
    private let lock = NSLock()
    private var mark = TimeMark(utc: Date(timeIntervalSince1970: 1_800_000_000), uptime: 100, epoch: UUID())
    func now() -> TimeMark { lock.withLock { mark } }
    func advance(_ seconds: Double, wall: Double? = nil) {
        lock.withLock { mark.uptime += seconds; mark.utc += wall ?? seconds }
    }
}
struct Fixture {
    let url: URL
    let clock = TestClock()
    let recorder: Recorder
    init(driver: any CaptureDriver = NoCaptureDriver()) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("trial.sqlite")
        recorder = Recorder(store: try SQLiteStore(url: url), driver: driver, clock: clock)
    }
    func sql(_ value: String) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(db, value, nil, nil, nil) == SQLITE_OK)
    }
    func gps(_ date: Date? = nil, id: String = UUID().uuidString) -> GPSObservation {
        GPSObservation(id: id, observedAt: date ?? clock.now().utc, delivered: clock.now(), latitude: 59, longitude: 10, horizontalAccuracy: 8)
    }
    var source: CaptureSource { CaptureSource(id: "belt", name: "HRM 200", bundleIdentifier: "source", device: "physical-id") }
    func hr(_ date: Date? = nil, id: UUID = UUID()) -> HRObservation {
        HRObservation(id: id.uuidString, sampleID: id, start: date ?? clock.now().utc, end: date ?? clock.now().utc, bpm: 143, delivered: clock.now(), source: source)
    }
    func generation() async -> UUID { await recorder.snapshot().run!.generation }
}

@Test func originalTimestampsIndependentStreamsAndDuplicates() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .source(f.source))
    let start = f.clock.now().utc
    f.clock.advance(10)
    let a = f.hr(start + 1); let b = f.hr(start + 1)
    try await f.recorder.ingest(locations: [f.gps(start + 5), f.gps(start + 2)], heartRates: [a, b, a], cursor: Data([1]), generation: f.generation())
    try await f.recorder.checkpoint()
    let result = try #require(await f.recorder.inspect())
    #expect(result.locations.map(\.observedAt) == [start + 2, start + 5])
    #expect(result.heartRates.count == 2)
    #expect(result.heartRates.allSatisfy { $0.start == start + 1 && $0.delivered.utc == start + 10 })
    #expect(result.cursor == Data([1]))
}
@Test func checkpointsWithoutSamplesRecoverConservatively() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    for _ in 0..<4 { f.clock.advance(2); try await f.recorder.checkpoint() }
    f.clock.advance(3600)
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    let state = await reopened.snapshot()
    #expect(state.run?.state == .interrupted)
    #expect(state.liveActiveSeconds == 8)
    try await reopened.finish()
    let result = try #require(await reopened.inspect())
    #expect(result.run.endedAt == result.run.startedAt + 8)
    #expect(result.checkpoints.count >= 6)
}
@Test func pauseResumeKeepsRawPausedObservations() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .source(f.source))
    let start = f.clock.now().utc
    f.clock.advance(3); try await f.recorder.pause()
    f.clock.advance(4)
    try await f.recorder.ingest(locations: [f.gps()], heartRates: [f.hr()], generation: f.generation())
    try await f.recorder.resume(); f.clock.advance(2); try await f.recorder.finish()
    let result = try #require(await f.recorder.inspect())
    #expect(result.run.activeSeconds == 5)
    #expect(result.locations.count == 1 && result.heartRates.count == 1)
    #expect(result.activity(at: start + 5) == "outside active interval")
    #expect(result.run.intervals.count == 2)
}
@Test func wallClockJumpDoesNotChangeActiveDuration() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(2, wall: 7202); try await f.recorder.checkpoint()
    f.clock.advance(2); try await f.recorder.finish()
    let result = try #require(await f.recorder.inspect())
    #expect(result.run.activeSeconds == 4)
    #expect(result.run.intervals[0].clockAmbiguous)
    #expect(result.events.contains { $0.kind == .wallClockChanged })
}
@Test func newRunStartsWithItsOwnPersistenceDiagnostics() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .source(f.source))
    let oldGPS = f.gps(); let oldHR = f.hr()
    try await f.recorder.ingest(locations: [oldGPS], heartRates: [oldHR], cursor: Data([1]), generation: f.generation())
    f.clock.advance(4); try await f.recorder.finish()
    let saved = await f.recorder.snapshot()
    let previousID = try #require(saved.run?.id)
    #expect(saved.worstPersistenceDelay == 4 && saved.largestCheckpointSpacing == 4)

    f.clock.advance(4000, wall: 10000)
    try await f.recorder.start(heartRate: .source(f.source))
    let started = await f.recorder.snapshot()
    #expect(started.run?.id != previousID && started.run?.state == .recording)
    #expect(started.lastPersistenceDelay == 0)
    #expect(started.worstPersistenceDelay == 0)
    #expect(started.largestCheckpointSpacing == 0)
    f.clock.advance(1)
    try await f.recorder.ingest(locations: [f.gps()], heartRates: [f.hr()], generation: f.generation())
    f.clock.advance(1); try await f.recorder.finish()

    let result = try #require(await f.recorder.inspect())
    let finished = await f.recorder.snapshot()
    #expect(result.run.activeSeconds == 2)
    #expect(result.run.intervals.allSatisfy { !$0.clockAmbiguous })
    #expect(!result.events.contains { $0.kind == .wallClockChanged })
    let firstReceipt = try #require(result.events.first { $0.kind == .durableReceipt })
    #expect(firstReceipt.detail.contains("worstSeconds=0.0,"))
    #expect(firstReceipt.detail.contains("largestCheckpointSpacingSeconds=0.0."))
    #expect(finished.worstPersistenceDelay == 1)
    #expect(finished.largestCheckpointSpacing == 2)
    #expect(result.locations.count == 1 && result.heartRates.count == 1 && result.cursor == nil)
    let previous = try SQLiteStore(url: f.url).inspect(previousID)
    #expect(previous.run.state == .saved && previous.run.activeSeconds == 4)
    #expect(previous.locations.map(\.id) == [oldGPS.id])
    #expect(previous.heartRates.map(\.id) == [oldHR.id])
    #expect(previous.cursor == Data([1]))
}
@Test func failedNewRunPreservesSavedRunDiagnostics() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    let oldGPS = f.gps()
    try await f.recorder.ingest(locations: [oldGPS], generation: f.generation())
    f.clock.advance(4); try await f.recorder.finish()
    let saved = await f.recorder.snapshot()
    #expect(saved.worstPersistenceDelay == 4 && saved.largestCheckpointSpacing == 4)

    f.clock.advance(4000, wall: 10000)
    try f.sql("CREATE TRIGGER fail_new_run BEFORE INSERT ON runs WHEN NEW.state='starting' BEGIN SELECT RAISE(ABORT,'injected new run failure'); END;")
    await #expect(throws: (any Error).self) { try await f.recorder.start(heartRate: .gpsOnly) }
    let failed = await f.recorder.snapshot()
    #expect(failed.run?.id == saved.run?.id && failed.run?.state == .saved)
    #expect(failed.liveActiveSeconds == 4)
    #expect(failed.lastPersistenceDelay == saved.lastPersistenceDelay)
    #expect(failed.worstPersistenceDelay == saved.worstPersistenceDelay)
    #expect(failed.largestCheckpointSpacing == saved.largestCheckpointSpacing)
    #expect(failed.lastCommit == saved.lastCommit)
    #expect(failed.gpsCount == 1 && failed.lastGPS?.id == oldGPS.id)
    // The new run never began, and the saved one is whole.
    #expect(failed.issue == nil)

    try f.sql("DROP TRIGGER fail_new_run;")
    try await f.recorder.retry()
    let previous = try #require(await f.recorder.inspect())
    #expect(previous.run.id == saved.run?.id && previous.run.state == .saved)
    #expect(previous.locations.map(\.id) == [oldGPS.id])
    #expect(!previous.events.contains { $0.kind == .wallClockChanged })
    try await f.recorder.start(heartRate: .gpsOnly)
    let started = await f.recorder.snapshot()
    #expect(started.run?.id != saved.run?.id && started.run?.state == .recording)
    #expect(started.worstPersistenceDelay == 0 && started.largestCheckpointSpacing == 0)
    #expect(try await f.recorder.inspect()?.events.contains { $0.kind == .wallClockChanged } == false)
}
@Test func duplicateFinishAndLateHeartRateKeepBoundary() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .source(f.source))
    let start = f.clock.now().utc
    f.clock.advance(4); try await f.recorder.finish()
    let boundary = await f.recorder.snapshot().run!.endedAt
    f.clock.advance(40); try await f.recorder.finish()
    let late = f.hr(start + 2)
    try await f.recorder.ingest(heartRates: [late, f.hr(start + 10)], generation: f.generation())
    let result = try #require(await f.recorder.inspect())
    #expect(result.run.endedAt == boundary)
    #expect(result.run.activeSeconds == 4)
    #expect(result.heartRates.count == 1)
    #expect(result.events.contains { $0.kind == .lateArrival })
}
@Test func transactionFailureRollsBackSamplesStateAndCursorThenRetries() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .source(f.source))
    try f.sql("CREATE TRIGGER fail_checkpoint BEFORE INSERT ON checkpoints BEGIN SELECT RAISE(ABORT,'injected disk failure'); END;")
    f.clock.advance(2)
    try await f.recorder.ingest(locations: [f.gps()], heartRates: [f.hr()], cursor: Data([7]), generation: f.generation())
    await #expect(throws: (any Error).self) { try await f.recorder.pause() }
    let failed = try #require(await f.recorder.inspect())
    #expect(failed.locations.isEmpty && failed.heartRates.isEmpty && failed.cursor == nil)
    #expect(failed.run.state == .recording && failed.run.activeSeconds == 0)
    #expect(await f.recorder.snapshot().pendingCount == 2)
    try f.sql("DROP TRIGGER fail_checkpoint;")
    try await f.recorder.retry()
    let saved = try #require(await f.recorder.inspect())
    #expect(saved.locations.count == 1 && saved.heartRates.count == 1 && saved.cursor == Data([7]))
    #expect(saved.run.activeSeconds == 2)
    #expect(!saved.events.contains { $0.kind == .pause })
}
@Test func savingFailureFreezesBoundaryThroughRetry() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(3)
    try f.sql("CREATE TRIGGER fail_saved BEFORE UPDATE ON runs WHEN NEW.state='saved' BEGIN SELECT RAISE(ABORT,'save failure'); END;")
    await #expect(throws: (any Error).self) { try await f.recorder.finish() }
    #expect(await f.recorder.snapshot().run?.state == .saving)
    f.clock.advance(50); try f.sql("DROP TRIGGER fail_saved;")
    try await f.recorder.retry()
    let result = try #require(await f.recorder.inspect())
    #expect(result.run.activeSeconds == 3)
    #expect(result.run.endedAt == result.run.startedAt + 3)
}
@Test func reopenSavedPreservesRawData() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(1); try await f.recorder.ingest(locations: [f.gps()], generation: f.generation())
    try await f.recorder.finish()
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    let result = try #require(await reopened.inspect())
    #expect(result.run.state == .saved && result.locations.count == 1)
}
@Test func resumedRecoveryCreatesNewInterval() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(2); try await f.recorder.checkpoint(); f.clock.advance(100)
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open(); try await reopened.resume(); f.clock.advance(3); try await reopened.finish()
    let result = try #require(await reopened.inspect())
    #expect(result.run.activeSeconds == 5)
    #expect(result.run.intervals.count == 2)
    #expect(result.run.intervals[0].end == result.run.startedAt + 2)
}
@Test func rejectsOtherSourceAndStaleGeneration() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    try await f.recorder.ingest(heartRates: [f.hr()], generation: f.generation())
    await #expect(throws: RecorderError.self) { try await f.recorder.ingest(locations: [f.gps()], generation: UUID()) }
    try await f.recorder.checkpoint()
    #expect(try await f.recorder.inspect()?.heartRates.isEmpty == true)
}
actor GateDriver: CaptureDriver {
    var continuation: CheckedContinuation<Void, Never>?
    var entered = false
    var receivedRun: RunRecord?
    func start(run: RunRecord, cursor: Data?) async throws { receivedRun = run; entered = true; await withCheckedContinuation { continuation = $0 } }
    func stop(at: Date, generation: UUID) async {}
    func drain(generation: UUID) async throws {}
    func release() { continuation?.resume(); continuation = nil }
}
@Test func startingRejectsCompetingControlsAndReopensInterrupted() async throws {
    let driver = GateDriver(); let f = try Fixture(driver: driver)
    let task = Task { try await f.recorder.start(heartRate: .gpsOnly) }
    while !(await driver.entered) { await Task.yield() }
    await #expect(throws: RecorderError.self) { try await f.recorder.finish() }
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    #expect(await reopened.snapshot().run?.state == .interrupted)
    #expect(await reopened.snapshot().liveActiveSeconds == 0)
    await driver.release(); try await task.value
}
@Test func backlogIsBoundedAndCursorDoesNotAdvance() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    let points = (0..<10_000).map { f.gps(id: String($0)) }
    try await f.recorder.ingest(locations: points, generation: f.generation())
    await #expect(throws: RecorderError.self) { try await f.recorder.ingest(locations: [f.gps()], cursor: Data([9]), generation: f.generation()) }
    #expect(await f.recorder.snapshot().pendingCount == 10_000)
    #expect(await f.recorder.snapshot().captureStop == .unsavedLimit)
    try await f.recorder.retry()
    #expect(try await f.recorder.inspect()?.locations.count == 10_000)
    #expect(try await f.recorder.inspect()?.cursor == nil)
}

actor StopGateDriver: CaptureDriver {
    var entered = false
    var continuation: CheckedContinuation<Void, Never>?
    func start(run: RunRecord, cursor: Data?) async throws {}
    func stop(at: Date, generation: UUID) async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func drain(generation: UUID) async throws {}
    func release() { continuation?.resume(); continuation = nil }
}
@Test func finishDrainsDeliveredBatchAndRejectsCompetingStart() async throws {
    let driver = StopGateDriver(); let f = try Fixture(driver: driver)
    try await f.recorder.start(heartRate: .source(f.source))
    let observed = f.clock.now().utc
    f.clock.advance(3)
    let task = Task { try await f.recorder.finish() }
    while !(await driver.entered) { await Task.yield() }
    #expect(await f.recorder.snapshot().run?.state == .saving)
    await #expect(throws: RecorderError.self) { try await f.recorder.start(heartRate: .gpsOnly) }
    try await f.recorder.ingest(heartRates: [f.hr(observed + 1)], generation: f.generation())
    f.clock.advance(100); await driver.release(); try await task.value
    let result = try #require(await f.recorder.inspect())
    #expect(result.heartRates.count == 1 && result.run.activeSeconds == 3)
    #expect(result.run.endedAt == observed + 3)
}
@Test func reopeningFailedSaveUsesSameFrozenBoundary() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(3)
    try f.sql("CREATE TRIGGER fail_saved BEFORE UPDATE ON runs WHEN NEW.state='saved' BEGIN SELECT RAISE(ABORT,'save failure'); END;")
    await #expect(throws: (any Error).self) { try await f.recorder.finish() }
    f.clock.advance(500); try f.sql("DROP TRIGGER fail_saved;")
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open(); try await reopened.finish()
    let result = try #require(await reopened.inspect())
    #expect(result.run.state == .saved && result.run.activeSeconds == 3)
    #expect(result.run.endedAt == result.run.startedAt + 3)
}

/// A full iPhone can't mark the run as interrupted, so it can't be opened yet.
@Test func aRunThatCouldNotBeOpenedIsFoundOnceThereIsSpace() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(8); try await f.recorder.checkpoint()
    try f.sql("CREATE TRIGGER full BEFORE UPDATE ON runs BEGIN SELECT RAISE(ABORT,'full'); END;")
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    await #expect(throws: StoreError.self) { try await reopened.open() }
    // Nothing waits to be saved, so nothing may say that it is tried again.
    let failed = await reopened.snapshot()
    #expect(failed.run == nil && failed.issue == nil && failed.gpsCount == 0)

    // A new run can't take the place of the old one, even before anything has asked again.
    try f.sql("DROP TRIGGER full;")
    await #expect(throws: RecorderError.invalidState) { try await reopened.start(heartRate: .gpsOnly) }
    let opened = await reopened.snapshot()
    #expect(opened.run?.state == .interrupted && opened.run?.activeSeconds == 8)
    let events = try #require(await reopened.inspect()).events
    #expect(events.filter { $0.kind.rawValue == "interrupted" }.count == 1)
}

@Test func jsonExportPreservesFractionalObservationTimestamps() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    let observed = f.clock.now().utc + 0.123456
    f.clock.advance(1)
    try await f.recorder.ingest(locations: [f.gps(observed)], generation: f.generation())
    try await f.recorder.finish()
    let inspection = try #require(await f.recorder.inspect())
    let decoded = try RecordingInspection(json: inspection.json())
    #expect(abs(decoded.locations[0].observedAt.timeIntervalSince(observed)) < 0.000001)
}

@Test func backwardWallClockChangeRetainsDeliveredRawObservation() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(2, wall: -3598)
    let raw = f.gps()
    try await f.recorder.ingest(locations: [raw], generation: f.generation())
    try await f.recorder.checkpoint()
    let result = try #require(await f.recorder.inspect())
    #expect(result.locations.count == 1 && result.locations[0].observedAt == raw.observedAt)
    #expect(result.run.activeSeconds == 2 && result.run.intervals[0].clockAmbiguous)
}

@Test func interruptedResumeOpensCaptureWindowAndRetainsStartupHeartRate() async throws {
    let f = try Fixture()
    try await f.recorder.start(heartRate: .source(f.source))
    f.clock.advance(2)
    try await f.recorder.checkpoint()
    let cutoff = f.clock.now().utc
    f.clock.advance(100)
    let driver = GateDriver()
    let resumed = Recorder(store: try SQLiteStore(url: f.url), driver: driver, clock: f.clock)
    try await resumed.open()
    let task = Task { try await resumed.resume() }
    while !(await driver.entered) { await Task.yield() }
    let input = try #require(await driver.receivedRun)
    #expect(input.endedAt == nil)
    let raw = f.hr()
    try await resumed.ingest(heartRates: [raw], cursor: Data([42]), generation: input.generation)
    try await resumed.checkpoint()
    let during = try #require(await resumed.inspect())
    #expect(during.run.state == .interrupted && during.run.endedAt == cutoff)
    #expect(during.heartRates.map(\.id) == [raw.id])
    #expect(during.cursor == Data([42]))
    await driver.release()
    try await task.value
    f.clock.advance(3)
    try await resumed.finish()
    let final = try #require(await resumed.inspect())
    #expect(final.heartRates.map(\.id) == [raw.id])
    #expect(final.heartRates.first?.start == raw.start)
    #expect(final.run.activeSeconds == 5)
    #expect(final.run.intervals.first?.end == cutoff)
}

@Test(arguments: [false, true]) func retryFailedStartupRecoversWithoutReopening(timerCheckpoint: Bool) async throws {
    let driver = GateDriver()
    let f = try Fixture(driver: driver)
    let task = Task { try await f.recorder.start(heartRate: .gpsOnly) }
    while !(await driver.entered) { await Task.yield() }
    let cutoff = try #require(await f.recorder.snapshot().run?.checkpoint.utc)
    try f.sql("CREATE TRIGGER fail_updates BEFORE UPDATE ON runs BEGIN SELECT RAISE(ABORT,'injected startup write failure'); END;")
    await driver.release()
    await #expect(throws: (any Error).self) { try await task.value }
    #expect(await f.recorder.snapshot().run?.state == .starting)
    try f.sql("DROP TRIGGER fail_updates;")
    f.clock.advance(100)
    if timerCheckpoint { try await f.recorder.checkpoint() }
    try await f.recorder.retry()
    let recovered = try #require(await f.recorder.inspect())
    #expect(recovered.run.state == .interrupted)
    #expect(recovered.run.endedAt == cutoff)
    #expect(recovered.run.activeSeconds == 0)
    #expect(recovered.events.contains { $0.kind == .startFailed })
    #expect(await f.recorder.snapshot().issue == nil)
    try await f.recorder.finish()
    #expect(await f.recorder.snapshot().run?.state == .saved)
}

@MainActor
final class RetainingDriver: CaptureDriver {
    let deliveries = CaptureDeliveryQueue()
    var recorder: Recorder?
    var injectDrainFailure: (@Sendable () throws -> Void)?
    func start(run: RunRecord, cursor: Data?) async throws {}
    func stop(at: Date, generation: UUID) async {
        if await recorder?.snapshot().run?.state == .saving { try? injectDrainFailure?() }
    }
    func drain(generation: UUID) async throws {
        try await deliveries.drain(to: recorder!, generation: generation, durably: true)
    }
}

@Test @MainActor func finishRetriesRetainedGPSAndHeartRateAfterCapacityIsFreed() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver)
    driver.recorder = f.recorder
    try await f.recorder.start(heartRate: .source(f.source))
    let generation = await f.generation()
    try await f.recorder.ingest(locations: (0..<10_000).map { f.gps(id: String($0)) }, generation: generation)
    let gps = f.gps(id: "retained-gps")
    let hr = f.hr()
    driver.deliveries.enqueue(locations: [gps], generation: generation)
    driver.deliveries.enqueue(heartRates: [hr], cursor: Data([55]), generation: generation)
    await #expect(throws: RecorderError.self) { try await driver.deliveries.drain(to: f.recorder, generation: generation) }
    f.clock.advance(3)
    try await f.recorder.finish()
    let result = try #require(await f.recorder.inspect())
    #expect(result.run.state == .saved)
    #expect(result.locations.count == 10_001)
    #expect(result.locations.contains { $0.id == gps.id })
    #expect(result.heartRates.map(\.id) == [hr.id])
    #expect(result.cursor == Data([55]))
    #expect(driver.deliveries.locationCount(generation: generation) == 0)
}

@Test @MainActor func failedRetainedDrainKeepsSavingAndRetriesSameBoundary() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver)
    driver.recorder = f.recorder
    try await f.recorder.start(heartRate: .source(f.source))
    let generation = await f.generation()
    let gps = f.gps(id: "retained-gps")
    let hr = f.hr()
    driver.deliveries.enqueue(locations: [gps], generation: generation)
    driver.deliveries.enqueue(heartRates: [hr], cursor: Data([56]), generation: generation)
    driver.injectDrainFailure = {
        try f.sql("CREATE TRIGGER IF NOT EXISTS fail_drain BEFORE INSERT ON checkpoints BEGIN SELECT RAISE(ABORT,'injected drain failure'); END;")
    }
    f.clock.advance(3)
    await #expect(throws: (any Error).self) { try await f.recorder.finish() }
    #expect(await f.recorder.snapshot().run?.state == .saving)
    #expect(await f.recorder.snapshot().issue != nil)
    let failed = try #require(await f.recorder.inspect())
    #expect(failed.locations.isEmpty && failed.heartRates.isEmpty && failed.cursor == nil)
    driver.injectDrainFailure = nil
    try f.sql("DROP TRIGGER fail_drain;")
    f.clock.advance(100)
    try await f.recorder.retry()
    let result = try #require(await f.recorder.inspect())
    #expect(result.run.state == .saved && result.run.activeSeconds == 3)
    #expect(result.run.endedAt == result.run.startedAt + 3)
    #expect(result.locations.map(\.id) == [gps.id])
    #expect(result.heartRates.map(\.id) == [hr.id])
    #expect(result.cursor == Data([56]))
}

@Test @MainActor func oldGenerationQueueDoesNotBlockNewTrialDelivery() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver)
    driver.recorder = f.recorder
    try await f.recorder.start(heartRate: .gpsOnly)
    let oldGeneration = await f.generation()
    try await f.recorder.finish()
    f.clock.advance(5)
    try await f.recorder.start(heartRate: .gpsOnly)
    driver.deliveries.enqueue(locations: [f.gps(id: "old-generation")], generation: oldGeneration)
    let newGeneration = await f.generation()
    let gps = f.gps(id: "new-generation")
    driver.deliveries.enqueue(locations: [gps], generation: newGeneration)
    await #expect(throws: RecorderError.self) { try await driver.deliveries.drain(to: f.recorder, generation: oldGeneration) }
    try await driver.deliveries.drain(to: f.recorder, generation: newGeneration)
    try await f.recorder.finish()
    let result = try #require(await f.recorder.inspect())
    #expect(result.locations.map(\.id) == [gps.id])
    #expect(await f.recorder.snapshot().captureStop == nil)
}

@Test func idleInterruptedRunKeepsItsRevision() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(2); try await f.recorder.checkpoint()
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    let revision = try #require(await reopened.snapshot().run?.revision)
    for _ in 0..<3 { f.clock.advance(2); try await reopened.checkpoint() }
    #expect(try await reopened.inspect()?.run.revision == revision)

    await reopened.recordEvent(kind: .battery, detail: "level=0.41")
    try await reopened.checkpoint()
    let written = try #require(await reopened.inspect())
    #expect(written.run.revision == revision + 1 && written.events.last?.kind == .battery)
}

@Test func failedSaveAfterCaptureStoppedLeavesTheRunResumable() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    await f.recorder.captureStopped(.queueFull, generation: await f.generation())
    guard case .captureStopped(.queueFull) = await f.recorder.snapshot().issue else { Issue.record("What stopped isn't saved yet."); return }
    await #expect(throws: RecorderError.invalidState) { try await f.recorder.resume() }
    try await f.recorder.pause()
    #expect(await f.recorder.snapshot().issue == nil)

    try await f.recorder.prepareReview()
    try f.sql("CREATE TRIGGER fail_saved BEFORE UPDATE ON runs WHEN NEW.state='saved' BEGIN SELECT RAISE(ABORT,'save failure'); END;")
    await #expect(throws: StoreError.self) { try await f.recorder.finish() }
    #expect(await f.recorder.snapshot().issue == nil)
    try f.sql("DROP TRIGGER fail_saved;")
    try await f.recorder.resume()
    let resumed = await f.recorder.snapshot()
    #expect(resumed.run?.state == .recording && resumed.captureStop == nil)
}

@Test func unsavedReadingsBlockResuming() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    try await f.recorder.pause()
    await f.recorder.captureStopped(.queueFull, generation: await f.generation())
    await #expect(throws: RecorderError.unsaved) { try await f.recorder.resume() }
    try await f.recorder.retry()
    try await f.recorder.resume()
    #expect(await f.recorder.snapshot().run?.state == .recording)
}

@Test func storeNamesWhatIsWrong() async throws {
    func isMissing(_ error: any Error) -> Bool { if case StoreError.missing = error { true } else { false } }
    func isDamaged(_ error: any Error) -> Bool { if case StoreError.damaged = error { true } else { false } }
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    await #expect { try await f.recorder.inspect(RunID()) } throws: { isMissing($0) }
    try f.sql("UPDATE runs SET body=X'7B7D';")
    await #expect { try await f.recorder.inspect() } throws: { isDamaged($0) }

    let other = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(repeating: 0x41, count: 8192).write(to: other)
    #expect { try SQLiteStore(url: other) } throws: { isDamaged($0) }
}

@Test func eventKindsKeepTheirSavedNames() throws {
    let clock = TestClock()
    for kind in [RecordingEvent.Kind.wallClockChanged, .init(rawValue: "fromALaterVersion")] {
        let data = try JSONEncoder().encode(RecordingEvent(at: clock.now(), kind: kind))
        let saved = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(saved["kind"] as? String == kind.rawValue)
        #expect(try JSONDecoder().decode(RecordingEvent.self, from: data).kind == kind)
    }
}
