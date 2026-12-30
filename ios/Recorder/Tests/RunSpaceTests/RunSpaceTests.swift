import CryptoKit
import Foundation
import Testing
@testable import TrackFiles
@testable import RecorderCore
@testable import Atproto
@testable import RunSpace

private func recording(_ name: String = "bluetooth-r10") throws -> RecordingInspection {
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return try decoder.decode(RecordingInspection.self, from: Data(contentsOf: fixtures.appendingPathComponent("\(name).json")))
}

private struct Prepared {
    let run: PreparedRun
    let file: URL
    var key: String { run.key }
    var activity: ActivityRecord { run.activity }
}

private extension RunSpace {
    @discardableResult func save(_ run: Prepared) async throws -> String { try await save(run.run, file: run.file, for: FakeHost.did) }
}

private func prepared(_ inspection: RecordingInspection, key: String = RecordKey.make()) throws -> Prepared {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return Prepared(run: try PreparedRun(inspection: inspection, key: key, clientID: "https://better-run.test/oauth-client-metadata.json",
                    device: .init(manufacturer: "Apple", model: "iPhone"),
                    file: file), file: file)
}

@Test func aRunComesBackIdentical() async throws {
    let host = FakeHost(), inspection = try recording()
    let space = RunSpace(session: try await signedIn(host)), run = try prepared(inspection)
    #expect(try await space.list().runs.isEmpty)
    try await space.prepare()
    #expect(try await space.list().runs.isEmpty)
    try await space.save(run)
    #expect(try await space.list().runs == [.init(key: run.key, activity: run.activity)])
    #expect(try await space.file(for: .init(key: run.key, activity: run.activity))?.data == RunDocument(inspection).file)
    try await space.delete(run.key, for: FakeHost.did)
    #expect(await host.records.isEmpty)
}

/// The fixture is 94 steps of 15 metres at 3 m/s, with a minute's stop and half a minute's pause. Android tests the same numbers.
@Test func aFinishedRunCountsTheTimeSpentMoving() throws {
    let activity = try RunDocument(recording("splits")).activity
    #expect(activity.elapsedTime == 560 && activity.movingTime == 470)
    #expect(activity.distance.flatMap(Double.init).map { abs($0 - 1_410) < 0.1 } == true)
    let laps = try #require(activity.laps)
    #expect(laps.map(\.movingTimeMs) == [333_333, 136_667])
    #expect(laps.map(\.avgHeartRate) == [136, nil])
    // 100 seconds at 120 and 65 at 160. Averaging the readings themselves would give 150.
    #expect(activity.metrics?.avgHeartRate == 136 && activity.metrics?.maxHeartRate == 160)
}

@Test func preparingLeavesAnExistingRingAlone() async throws {
    let host = FakeHost()
    let space = RunSpace(session: try await signedIn(host))
    try await space.prepare()
    try await space.prepare()
    #expect(await host.spaces == ["at:space/\(FakeHost.did)/space.for-my.ring/private"])
    #expect(await host.calls.filter { $0 == "com.atproto.space.createSpace" }.count == 1)
}

@Test(arguments: ["uploadBlob", "putRecord", "getRecord"])
func aRetryAfterALostReplyLeavesOneRun(_ method: String) async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), run = try prepared(recording())
    try await space.prepare()
    await host.configure { $0.loseReply = method }
    await #expect(throws: AtprotoError.unavailable) { try await space.save(run) }
    try await space.save(run)
    #expect(try await space.list().runs.count == 1)
    #expect(await host.records.count == 1)
}

@Test func aRetryKeepsATitleTheRunnerAdded() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), run = try prepared(recording())
    try await space.prepare()
    try await space.save(run)
    var edited = run.activity
    edited.title = "Along the river"
    await host.overwrite(ActivityRecord.collection, run.key, try JSONValue(encoding: edited))
    try await space.save(run)
    #expect(try await space.list().runs.first?.activity.title == "Along the river")
}

@Test func aRunNeverReplacesADifferentOne() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), run = try prepared(recording())
    try await space.prepare()
    try await space.save(run)
    let other = try prepared(hillRun(), key: run.key)
    await #expect(throws: RunSpaceError.conflict) { try await space.save(other) }
    #expect(try await space.list().runs.map(\.activity) == [run.activity])
}

