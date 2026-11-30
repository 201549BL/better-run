import Foundation
import Testing
import RecorderCore
import SQLiteRecordingStore
@testable import RunSync

private actor SaveProtocolTransport: BackendTransport {
    enum Mode { case loseUploadResponse, wrongReceipt, competingUpload }
    let mode: Mode
    private var uploads = 0
    private var declarations: [Data] = []
    private var storedDigest: String?

    init(_ mode: Mode) { self.mode = mode }

    var counts: (uploads: Int, declarations: Int) { (uploads, declarations.count) }
    var retriesAreIdentical: Bool { declarations.dropFirst().allSatisfy { $0 == declarations.first } }

    func send(_ request: URLRequest, upload: URL?, download: URL?, maximumResponseBytes: Int) async throws -> HTTPResult {
        let path = try #require(request.url?.path)
        let runID = String(path.split(separator: "/")[2])
        if let upload {
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
            uploads += 1
            storedDigest = digest(try Data(contentsOf: upload))
            switch mode {
            case .loseUploadResponse: throw URLError(.networkConnectionLost)
            case .competingUpload: return HTTPResult(status: 412, headers: [:], body: Data())
            case .wrongReceipt:
                return try response(BackendReceipt(status: "saved", runId: runID, recordingSha256: String(repeating: "0", count: 64), savedAt: 1), status: 201)
            }
        }
        let body = try #require(request.httpBody)
        declarations.append(body)
        let declaration = try JSONDecoder().decode(BackendDeclaration.self, from: body)
        if let storedDigest {
            #expect(storedDigest == declaration.recordingSha256)
            return try response(BackendReceipt(status: "saved", runId: runID, recordingSha256: storedDigest, savedAt: 1), status: 200)
        }
        return try response(["status": "upload_required"], status: 202)
    }

    private func response(_ value: some Encodable, status: Int) throws -> HTTPResult {
        HTTPResult(status: status, headers: [:], body: try JSONEncoder().encode(value))
    }
}

@Test func backendRecoversLostUploadReceiptWithoutResendingAndRetiresCaptureOnlyAfterConfirmation() async throws {
    let fixture = try SyncFixture()
    defer { fixture.remove() }
    let inspection = try await fixture.saved()
    let directory = fixture.directory.appendingPathComponent("pending")
    let session = BackendSession(accountID: testAccountID, token: "session", expiresAt: .greatestFiniteMagnitude)
    let transport = SaveProtocolTransport(.loseUploadResponse)
    let client = try BackendClient(origin: testEndpoint, transport: transport)
    let queue = try BackendQueue(directory: directory, recorder: fixture.recorder)
    try await queue.associate(inspection.run, owner: BackendOwner(origin: client.origin, accountID: session.accountID))
    try await queue.seal(inspection.run.id)
    await #expect(throws: URLError.self) { try await queue.upload(inspection.run.id, with: client, session: session) }
    #expect(try await fixture.recorder.savedRuns().count == 1)

    let reopened = try BackendQueue(directory: directory, recorder: fixture.recorder)
    try await reopened.upload(inspection.run.id, with: client, session: session)
    #expect(try await reopened.items().first?.isConfirmed == true)
    #expect(await transport.counts == (1, 2))
    #expect(await transport.retriesAreIdentical)
    #expect(try await reopened.reclaim(inspection.run.id))
    #expect(try await reopened.items().isEmpty)
    #expect(try await fixture.recorder.savedRuns().isEmpty)
}

