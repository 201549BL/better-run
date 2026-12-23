import Foundation
import Testing
@testable import RecorderCore
@testable import Atproto
@testable import RunSpace

private func recording(_ name: String = "bluetooth-r10") throws -> RecordingInspection {
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RunSyncTests/Fixtures")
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
    func save(_ run: Prepared) async throws { try await save(run.run, file: run.file, for: FakeHost.did) }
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
    #expect(try await space.recording(run.key) == inspection.json())
    try await space.delete(run.key)
    #expect(await host.records.isEmpty)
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
    #expect(await host.records.count == 2)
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
    let other = try prepared(recording("bluetooth-r11"), key: run.key)
    await #expect(throws: RunSpaceError.conflict) { try await space.save(other) }
    #expect(try await space.recording(run.key) == recording().json())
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
    #expect(try await space.recording("3aaaaaaaaaaa2") == nil)
}

@Test func theActivityMatchesTheSharedFormat() throws {
    let inspection = try recording()
    let run = try prepared(inspection)
    guard case .object(let fields) = try JSONValue(encoding: run.activity) else { Issue.record("Not an object"); return }
    #expect(fields["$type"] == .string("space.for-my.activity"))
    #expect(fields["sources"] == .array([.object(["service": .string("better_run"), "originalFileSha256": .string(run.run.recordingSHA256)])]))
    #expect(run.activity.startedAt.hasSuffix("Z"))
    #expect(run.activity.elapsedTime == Int(inspection.run.endedAt!.timeIntervalSince(inspection.run.startedAt).rounded()))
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