@Test func aDamagedUploadIsNeverConfirmed() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), run = try prepared(recording())
    try await space.prepare()
    await host.configure { $0.corruptUploads = true }
    await #expect(throws: RunSpaceError.damaged) { try await space.save(run) }
    #expect(await host.records.isEmpty)
}

@Test func historyShowsOtherAppsRunsAndSkipsUnreadableOnes() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host))
    try await space.prepare()
    await host.overwrite(ActivityRecord.collection, "3aaaaaaaaaaa2", .object([
        "$type": .string(ActivityRecord.collection), "sport": .string("ride"), "startedAt": .string("2026-12-01T08:00:00Z"),
        "createdAt": .string("2026-12-01T10:00:00Z"), "somethingNew": .array([.integer(1)]),
    ]))
    await host.overwrite(ActivityRecord.collection, "3aaaaaaaaaab2", .object(["sport": .integer(4)]))
    #expect(try await space.list().runs.map(\.activity.sport) == ["ride"])
    let ride = try #require(try await space.list().runs.first)
    #expect(!ride.hasTrack)
    #expect(try await space.file(for: ride) == nil)
}

@Test func theActivityMatchesTheSharedFormat() throws {
    let inspection = try recording()
    let run = try prepared(inspection), file = try Data(contentsOf: run.file)
    guard case .object(let fields) = try JSONValue(encoding: run.activity) else { Issue.record("Not an object"); return }
    #expect(fields["$type"] == .string("space.for-my.activity"))
    #expect(fields["sources"] == .array([.object([
        "service": .string("better_run"), "originalFileSha256": .string(PreparedRun.hex(SHA256.hash(data: file))),
        "file": .object(["$type": .string("blob"), "ref": .object(["$link": .string(PreparedRun.cid(file))]),
                         "mimeType": .string("application/vnd.ant.fit"), "size": .integer(file.count)]),
    ])]))
    #expect(run.activity.startedAt.hasSuffix("Z"))
    #expect(run.activity.elapsedTime == Int(inspection.run.endedAt!.timeIntervalSince(inspection.run.startedAt).rounded()))
}

