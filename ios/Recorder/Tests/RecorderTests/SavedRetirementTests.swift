import Foundation
import Testing
import RecorderCore
import SQLiteRecordingStore

@Test func onlyMatchingUploadedRevisionRetiresCapture() async throws {
    let fixture = try Fixture()
    try await fixture.recorder.start(heartRate: .gpsOnly)
    let generation = await fixture.generation()
    try await fixture.recorder.ingest(locations: [fixture.gps()], generation: generation)
    try await fixture.recorder.finish()
    let saved = try #require(await fixture.recorder.inspect()?.run)
    #expect(try await fixture.recorder.retireSaved(saved.id, generation: generation, revision: saved.revision - 1) == false)
    #expect(try await fixture.recorder.inspect(saved.id).locations.count == 1)

    #expect(try await fixture.recorder.retireSaved(saved.id, generation: generation, revision: saved.revision))
    #expect(await fixture.recorder.snapshot().run == nil)
    await #expect(throws: RecorderError.staleCallback) {
        try await fixture.recorder.ingest(locations: [fixture.gps()], generation: generation)
    }

    let reopened = Recorder(store: try SQLiteStore(url: fixture.url))
    try await reopened.open()
    #expect(try await reopened.savedRuns().isEmpty)
    #expect(try await reopened.retireSaved(saved.id, generation: generation, revision: saved.revision))
}

@Test func diagnosticsAfterSaveLeaveTheUploadedRevisionRetirable() async throws {
    let fixture = try Fixture()
    try await fixture.recorder.start(heartRate: .gpsOnly)
    let generation = await fixture.generation()
    try await fixture.recorder.ingest(locations: [fixture.gps()], generation: generation)
    try await fixture.recorder.finish()
    let sealed = try #require(await fixture.recorder.inspect()?.run)

    await fixture.recorder.recordEvent(kind: "battery", detail: "level=0.41")
    await fixture.recorder.recordEvent(kind: "healthKitFinalized", detail: "workout", generation: generation)
    try await fixture.recorder.checkpoint()

    #expect(try await fixture.recorder.inspect(sealed.id).run.revision == sealed.revision)
    #expect(try await fixture.recorder.retireSaved(sealed.id, generation: generation, revision: sealed.revision))
}

@Test func diagnosticsAfterDiscardStayOutOfTheNextRun() async throws {
    let fixture = try Fixture()
    try await fixture.recorder.start(heartRate: .gpsOnly)
    try await fixture.recorder.prepareReview()
    try await fixture.recorder.discard()

    await fixture.recorder.recordEvent(kind: "battery", detail: "level=0.41")
    try await fixture.recorder.start(heartRate: .gpsOnly)

    let next = try #require(await fixture.recorder.inspect())
    #expect(!next.events.contains { $0.kind == "battery" })
}
