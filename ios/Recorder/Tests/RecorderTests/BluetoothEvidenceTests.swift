import Foundation
import Testing
import RecorderCore
import SQLiteRecordingStore

@Test func heartRatePacketsDecodeFlagsAndOptionalFields() {
    #expect(HeartRateMeasurement.decode(Data([0x00, 143])) == .reading(bpm: 143, contact: .unknown, energy: nil, rrIntervals: []))
    #expect(HeartRateMeasurement.decode(Data([0x02, 70])) == .reading(bpm: 70, contact: .unknown, energy: nil, rrIntervals: []))
    #expect(HeartRateMeasurement.decode(Data([0x07, 0x2C, 0x01])) == .reading(bpm: 300, contact: .detected, energy: nil, rrIntervals: []))
    #expect(HeartRateMeasurement.decode(Data([0x1F, 0x2C, 0x01, 0x34, 0x12, 0x00, 0x04, 0xAB, 0x03]))
            == .reading(bpm: 300, contact: .detected, energy: 0x1234, rrIntervals: [1024, 939]))
}

@Test func malformedContactAndZeroPacketsDoNotProduceUsableBPM() {
    let cases: [([UInt8], HeartRateMeasurement.Unavailable)] = [
        ([], .missingFlags), ([0], .missingHeartRate), ([1, 80], .missingHeartRate),
        ([8, 80], .missingEnergy), ([8, 80, 1], .missingEnergy),
        ([16, 80], .invalidRRTail), ([16, 80, 1], .invalidRRTail), ([16, 80, 1, 2, 3], .invalidRRTail),
        ([0, 80, 1], .unexpectedTrailingBytes), ([4, 80], .contactNotDetected), ([0, 0], .zeroHeartRate)
    ]
    for (bytes, reason) in cases {
        let decoded = HeartRateMeasurement.decode(Data(bytes))
        #expect(decoded == .unavailable(reason))
        #expect(decoded.bpm == nil)
    }
}

@Test func bluetoothSourceIdentityAndFreshnessUseCanonicalPeerAndReceiptEpoch() throws {
    let peer = UUID()
    let source = CaptureSource.bluetooth(peripheral: peer, name: "HRM 200")
    #expect(source.bluetoothPeripheralID == peer)
    #expect(source.id == "bluetooth:\(peer.uuidString.lowercased())")
    let sourceJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? [String: Any])
    #expect(sourceJSON["bundleIdentifier"] == nil)
    #expect(CaptureSource(id: peer.uuidString, name: "HRM 200", bundleIdentifier: "legacy").bluetoothPeripheralID == nil)
    let mark = TimeMark(utc: Date(timeIntervalSince1970: 100), uptime: 50, epoch: UUID())
    let observation = HRObservation(id: "receipt", packet: Data([0, 80]), delivered: mark, source: source)
    #expect(observation.start == mark.utc && observation.end == mark.utc)
    #expect(observation.sampleID == nil && observation.seriesIndex == nil && observation.timeBasis == .bluetoothReceipt)
    #expect(observation.isFresh(at: TimeMark(utc: mark.utc + 3600, uptime: 59, epoch: mark.epoch)))
    #expect(!observation.isFresh(at: TimeMark(utc: mark.utc, uptime: 61, epoch: mark.epoch)))
    #expect(!observation.isFresh(at: TimeMark(utc: mark.utc, uptime: 51, epoch: UUID())))
    #expect(!observation.isFresh(at: TimeMark(utc: mark.utc, uptime: 49, epoch: mark.epoch)))
}

@Test func legacyFlatHeartRateRetainsIdentityAndFractionalDatesWhenReencoded() throws {
    let data = Data("""
        {"id":"sample/3","sampleID":"4e61255d-852c-4018-a9bc-bfbe20eb41be","seriesIndex":3,
         "start":1800000000.123456,"end":1800000000.654321,"bpm":143,
         "delivered":{"utc":1800000002.333333,"uptime":102.25,"epoch":"3ab8b232-1c72-4cee-a529-a72389dfe6ba"},
         "source":{"id":"healthkit|belt","name":"Legacy belt","bundleIdentifier":"legacy.source"}}
        """.utf8)
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
    let observation = try decoder.decode(HRObservation.self, from: data)
    #expect(observation.sampleID == UUID(uuidString: "4e61255d-852c-4018-a9bc-bfbe20eb41be"))
    #expect(observation.seriesIndex == 3 && observation.bpm == 143 && observation.packet == nil)
    #expect(observation.source.bundleIdentifier == "legacy.source")
    #expect(abs(observation.start.timeIntervalSince1970 - 1_800_000_000.123456) < 0.000001)
    #expect(abs(observation.end.timeIntervalSince1970 - 1_800_000_000.654321) < 0.000001)
    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970
    let encoded = try #require(JSONSerialization.jsonObject(with: encoder.encode(observation)) as? [String: Any])
    #expect(encoded["sampleID"] != nil && encoded["evidence"] == nil)
}