@Test(arguments: ["bluetooth-r10", "bluetooth-r11"])
func lapsFollowEachOtherAndAddUp(_ name: String) throws {
    let inspection = try recording(name), run = try prepared(inspection).activity
    let laps = try #require(run.laps)
    #expect(!laps.isEmpty)
    #expect(laps.first?.startOffsetMs == 0)
    for (lap, next) in zip(laps, laps.dropFirst()) { #expect(lap.startOffsetMs! + lap.elapsedTimeMs == next.startOffsetMs) }
    #expect(laps.allSatisfy { ($0.movingTimeMs ?? 0) <= $0.elapsedTimeMs })
    #expect(abs(laps.reduce(0) { $0 + $1.elapsedTimeMs } / 1_000 - run.elapsedTime!) <= 1)
    #expect(abs(laps.reduce(0) { $0 + Double($1.distance ?? "0")! } - Double(run.distance!)!) < 1)
}

/// Twenty minutes with a two-minute pause and one minute standing still, uphill all the way.
private func hillRun() -> RecordingInspection {
    let epoch = UUID(), start = Date(timeIntervalSince1970: 1_800_000_000)
    func mark(_ seconds: Double) -> TimeMark { TimeMark(utc: start + seconds, uptime: 100 + seconds, epoch: epoch) }
    var fixes: [GPSObservation] = [], metres = 0.0
    for second in 0...1200 where !(600..<720).contains(second) {
        let moves = !(300..<360).contains(second)
        if second > 0, moves { metres += 3 }
        // A bend halfway, so the route is more than one straight line.
        let north = min(metres, 1_500), east = max(0, metres - 1_500)
        var fix = GPSObservation(id: "gps-\(second)", observedAt: start + Double(second), delivered: mark(Double(second)),
                                 latitude: 59 + north / 111_195, longitude: 10 + east / 57_270, horizontalAccuracy: 5)
        fix.altitude = 100 + metres / 50
        fix.verticalAccuracy = 3
        fixes.append(fix)
    }
    let intervals = [ActiveInterval(start: start, end: start + 600, seconds: 600, clockAmbiguous: false),
                     ActiveInterval(start: start + 720, end: start + 1200, seconds: 480, clockAmbiguous: false)]
    let run = RunRecord(id: RunID(epoch), generation: epoch, state: .saved, startedAt: start, endedAt: start + 1200, localOffsetSeconds: 3600,
                        appVersion: "test", heartRate: .gpsOnly, activeSeconds: 1080, intervals: intervals, checkpoint: mark(1200), revision: 1)
    return RecordingInspection(run: run, locations: fixes, heartRates: [], events: [], checkpoints: [], cursor: nil)
}

@Test func theRecordCarriesTheWholeRun() throws {
    let document = try RunDocument(hillRun()), run = document.activity
    #expect(document.isComplete)
    #expect(run.elapsedTime == 1200)
    #expect(abs((run.movingTime ?? 0) - 1020) <= 10)
    let climbed = try #require(run.elevationGain.flatMap(Double.init))
    #expect(abs(climbed - Double(run.distance!)! / 50) < 3)
    // A straight line with one bend needs few points, and each has an altitude.
    #expect((3...20).contains(run.route.count))
    #expect(run.elevationProfile.count == run.route.count)
    let laps = try #require(run.laps)
    #expect(laps.count == 4)
    #expect(laps.allSatisfy { $0.elevationGain != nil })
    #expect(zip(laps, laps.dropFirst()).allSatisfy { $0.startOffsetMs! < $1.startOffsetMs! })
    // The second kilometre holds the pause.
    #expect(laps[1].elapsedTimeMs - laps[1].movingTimeMs! >= 119_000)
    let track = TrackMetrics(try RunFile(document.file).track)
    #expect(track.activeSeconds == 1080 && track.routeSegments.count == 2)
    #expect(abs(track.splits.reduce(0) { $0 + $1.distanceMetres } - Double(run.distance!)!) < 1)
}

@Test func longRoutesAreSimplifiedNotCut() throws {
    let points = (0..<20_000).map { step -> RoutePoint in
        let angle = Double(step) / 40
        return RoutePoint(latitude: 59 + Double(step) * 1e-5, longitude: 10 + sin(angle) * 1e-3)
    }
    let kept = ActivityRecord.simplified(points, tolerance: 5)
    #expect(kept.first == 0 && kept.last == 19_999 && kept.count < 10_000)
    let samples = points.enumerated().map { Track.Sample(seconds: Double($0.offset), position: $0.element, altitudeMetres: 10) }
    let run = ActivityRecord(describing: hillRun(), metrics: RunMetricsCalculator.calculate(hillRun()),
                             track: Track(startedAt: .now, periods: [], samples: samples), now: .now)
    #expect((500...1_000).contains(run.route.count))
    #expect(abs(run.route.last!.latitude - points.last!.latitude) < 2e-5)
    #expect(run.elevationProfile.count == run.route.count)
}

/// Stores a run as the first builds did, and returns its key.
private func saveEarly(_ inspection: RecordingInspection, on host: FakeHost, title: String? = nil) async throws -> String {
    let json = try inspection.json(), key = RecordKey.make()
    var activity = try RunDocument(inspection).activity
    activity.sources = [.init(service: "better_run", originalFileSha256: PreparedRun.hex(SHA256.hash(data: json)))]
    activity.title = title
    await host.overwrite(ActivityRecord.collection, key, try JSONValue(encoding: activity))
    await host.overwrite("app.better-run.recording", key, .object([
        "$type": .string("app.better-run.recording"), "file": await host.attach(try Gzip.compress(json), type: "application/gzip"),
        "bytes": .integer(json.count), "sha256": .string(PreparedRun.hex(SHA256.hash(data: json))),
    ]))
    return key
}

@Test func aRunFromAnEarlyBuildOpensLikeAnyOther() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), inspection = try recording()
    try await space.prepare()
    let key = try await saveEarly(inspection, on: host)
    let run = try #require(try await space.list().runs.first)
    #expect(run.hasTrack)
    #expect(try await space.file(for: run)?.data == RunDocument(inspection).file)
    try await space.delete(key, for: FakeHost.did)
    #expect(await host.records.isEmpty)
}

@Test(arguments: [nil, "putRecord", "deleteRecord"])
func convertingAnEarlyRunLeavesOneRecordWithAFile(_ lostReply: String?) async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), inspection = try recording()
    try await space.prepare()
    let key = try await saveEarly(inspection, on: host, title: "Morning run"), before = try #require(try await space.list().runs.first)
    #expect(try await space.earlyRuns() == [key])
    var kept: [Data] = []
    if let lostReply {
        await host.configure { $0.loseReply = lostReply }
        await #expect(throws: AtprotoError.unavailable) { try await space.convert(key) { kept.append($0) } }
    }
    try await space.convert(key) { kept.append($0) }
    let json = try inspection.json()
    #expect(!kept.isEmpty && kept.allSatisfy { $0 == json })
    #expect(try await space.earlyRuns().isEmpty)
    #expect(await host.records.count == 1)
    let run = try #require(try await space.list().runs.first)
    #expect(run.key == key && run.activity.title == "Morning run" && run.activity.createdAt == before.activity.createdAt)
    #expect(run.activity.file != nil)
    #expect(try await space.file(for: run)?.data == RunDocument(inspection).file)
}

