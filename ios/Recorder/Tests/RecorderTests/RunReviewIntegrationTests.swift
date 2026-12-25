import Foundation
import Testing
import CSQLite
import RecorderCore
import SQLiteRecordingStore

@Test func savedRunReviewReconstructsPausedRouteAndHeartRateFromSQLite() async throws {
    let f = try Fixture()
    defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
    let source = CaptureSource.bluetooth(peripheral: UUID(uuidString: "00000000-0000-0000-0000-000000000200")!, name: "Synthetic HRM 200")
    try await f.recorder.start(heartRate: .source(source))
    let generation = await f.generation()

    func gps(_ metres: Double, longitude: Double, altitude: Double, id: String) -> GPSObservation {
        GPSObservation(id: id, observedAt: f.clock.now().utc, delivered: f.clock.now(),
                       latitude: 59.91 + metres / 6_371_008.8 * 180 / .pi,
                       longitude: longitude, horizontalAccuracy: 8, verticalAccuracy: 3, altitude: altitude,
                       source: "Synthetic review fixture")
    }
    func heart(_ bpm: UInt8, id: String) -> HRObservation {
        HRObservation(id: id, packet: Data([0, bpm]), delivered: f.clock.now(), source: source)
    }

    for index in 0...60 {
        if index > 0 { f.clock.advance(5) }
        let reading: [HRObservation]
        if index == 20 {
            reading = [HRObservation(id: "invalid", packet: Data([0]), delivered: f.clock.now(), source: source)]
            await f.recorder.recordEvent(kind: .bluetoothUnavailable, detail: "Synthetic coverage gap")
        } else {
            reading = (20..<40).contains(index) ? [] : [heart(140, id: "first-hr-\(index)")]
        }
        let progress = Double(index) / 60
        try await f.recorder.ingest(locations: [gps(progress * 1000, longitude: 10.75, altitude: 50 + 70 * progress, id: "first-gps-\(index)")],
                                   heartRates: reading, generation: generation)
        if index.isMultiple(of: 2) { try await f.recorder.checkpoint() }
    }
    try await f.recorder.pause()
    f.clock.advance(30)
    try await f.recorder.ingest(locations: [gps(1000, longitude: 10.755, altitude: 500, id: "paused-gps")],
                               heartRates: [heart(240, id: "paused-hr")], generation: generation)
    f.clock.advance(30)
    try await f.recorder.resume()
    for index in 0...60 {
        if index > 0 { f.clock.advance(5) }
        let progress = Double(index) / 60
        try await f.recorder.ingest(locations: [gps(1000 + progress * 1000, longitude: 10.76, altitude: 120 - 60 * progress, id: "second-gps-\(index)")],
                                   heartRates: [heart(150, id: "second-hr-\(index)")], generation: generation)
        if index.isMultiple(of: 2) { try await f.recorder.checkpoint() }
    }
    f.clock.advance(15)
    try await f.recorder.prepareReview()
    let review = try #require(await f.recorder.inspect())
    #expect(review.run.state == .reviewing)
    let reviewMetrics = RunMetricsCalculator.calculate(review)
    try await f.recorder.finish()

    let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
    try await reopened.open()
    let rows = try await reopened.savedRuns()
    #expect(rows.count == 1)
    let row = try #require(rows.first)
    let inspection = try await reopened.inspect(row.id)
    let original = try inspection.json()
    let metrics = RunMetricsCalculator.calculate(inspection)
    #expect(reviewMetrics.summary.distanceMetres == metrics.summary.distanceMetres)
    #expect(reviewMetrics.summary.activeSeconds == metrics.summary.activeSeconds)
    #expect(reviewMetrics.track == metrics.track)
    #expect(reviewMetrics.splitHeartRates.count == metrics.splitHeartRates.count)
    #expect(reviewMetrics.movement?.movingSeconds == metrics.movement?.movingSeconds)
    #expect(reviewMetrics.bestEfforts.count == metrics.bestEfforts.count)
    #expect(reviewMetrics.elevation?.change.gainMetres == metrics.elevation?.change.gainMetres)
    #expect(metrics.source.runID == row.id && metrics.source.revision == row.revision)
    #expect(metrics.summary.activeSeconds == 615 && metrics.summary.elapsedSeconds == 675)
    #expect(abs(try #require(metrics.summary.distanceMetres) - 2000) < 0.001)
    #expect(abs(try #require(metrics.summary.secondsPerKilometre) - 307.5) < 0.001)
    #expect(metrics.routeSegments.count == 2)
    #expect(metrics.splits.count == 3)
    #expect(metrics.splits.map(\.kind) == [.kilometre, .kilometre, .timeOnly])
    #expect(zip(metrics.splits.map(\.activeSeconds), [300.0, 300, 15]).allSatisfy { abs($0 - $1) < 0.001 })
    #expect(abs(metrics.gpsCoveredActiveSeconds - 600) < 0.001)
    #expect(abs(metrics.heartRate.coveredActiveSeconds - 505) < 0.001)
    for (ordinal, expectedBPM, expectedCoverage) in [(1, 140.0, 200.0), (2, 150.0, 300.0), (3, 150.0, 5.0)] {
        let result = try #require(metrics.splitHeartRates[ordinal])
        #expect(abs(result.averageBPM - expectedBPM) < 0.001)
        #expect(abs(result.coveredActiveSeconds - expectedCoverage) < 0.001)
    }
    let drawn = TrackMetrics(try #require(metrics.track))
    let pace = try #require(drawn.paceChart)
    #expect(pace.averages.allSatisfy { abs(($0 ?? 0) - 300) < 0.001 })
    // The belt was silent for a third of the first kilometre.
    #expect(try #require(drawn.heartRateChart).lines.count == 2)
    let averageBPM = try #require(metrics.heartRate.averageBPM)
    let expectedAverage = (140.0 * 200 + 150 * 305) / 505
    #expect(abs(averageBPM - expectedAverage) < 0.001)
    #expect(metrics.heartRate.maximumBPM == 150)
    #expect(inspection.locations.contains { $0.id == "paused-gps" && $0.altitude == 500 && $0.verticalAccuracy == 3 })
    let elevation = try #require(metrics.elevation)
    #expect(elevation.segments.count == 2)
    #expect(abs(elevation.change.gainMetres - 70) < 0.001 && abs(elevation.change.lossMetres - 60) < 0.001)
    #expect(abs(elevation.change.coveredActiveSeconds - 600) < 0.001)
    let uphill = try #require(elevation.splits[1]?.gradeAdjustedPace)
    let downhill = try #require(elevation.splits[2]?.gradeAdjustedPace)
    #expect(uphill.secondsPerKilometre < 300)
    #expect(downhill.secondsPerKilometre > 300)
    #expect(elevation.change.gradeAdjustedPace != nil)
    #expect(inspection.heartRates.contains { $0.id == "paused-hr" && $0.bpm == 240 })
    #expect(try inspection.json() == original)
    let decoded = try JSONDecoder.recordingExport.decode(RecordingInspection.self, from: original)
    let decodedMetrics = RunMetricsCalculator.calculate(decoded)
    #expect(decodedMetrics.summary.distanceMetres == metrics.summary.distanceMetres)
    #expect(decodedMetrics.elevation?.change.gainMetres == elevation.change.gainMetres)

    if let output = ProcessInfo.processInfo.environment["BETTER_RUN_UI_FIXTURE_PATH"] {
        try exportReviewFixture(from: f.url, to: URL(fileURLWithPath: output))
        print("Synthetic UI fixture \(row.id) saved to \(output)")
    }
}

private extension JSONDecoder {
    static var recordingExport: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}

private func exportReviewFixture(from source: URL, to destination: URL) throws {
    try #require(!FileManager.default.fileExists(atPath: destination.path))
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    var input: OpaquePointer?
    try #require(sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
    defer { sqlite3_close(input) }
    var output: OpaquePointer?
    try #require(sqlite3_open(destination.path, &output) == SQLITE_OK)
    defer { sqlite3_close(output) }
    let backup = try #require(sqlite3_backup_init(output, "main", input, "main"))
    let copied = sqlite3_backup_step(backup, -1)
    let finished = sqlite3_backup_finish(backup)
    try #require(copied == SQLITE_DONE && finished == SQLITE_OK)
}