@Test func formatOneGPSOnlyInspectionDecodesAndVersionCannotMislabelBluetooth() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .gpsOnly)
    f.clock.advance(1.125)
    try await f.recorder.ingest(locations: [f.gps()], generation: f.generation())
    try await f.recorder.finish()
    var inspection = try #require(await f.recorder.inspect())
    #expect(inspection.run.formatVersion == 2)
    inspection.run.formatVersion = 1
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
    let legacy = try decoder.decode(RecordingInspection.self, from: inspection.json())
    #expect(legacy.run.formatVersion == 1 && legacy.run.heartRate == .gpsOnly)
    #expect(legacy.locations[0].observedAt == f.clock.now().utc)
    let source = CaptureSource.bluetooth(peripheral: UUID(), name: "Belt")
    inspection.heartRates = [HRObservation(id: "packet", packet: Data([0, 80]), delivered: f.clock.now(), source: source)]
    #expect(throws: RecorderError.self) { try inspection.json() }
    #expect(throws: RecorderError.self) { try JSONEncoder().encode(inspection) }
    inspection.run.formatVersion = 2
    let json = try #require(JSONSerialization.jsonObject(with: inspection.json()) as? [String: Any])
    let heartRate = try #require((json["heartRates"] as? [[String: Any]])?.first)
    #expect(heartRate["sampleID"] == nil && heartRate["start"] == nil && heartRate["end"] == nil)
    #expect((heartRate["evidence"] as? [String: Any])?["kind"] as? String == "bluetoothReceipt")
}

@Test func versionOneHealthKitRunReopensAndSavesWithoutChangingItsEvidence() async throws {
    let f = try Fixture(); try await f.recorder.start(heartRate: .source(f.source))
    f.clock.advance(0.125)
    let observation = f.hr()
    try await f.recorder.ingest(heartRates: [observation], generation: f.generation())
    try await f.recorder.checkpoint()
    try f.sql("UPDATE runs SET body=json_set(body,'$.formatVersion',1);")
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open(); try await reopened.finish()
    let saved = try #require(await reopened.inspect())
    #expect(saved.run.formatVersion == 1 && saved.run.state == .saved)
    #expect(saved.heartRates[0].sampleID == observation.sampleID && saved.heartRates[0].start == observation.start)
    let json = try #require(JSONSerialization.jsonObject(with: saved.json()) as? [String: Any])
    let sample = try #require((json["heartRates"] as? [[String: Any]])?.first)
    #expect(sample["sampleID"] != nil && sample["evidence"] == nil)
}

@Test @MainActor func bluetoothPacketsSurviveSQLiteRollbackRetryPauseAndReopen() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver); driver.recorder = f.recorder
    let source = CaptureSource.bluetooth(peripheral: UUID(), name: "HRM 200")
    try await f.recorder.start(heartRate: .source(source))
    let generation = await f.generation()
    f.clock.advance(2); try await f.recorder.pause()
    f.clock.advance(0.125)
    let packets = [Data([0x1E, 143, 7, 0, 0x00, 0x04]), Data([0x1E, 143, 7, 0, 0x00, 0x04]), Data([4, 80]), Data([1])]
    let observations = packets.enumerated().map { HRObservation(id: "notification-\($0.offset)", packet: $0.element, delivered: f.clock.now(), source: source) }
    driver.deliveries.enqueue(heartRates: observations, generation: generation)
    driver.injectDrainFailure = {
        try f.sql("CREATE TRIGGER IF NOT EXISTS fail_ble_drain BEFORE INSERT ON checkpoints BEGIN SELECT RAISE(ABORT,'injected drain failure'); END;")
    }
    await #expect(throws: (any Error).self) { try await f.recorder.finish() }
    #expect(driver.deliveries.queuedObservationCount == 4)
    #expect(driver.deliveries.queuedPacketBytes == packets.reduce(0) { $0 + $1.count })
    #expect(await f.recorder.snapshot().run?.state == .saving)
    #expect(try await f.recorder.inspect()?.heartRates.isEmpty == true)
    driver.injectDrainFailure = nil
    try f.sql("DROP TRIGGER fail_ble_drain;")
    try await f.recorder.retry()
    #expect(driver.deliveries.queuedObservationCount == 0 && driver.deliveries.queuedPacketBytes == 0)
    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    let saved = try #require(await reopened.inspect())
    #expect(saved.run.state == .saved && saved.run.activeSeconds == 2)
    #expect(saved.heartRates.map(\.id) == observations.map(\.id))
    #expect(saved.heartRates.compactMap(\.packet) == packets)
    #expect(saved.heartRates.compactMap(\.bpm) == [143, 143])
    #expect(saved.heartRates.allSatisfy { $0.source == source && $0.delivered == f.clock.now() && $0.sampleID == nil })
    #expect(saved.activity(at: observations[0].start) == "outside active interval")
}

@Test @MainActor func sharedWatermarksRetainWholeCrossingCallbacksAndDurableDrain() async throws {
    let driver = RetainingDriver()
    let f = try Fixture(driver: driver); driver.recorder = f.recorder
    let source = CaptureSource.bluetooth(peripheral: UUID(), name: "Belt")
    try await f.recorder.start(heartRate: .source(source))
    let generation = await f.generation()
    #expect(!driver.deliveries.enqueue(locations: (0..<999).map { f.gps(id: "gps-\($0)") }, generation: generation))
    let crossing = [0, 1].map { HRObservation(id: "crossing-\($0)", packet: Data([0, 80]), delivered: f.clock.now(), source: source) }
    #expect(driver.deliveries.enqueue(heartRates: crossing, generation: generation))
    #expect(driver.deliveries.queuedObservationCount == 1001)
    try await f.recorder.finish()
    #expect(try await f.recorder.inspect()?.heartRates.count == 2)
    #expect(try await f.recorder.inspect()?.locations.count == 999)
    #expect(driver.deliveries.queuedObservationCount == 0)
    let large = HRObservation(id: "large", packet: Data(repeating: 0, count: 1_048_577), delivered: f.clock.now(), source: source)
    #expect(driver.deliveries.enqueue(heartRates: [large], generation: generation))
    #expect(driver.deliveries.queuedPacketBytes == 1_048_577)
    try await driver.deliveries.drain(to: f.recorder, generation: generation, durably: true)
    #expect(try await f.recorder.inspect()?.heartRates.first { $0.id == "large" }?.packet == large.packet)
}
