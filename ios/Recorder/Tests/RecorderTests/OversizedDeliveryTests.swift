import Foundation
import Testing
import RecorderCore
import SQLiteRecordingStore

@Test @MainActor func oversizedGPSCallbackFinishesWithEveryOriginalObservation() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver)
    driver.recorder = f.recorder
    try await f.recorder.start(heartRate: .gpsOnly)
    let generation = await f.generation()
    let locations = (0..<10_001).map { f.gps(id: String(format: "gps-%05d", $0)) }
    #expect(driver.deliveries.enqueue(locations: locations, cursor: Data([7]), generation: generation))
    #expect(driver.deliveries.queuedObservationCount == locations.count)
    f.clock.advance(3)

    try await f.recorder.finish()

    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    let saved = try #require(await reopened.inspect())
    #expect(saved.run.state == .saved && saved.run.activeSeconds == 3)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(saved.locations) == encoder.encode(locations))
    #expect(saved.cursor == Data([7]))
    #expect(driver.deliveries.queuedObservationCount == 0)
}

@Test @MainActor func oversizedHeartRateCallbackKeepsEveryPacketAndItsOriginalIdentity() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver)
    driver.recorder = f.recorder
    let source = CaptureSource.bluetooth(peripheral: UUID(), name: "HRM 200")
    try await f.recorder.start(heartRate: .source(source))
    let generation = await f.generation()
    let location = f.gps(id: "gps")
    let heartRates = (0..<10_001).map {
        HRObservation(id: String(format: "hr-%05d", $0), packet: Data([0, 143]), delivered: f.clock.now(), source: source)
    }
    driver.deliveries.enqueue(locations: [location], heartRates: heartRates, cursor: Data([7]), generation: generation)

    try await f.recorder.finish()

    let saved = try #require(await f.recorder.inspect())
    #expect(saved.run.state == .saved && saved.locations.map(\.id) == [location.id])
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(saved.heartRates) == encoder.encode(heartRates))
    #expect(saved.cursor == Data([7]))
    #expect(driver.deliveries.queuedObservationCount == 0 && driver.deliveries.queuedPacketBytes == 0)
}

@Test(arguments: [0, 10_000, 20_000]) @MainActor
func oversizedMixedCallbackRetainsCursorAndEvidenceAcrossCheckpointFailure(failingObservation: Int) async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver)
    driver.recorder = f.recorder
    try await f.recorder.start(heartRate: .source(f.source))
    let generation = await f.generation()
    try await f.recorder.ingest(cursor: Data([1]), generation: generation)
    try await f.recorder.checkpoint()
    let locations = (0..<20_001).map { f.gps(id: String(format: "gps-%05d", $0)) }
    let heartRates = (0..<2).map { HRObservation(id: "hr-\($0)", packet: Data([0, 143]), delivered: f.clock.now(), source: f.source) }
    let otherSource = CaptureSource.bluetooth(peripheral: UUID(), name: "Other belt")
    let excluded = HRObservation(id: "other-source", packet: Data([0, 75]), delivered: f.clock.now(), source: otherSource)
    driver.deliveries.enqueue(locations: locations, heartRates: heartRates + [excluded], cursor: Data([7]), generation: generation)
    let failingID = locations[failingObservation].id
    driver.injectDrainFailure = {
        try f.sql("""
            CREATE TRIGGER IF NOT EXISTS fail_oversized_checkpoint BEFORE INSERT ON checkpoints
            WHEN EXISTS (SELECT 1 FROM gps WHERE id='\(failingID)')
            BEGIN SELECT RAISE(ABORT,'injected oversized checkpoint failure'); END;
            """)
    }
    f.clock.advance(3)

    await #expect(throws: SQLiteError.self) { try await f.recorder.finish() }

    let failed = try #require(await f.recorder.inspect())
    #expect(failed.run.state == .saving && failed.cursor == Data([1]))
    #expect(failed.locations.count <= failingObservation)
    if failingObservation > 0 { #expect(!failed.locations.isEmpty) }
    #expect(failed.locations.map(\.id) == locations.prefix(failed.locations.count).map(\.id))
    #expect(failed.heartRates.isEmpty)
    #expect(await f.recorder.snapshot().pendingCount > 0)
    #expect(driver.deliveries.queuedObservationCount == locations.count + heartRates.count + 1 - failed.locations.count)
    driver.injectDrainFailure = nil
    try f.sql("""
        DROP TRIGGER fail_oversized_checkpoint;
        CREATE TRIGGER prevent_early_cursor BEFORE UPDATE ON cursors
        WHEN NEW.body=X'07' AND ((SELECT count(*) FROM gps) != 20001 OR (SELECT count(*) FROM hr) != 2)
        BEGIN SELECT RAISE(ABORT,'cursor advanced before all original evidence'); END;
        """)
    f.clock.advance(100)

    try await f.recorder.retry()

    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    let saved = try #require(await reopened.inspect())
    #expect(saved.run.state == .saved && saved.run.activeSeconds == 3)
    #expect(saved.run.endedAt == saved.run.startedAt + 3)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(try encoder.encode(saved.locations) == encoder.encode(locations))
    #expect(try encoder.encode(saved.heartRates) == encoder.encode(heartRates))
    #expect(saved.cursor == Data([7]))
    #expect(driver.deliveries.queuedObservationCount == 0)
}

@Test @MainActor func oversizedStaleGenerationCannotCommitIntoTheNextRun() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver)
    driver.recorder = f.recorder
    try await f.recorder.start(heartRate: .gpsOnly)
    let oldGeneration = await f.generation()
    try await f.recorder.finish()
    f.clock.advance(3)
    try await f.recorder.start(heartRate: .gpsOnly)
    driver.deliveries.enqueue(locations: (0..<10_001).map { f.gps(id: "old-\($0)") }, cursor: Data([9]), generation: oldGeneration)
    let generation = await f.generation()
    let location = f.gps(id: "new")
    driver.deliveries.enqueue(locations: [location], cursor: Data([7]), generation: generation)

    await #expect(throws: RecorderError.staleCallback) {
        try await driver.deliveries.drain(to: f.recorder, generation: oldGeneration, durably: true)
    }
    try await f.recorder.finish()

    let saved = try #require(await f.recorder.inspect())
    #expect(saved.locations.map(\.id) == [location.id])
    #expect(saved.cursor == Data([7]))
    #expect(driver.deliveries.locationCount(generation: oldGeneration) == 10_001)
    #expect(driver.deliveries.locationCount(generation: generation) == 0)
}
