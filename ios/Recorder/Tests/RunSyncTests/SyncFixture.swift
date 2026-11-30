import Foundation
import os
import Testing
import RecorderCore
import SQLiteRecordingStore
@testable import RunSync

let testEndpoint = URL(string: "https://sync.example")!
let testAccountID = "00000000-0000-4000-8000-000000000002"

final class SyncClock: RecordingClock, Sendable {
    private let value = OSAllocatedUnfairLock(initialState: TimeMark(utc: Date(timeIntervalSince1970: 1_700_000_000.25), uptime: 10, epoch: UUID()))
    func now() -> TimeMark { value.withLock { $0 } }
    func advance(_ seconds: Double) { value.withLock { $0.utc += seconds; $0.uptime += seconds } }
}

struct SyncFixture {
    let directory: URL
    let recorder: Recorder
    let clock: SyncClock

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("run-sync-test-" + UUID().uuidString)
        clock = SyncClock()
        recorder = Recorder(store: try SQLiteStore(url: directory.appendingPathComponent("recordings.sqlite")), clock: clock)
    }
    func saved() async throws -> RecordingInspection {
        try await recorder.open()
        try await recorder.start(heartRate: .gpsOnly)
        clock.advance(20)
        try await recorder.finish()
        return try #require(await recorder.inspect())
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}