@Test func anEarlyRunStaysUntilItsRecordingIsKeptAndItsFileIsSaved() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host))
    try await space.prepare()
    let key = try await saveEarly(recording(), on: host), before = await host.records
    await #expect(throws: CocoaError.self) { try await space.convert(key) { _ in throw CocoaError(.fileWriteOutOfSpace) } }
    #expect(await host.records == before)
    await host.configure { $0.corruptUploads = true }
    await #expect(throws: RunSpaceError.damaged) { try await space.convert(key) { _ in } }
    #expect(await host.records == before)
}

private let gpx = Data("""
<gpx><trk><trkseg><trkpt lat="59.9" lon="10.7"><time>2026-12-01T12:00:00Z</time></trkpt><trkpt lat="59.901" lon="10.7"><time>2026-12-01T12:00:30Z</time></trkpt></trkseg></trk></gpx>
""".utf8)

@Test func anotherAppsFileOpensFromTheRingAndFromPublicRecords() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host))
    try await space.prepare()
    func record(_ start: String, _ file: JSONValue) -> JSONValue {
        .object(["$type": .string(ActivityRecord.collection), "sport": .string("run"), "startedAt": .string(start), "createdAt": .string(start),
                 "sources": .array([.object(["service": .string("file"), "file": file])])])
    }
    await host.overwrite(ActivityRecord.collection, "3aaaaaaaaaaa2", record("2026-12-01T12:00:00Z", await host.attach(gpx, type: "application/gpx+xml")))
    let shared = record("2026-12-05T12:00:00Z", await host.attach(gpx, type: "text/xml", isPublic: true))
    await host.configure { $0.publicRecords["3aaaaaaaaaab2"] = shared }
    let runs = RunSpace.merged(try await space.list().runs)
    #expect(runs.map(\.isPublic) == [true, false])
    for run in runs { #expect(try await space.file(for: run)?.format == .gpx) }
}

@Test func publicRecordsThatCannotBeReadDoNotHideThePrivateOnes() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), run = try prepared(recording())
    try await space.prepare()
    try await space.save(run)
    #expect(try await !space.list().missesPublicRuns)
    for status in [401, 500] {
        await host.configure { $0.publicStatus = status }
        let page = try await space.list()
        #expect(page.missesPublicRuns && page.runs.map(\.key) == [run.key])
    }
}

@Test func pagesOfBothListsReachTheEnd() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host))
    try await space.prepare()
    await host.configure { $0.pageSize = 2 }
    for index in 0..<5 {
        let record = JSONValue.object(["sport": .string("run"), "startedAt": .string("2026-11-0\(index + 1)T12:00:00Z"), "createdAt": .string("")])
        await host.overwrite(ActivityRecord.collection, "3aaaaaaaaaaa\(index + 2)", record)
        if index < 3 { await host.configure { $0.publicRecords["3bbbbbbbbbbb\(index + 2)"] = record } }
    }
    var runs: [RunSpace.Run] = [], cursor: RunSpace.Cursor?, pages = 0
    repeat {
        let page = try await space.list(after: cursor)
        runs += page.runs
        cursor = page.cursor
        pages += 1
    } while cursor != nil && pages < 10
    #expect(pages == 3 && runs.count == 8)
}

@Test func aSavedDuplicateIsFoundOnALaterPage() async throws {
    let host = FakeHost(), space = RunSpace(session: try await signedIn(host)), run = try prepared(recording())
    try await space.prepare()
    await host.configure { $0.pageSize = 1 }
    let first = try await space.save(run)
    for _ in 0..<3 {
        await host.overwrite(ActivityRecord.collection, RecordKey.make(), .object(["sport": .string("run"), "startedAt": .string("2020-01-01T12:00:00Z"), "createdAt": .string("")]))
    }
    #expect(try await space.save(prepared(recording())) == first)
}