@Test func backendWrongReceiptAndOtherAccountCannotClearPendingRecording() async throws {
    let fixture = try SyncFixture()
    defer { fixture.remove() }
    let inspection = try await fixture.saved()
    let queue = try BackendQueue(directory: fixture.directory.appendingPathComponent("pending"), recorder: fixture.recorder)
    let owner = BackendOwner(origin: testEndpoint, accountID: testAccountID)
    try await queue.associate(inspection.run, owner: owner)
    try await queue.seal(inspection.run.id)
    let transport = SaveProtocolTransport(.wrongReceipt)
    let client = try BackendClient(origin: testEndpoint, transport: transport)
    let other = BackendSession(accountID: UUID().uuidString, token: "another", expiresAt: .greatestFiniteMagnitude)
    try await queue.upload(inspection.run.id, with: client, session: other)
    #expect(await transport.counts == (0, 0))
    let session = BackendSession(accountID: owner.accountID, token: "session", expiresAt: .greatestFiniteMagnitude)
    await #expect(throws: BackendIssue.integrity) { try await queue.upload(inspection.run.id, with: client, session: session) }
    #expect(try await queue.items().first?.awaitingUpload == true)
    #expect(try await queue.reclaim(inspection.run.id) == false)
    #expect(try await fixture.recorder.savedRuns().count == 1)
}

@Test func backendSealsAnInterruptedRunAfterResumeUnderTheOriginalOwner() async throws {
    let fixture = try SyncFixture()
    defer { fixture.remove() }
    try await fixture.recorder.open()
    try await fixture.recorder.start(heartRate: .gpsOnly)
    fixture.clock.advance(10)
    try await fixture.recorder.checkpoint()
    let started = try #require(await fixture.recorder.snapshot().run)
    let owner = BackendOwner(origin: testEndpoint, accountID: testAccountID)
    let directory = fixture.directory.appendingPathComponent("pending")
    let queue = try BackendQueue(directory: directory, recorder: fixture.recorder)
    try await queue.associate(started, owner: owner)

    let store = try SQLiteStore(url: fixture.directory.appendingPathComponent("recordings.sqlite"))
    let recorder = Recorder(store: store, clock: fixture.clock)
    try await recorder.open()
    try await recorder.resume()
    fixture.clock.advance(10)
    try await recorder.finish()
    let resumed = try #require(await recorder.snapshot().run)
    #expect(resumed.id == started.id)
    #expect(resumed.generation != started.generation)
    let reopened = try BackendQueue(directory: directory, recorder: recorder)
    try await reopened.seal(resumed.id)
    let pending = try #require(await reopened.items().first)
    #expect(pending.owner == owner)
    #expect(pending.generation == resumed.generation)
    #expect(pending.awaitingUpload)
}

@Test func backendDeletionPurgesOnlyTheMatchingAccountAndOrigin() async throws {
    let fixture = try SyncFixture()
    defer { fixture.remove() }
    let first = try await fixture.saved()
    let second = try await fixture.saved()
    let queue = try BackendQueue(directory: fixture.directory.appendingPathComponent("pending"), recorder: fixture.recorder)
    let owner = BackendOwner(origin: testEndpoint, accountID: testAccountID)
    let other = BackendOwner(origin: URL(string: "https://other.example")!, accountID: testAccountID)
    try await queue.associate(first.run, owner: owner)
    try await queue.associate(second.run, owner: other)
    try await queue.seal(first.run.id)
    try await queue.seal(second.run.id)
    try await queue.markDeleted(owner)
    #expect(try await queue.reclaimDeleted(first.run.id))
    #expect(try await queue.reclaimDeleted(second.run.id) == false)
    #expect(try await fixture.recorder.savedRuns().map(\.id) == [second.run.id])
    #expect(try await queue.items().first?.owner == other)
}

@Test func backendHandlesUploadRaceByRepeatingTheSmallDeclaration() async throws {
    let fixture = try SyncFixture()
    defer { fixture.remove() }
    let inspection = try await fixture.saved()
    let queue = try BackendQueue(directory: fixture.directory.appendingPathComponent("pending"), recorder: fixture.recorder)
    let session = BackendSession(accountID: testAccountID, token: "session", expiresAt: .greatestFiniteMagnitude)
    let owner = BackendOwner(origin: testEndpoint, accountID: session.accountID)
    try await queue.associate(inspection.run, owner: owner)
    try await queue.seal(inspection.run.id)
    let transport = SaveProtocolTransport(.competingUpload)
    let client = try BackendClient(origin: testEndpoint, transport: transport)
    #expect(try await queue.upload(inspection.run.id, with: client, session: session))
    #expect(await transport.counts == (1, 2))
    #expect(await transport.retriesAreIdentical)
}