private func runs(_ records: [(key: String, isPublic: Bool, fields: String)]) throws -> [RunSpace.Run] {
    try records.map { .init(key: $0.key, activity: try JSONDecoder().decode(ActivityRecord.self, from: Data("{\"createdAt\":\"\",\($0.fields)}".utf8)), isPublic: $0.isPublic) }
}

@Test(arguments: [
    // Same key, file or outside ID.
    (#""sport":"run","startedAt":"2026-12-01T12:00:00Z""#, #""sport":"run","startedAt":"2026-12-09T12:00:00Z","sources":[{"service":"x","id":"7"}]"#, "1", true),
    (#""sport":"run","startedAt":"2026-12-01T12:00:00Z","sources":[{"service":"x","id":"7"}]"#, #""sport":"run","startedAt":"2026-12-09T12:00:00Z","sources":[{"service":"x","id":"7"}]"#, "2", true),
    (#""sport":"run","startedAt":"2026-12-01T12:00:00Z","sources":[{"service":"x","id":"7"}]"#, #""sport":"run","startedAt":"2026-12-09T12:00:00Z","sources":[{"service":"y","id":"7"}]"#, "2", false),
    // Two recordings of the same hour, even with different sports.
    (#""sport":"run","startedAt":"2026-12-01T12:00:00Z","elapsedTime":3600"#, #""sport":"walk","startedAt":"2026-12-01T12:01:00Z","elapsedTime":3500"#, "2", true),
    // The format's own examples: a summit push inside a long hike, and a ski day without its lifts.
    (#""sport":"hike","startedAt":"2026-12-01T08:00:00Z","elapsedTime":28800"#, #""sport":"hike","startedAt":"2026-12-01T11:00:00Z","elapsedTime":7200"#, "2", false),
    (#""sport":"ski","startedAt":"2026-12-01T09:00:00Z","elapsedTime":15600,"distance":"46900""#, #""sport":"ski","startedAt":"2026-12-01T09:00:04Z","movingTime":4500,"distance":"29500""#, "2", true),
    // No duration.
    (#""sport":"run","startedAt":"2026-12-01T12:00:00Z","distance":"5000""#, #""sport":"run","startedAt":"2026-12-01T12:00:50Z","distance":"5050","elapsedTime":1500"#, "2", true),
    (#""sport":"run","startedAt":"2026-12-01T12:00:00Z","distance":"5000""#, #""sport":"run","startedAt":"2026-12-01T12:02:00Z","distance":"5000""#, "2", false),
    // Only a date, on the runner's calendar.
    (#""sport":"run","startedAt":"2026-12-02T12:00:00Z","startedAtPrecision":"day","distance":"5000""#, #""sport":"run","startedAt":"2026-12-01T23:30:00Z","utcOffsetMinutes":60,"distance":"5010","elapsedTime":1500"#, "2", true),
    (#""sport":"run","startedAt":"2026-12-02T12:00:00Z","startedAtPrecision":"day""#, #""sport":"run","startedAt":"2026-12-02T12:00:00Z","elapsedTime":1500"#, "2", false),
] as [(String, String, String, Bool)])
func theSameWorkoutIsRecognised(_ first: String, _ second: String, _ secondKey: String, _ isSame: Bool) throws {
    let merged = RunSpace.merged(try runs([("1", true, first), (secondKey, false, second)]))
    #expect(merged.count == (isSame ? 1 : 2))
    if isSame { #expect(!merged[0].isPublic && merged[0].copies.count == 1) }
}

@Test func anUnclearMatchHidesNothing() throws {
    // Two short runs in a row, and one record that could be either.
    let fields = #""sport":"run","startedAt":"2026-12-01T12:00:00Z","distance":"50""#
    #expect(RunSpace.merged(try runs([("1", false, fields), ("2", false, fields), ("3", true, fields)])).count == 3)
}

@Test func encodingsMatchPublishedExamples() throws {
    // Google's polyline documentation, a CID for "hello world", and the TID epoch.
    #expect(ActivityRecord.encodedPolyline([.init(latitude: 38.5, longitude: -120.2), .init(latitude: 40.7, longitude: -120.95),
                                            .init(latitude: 43.252, longitude: -126.453)]) == "_p~iF~ps|U_ulLnnqC_mqNvxq`@")
    let route = [RoutePoint(latitude: 59.91273, longitude: 10.74609), RoutePoint(latitude: -33.5, longitude: -0.00001)]
    var activity = try prepared(recording()).activity
    activity.polyline = ActivityRecord.encodedPolyline(route)
    #expect(activity.route == route)
    activity.polyline = "_p~iF"
    #expect(activity.route.isEmpty)
    #expect(PreparedRun.cid(Data("hello world".utf8)) == "bafkreifzjut3te2nhyekklss27nh3k72ysco7y32koao5eei66wof36n5e")
    #expect(RecordKey.encode(microseconds: 0, clock: 0) == "2222222222222")
    #expect(RecordKey.make(now: .init(timeIntervalSince1970: 1)) < RecordKey.make(now: .init(timeIntervalSince1970: 2)))
}

private func activity(_ fields: String) throws -> ActivityRecord {
    try JSONDecoder().decode(ActivityRecord.self, from: Data("""
    {"$type":"space.for-my.activity","sport":"run","startedAt":"2026-12-01T12:00:00.000Z","createdAt":"2026-12-01T19:00:00.000Z",\(fields)}
    """.utf8))
}

@Test func anotherAppsRunKeepsItsLapsAndElevation() throws {
    // The route and altitude are the format's published examples.
    let run = try activity("""
    "polyline":"_p~iF~ps|U_ulLnnqC_mqNvxq`@","altitude":"qcBEB","elevationGain":"612",
    "laps":[{"startOffsetMs":0,"elapsedTimeMs":300000,"distance":"1000","avgHeartRate":146},{"elapsedTimeMs":15000,"lengths":0}],
    "metrics":{"avgHeartRate":148,"avgCadence":"85","totalWork":790}
    """)
    #expect(run.laps?.map(\.elapsedTimeMs) == [300_000, 15_000])
    #expect(run.laps?.first?.avgHeartRate == 146)
    #expect(run.file == nil && !run.hasSeparateRecording)
    #expect(run.laps?.first?.startOffsetMs == 0)
    #expect(run.metrics?.avgCadence == "85")
    let profile = run.elevationProfile
    #expect(profile.map(\.altitudeMetres) == [1609, 1612, 1610])
    #expect(profile.first?.metresAlong == 0)
    #expect(abs((profile.last?.metresAlong ?? 0) - 788_000) < 5_000)
}

@Test func aRecordsRouteHasItsOwnDistances() throws {
    let route = try activity(#""polyline":"_p~iF~ps|U_ulLnnqC_mqNvxq`@""#).routeSegments
    #expect(route.count == 1 && route[0].points.count == 3 && route[0].metresAlong[0] == 0)
    #expect(abs((route[0].metresAlong.last ?? 0) - 788_000) < 5_000)
    #expect(try activity(#""polyline":"_p~iF~ps|U""#).routeSegments.isEmpty)
    // 97 degrees north doesn't exist.
    #expect(try activity(#""polyline":"_kiqQ~ps|U_ulLnnqC""#).routeSegments.isEmpty)
}

@Test func altitudeThatDoesNotMatchTheRouteIsIgnored() throws {
    #expect(try activity(#""polyline":"_p~iF~ps|U_ulLnnqC","altitude":"qcBEB""#).elevationProfile.isEmpty)
    #expect(try activity(#""altitude":"qcBEB""#).elevationProfile.isEmpty)
}

@Test func anUnreadableOptionalFieldDoesNotHideTheRun() throws {
    let run = try activity(#""title":"Morning loop","distance":5000,"laps":"none","metrics":{"avgHeartRate":"high"},"elapsedTime":1500"#)
    #expect(run.title == "Morning loop")
    #expect(run.elapsedTime == 1500)
    #expect(run.distance == nil && run.laps == nil && run.metrics == nil)
}

@Test func compressedRecordingsAreStandardGzip() throws {
    let plain = Data(String(repeating: "heart rate ", count: 5_000).utf8)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gz")
    defer { try? FileManager.default.removeItem(at: file) }
    try Gzip.compress(plain).write(to: file)
    let gunzip = Process(), output = Pipe()
    gunzip.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
    gunzip.arguments = ["-c", file.path]
    gunzip.standardOutput = output
    try gunzip.run()
    #expect(try output.fileHandleForReading.readToEnd() == plain)
    #expect(try Gzip.decompress(Gzip.compress(plain)) == plain)
    var damaged = try Gzip.compress(plain)
    damaged[damaged.count - 6] ^= 1
    #expect(throws: RunSpaceError.damaged) { try Gzip.decompress(damaged) }
}
