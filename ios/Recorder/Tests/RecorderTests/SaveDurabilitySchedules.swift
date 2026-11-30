import Foundation
import Testing
import RecorderCore
import SQLiteRecordingStore

private struct SaveSchedule: Sendable, CustomStringConvertible {
    enum Placement: String, CaseIterable { case beforeFinish, duringStop }
    enum Ordinary: String, CaseIterable { case none, beforeFinish, duringStop }
    enum Fault: String, CaseIterable { case none, saving, firstDrain, secondDrain, saved }
    let placement: Placement
    let ordinary: Ordinary
    let timer: Bool
    let fault: Fault

    var description: String { "\(placement.rawValue)/\(ordinary.rawValue)/timer=\(timer)/\(fault.rawValue)" }

    static let all: [SaveSchedule] = Placement.allCases.flatMap { placement in
        Ordinary.allCases.flatMap { ordinary in
            [false, true].flatMap { timer in
                Fault.allCases.compactMap { fault in
                    if fault == .saving && (placement != .beforeFinish || timer || ordinary == .duringStop) { return nil }
                    if fault == .firstDrain && ordinary != .none { return nil }
                    if fault == .secondDrain && ordinary == .duringStop { return nil }
                    return SaveSchedule(placement: placement, ordinary: ordinary, timer: timer, fault: fault)
                }
            }
        }
    }
}

@MainActor
private final class SaveGateDriver: CaptureDriver {
    enum Event: Equatable { case stop, drain, finished, failed }
    let deliveries = CaptureDeliveryQueue()
    let events: AsyncStream<Event>
    let announce: AsyncStream<Event>.Continuation
    weak var recorder: Recorder?
    var holdStop = true
    var holdDrain = true
    var onStart: (@MainActor (RunRecord) async throws -> Void)?
    private var stopGate: CheckedContinuation<Void, Never>?
    private var drainGate: CheckedContinuation<Void, Never>?

    init() {
        (events, announce) = AsyncStream.makeStream(of: Event.self)
    }
    func start(run: RunRecord, cursor: Data?) async throws { try await onStart?(run) }
    func stop(at: Date, generation: UUID) async {
        if holdStop {
            await withCheckedContinuation { stopGate = $0; announce.yield(.stop) }
        }
    }
    func drain(generation: UUID) async throws {
        if holdDrain {
            await withCheckedContinuation { drainGate = $0; announce.yield(.drain) }
        }
        try await deliveries.drain(to: recorder!, generation: generation, durably: true)
    }
    func releaseStop() { stopGate?.resume(); stopGate = nil }
    func releaseDrain() { drainGate?.resume(); drainGate = nil }
}

private struct SaveEvidence {
    static let source = CaptureSource.bluetooth(peripheral: UUID(uuidString: "00000000-0000-0000-0000-000000000200")!, name: "HRM 200")
    let locations: [GPSObservation]
    let heartRates: [HRObservation]

    init(_ f: Fixture) {
        f.clock.advance(1)
        let firstGPS = f.gps(id: "save-gps-first")
        let firstHR = HRObservation(id: "save-hr-first", packet: Data([0x10, 143, 0x00, 0x04]), delivered: f.clock.now(), source: Self.source)
        f.clock.advance(2)
        locations = [firstGPS, f.gps(id: "save-gps-second")]
        heartRates = [firstHR, HRObservation(id: "save-hr-second", packet: Data([0x01, 0x2c, 0x01]), delivered: f.clock.now(), source: Self.source)]
    }
    @MainActor func enqueue(_ index: Int, on driver: SaveGateDriver, generation: UUID) {
        driver.deliveries.enqueue(locations: [locations[index]], heartRates: [heartRates[index]],
                                  cursor: index == 1 ? Data([7]) : nil, generation: generation)
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor
struct SaveDurabilitySchedules {
    private func prepare() async throws -> (Fixture, SaveGateDriver, SaveEvidence, UUID) {
        let driver = SaveGateDriver()
        let f = try Fixture(driver: driver)
        driver.recorder = f.recorder
        try await f.recorder.start(heartRate: .source(SaveEvidence.source))
        let generation = await f.generation()
        try await f.recorder.ingest(cursor: Data([1]), generation: generation)
        try await f.recorder.checkpoint()
        return (f, driver, SaveEvidence(f), generation)
    }

    private func assertSaved(_ f: Fixture, _ driver: SaveGateDriver, _ evidence: SaveEvidence, seconds: Double = 3) async throws {
        let visible = await f.recorder.snapshot()
        let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
        try await reopened.open()
        let saved = try #require(await reopened.inspect())
        #expect(visible.run?.state == .saved && saved.run.state == .saved, "SAVE_DURABILITY_STATE: visible Save requires durable saved state")
        #expect(saved.locations.map(\.id) == evidence.locations.map(\.id), "SAVE_DURABILITY_EVIDENCE: saved GPS must equal accepted eligible GPS")
        #expect(saved.heartRates.map(\.id) == evidence.heartRates.map(\.id), "SAVE_DURABILITY_EVIDENCE: saved HR must equal accepted eligible HR")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(saved.locations) == encoder.encode(evidence.locations), "SAVE_DURABILITY_EVIDENCE: original GPS fields survive reopen")
        #expect(try encoder.encode(saved.heartRates) == encoder.encode(evidence.heartRates), "SAVE_DURABILITY_EVIDENCE: original packet bytes and receipt times survive reopen")
        #expect(saved.cursor == Data([7]))
        #expect(saved.run.activeSeconds == seconds)
        #expect(saved.run.endedAt == saved.run.startedAt + seconds)
        #expect(saved.run.intervals.last?.end == saved.run.endedAt)
        #expect(driver.deliveries.queuedObservationCount == 0)
    }

    private func install(_ fault: SaveSchedule.Fault, in f: Fixture) throws {
        let predicate: String
        switch fault {
        case .none: return
        case .saving, .saved:
            predicate = "BEFORE UPDATE ON runs WHEN NEW.state='\(fault.rawValue)'"
        case .firstDrain:
            predicate = "BEFORE INSERT ON gps WHEN NEW.id='save-gps-first'"
        case .secondDrain:
            predicate = "BEFORE INSERT ON gps WHEN NEW.id='save-gps-second'"
        }
        try f.sql("CREATE TRIGGER fail_save_schedule \(predicate) BEGIN SELECT RAISE(ABORT,'injected save schedule failure'); END;")
    }

    @Test(arguments: SaveSchedule.all)
    private func generatedSchedules(_ schedule: SaveSchedule) async throws {
        let (f, driver, evidence, generation) = try await prepare()
        defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        var events = driver.events.makeAsyncIterator()
        evidence.enqueue(0, on: driver, generation: generation)
        if schedule.ordinary == .beforeFinish {
            try await driver.deliveries.drain(to: f.recorder, generation: generation)
        }
        if schedule.placement == .beforeFinish { evidence.enqueue(1, on: driver, generation: generation) }
        if schedule.fault == .saving { try install(.saving, in: f) }
        let finishing = Task {
            do { try await f.recorder.finish(); driver.announce.yield(.finished); return true }
            catch { driver.announce.yield(.failed); return false }
        }
        let first = await events.next()
        if schedule.fault == .saving {
            try #require(first == .failed)
            #expect(await finishing.value == false)
            let failed = try #require(await f.recorder.inspect())
            #expect(await f.recorder.snapshot().run?.state == .recording)
            #expect(failed.run.state == .recording && failed.locations.isEmpty && failed.heartRates.isEmpty)
            #expect(failed.cursor == Data([1]))
            try f.sql("DROP TRIGGER fail_save_schedule;")
            driver.holdStop = false; driver.holdDrain = false
            f.clock.advance(100)
            try await f.recorder.retry()
            try await f.recorder.finish()
            try await assertSaved(f, driver, evidence, seconds: 103)
            return
        }
        try #require(first == .stop, "Finish must expose the stop boundary before completing")
        let saving = try #require(await f.recorder.inspect())
        #expect(saving.run.state == .saving && saving.run.activeSeconds == 3)
        #expect(saving.run.endedAt == saving.run.startedAt + 3)
        #expect(await f.recorder.snapshot().run?.state == .saving)
        await #expect(throws: RecorderError.invalidState) { try await f.recorder.start(heartRate: .gpsOnly) }
        await #expect(throws: RecorderError.invalidState) { try await f.recorder.resume() }
        await #expect(throws: RecorderError.invalidState) { try await f.recorder.finish() }
        await #expect(throws: RecorderError.invalidState) { try await f.recorder.retry() }
        if schedule.placement == .duringStop { evidence.enqueue(1, on: driver, generation: generation) }
        if schedule.ordinary == .duringStop {
            try await driver.deliveries.drain(to: f.recorder, generation: generation)
        }
        if schedule.timer { try await f.recorder.checkpoint() }
        try install(schedule.fault, in: f)
        driver.releaseStop()
        try #require(await events.next() == .drain, "Finish must await its durable drain before reporting saved")
        #expect(await f.recorder.snapshot().run?.state == .saving)
        f.clock.advance(100)
        driver.releaseDrain()
        let succeeded = await finishing.value
        if schedule.fault == .none {
            #expect(succeeded)
        } else {
            #expect(!succeeded)
            let failed = try #require(await f.recorder.inspect())
            #expect(await f.recorder.snapshot().run?.state == .saving, "SAVE_DURABILITY_STATE: a failed saved commit must not publish saved")
            #expect(failed.run.state == .saving && failed.run.endedAt == saving.run.endedAt)
            if schedule.fault == .firstDrain {
                #expect(failed.locations.isEmpty && failed.heartRates.isEmpty && failed.cursor == Data([1]))
                #expect(driver.deliveries.queuedObservationCount == 4)
            } else if schedule.fault == .secondDrain {
                #expect(failed.locations.map(\.id) == [evidence.locations[0].id])
                #expect(failed.heartRates.map(\.id) == [evidence.heartRates[0].id])
                #expect(failed.cursor == Data([1]))
                #expect(driver.deliveries.queuedObservationCount == 2)
            }
            try f.sql("DROP TRIGGER fail_save_schedule;")
            driver.holdStop = false; driver.holdDrain = false
            try await f.recorder.retry()
        }
        try await assertSaved(f, driver, evidence)
    }

    @Test func queuedEvidenceBeforeFinish() async throws {
        let (f, driver, evidence, generation) = try await prepare()
        defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        driver.holdStop = false; driver.holdDrain = false
        evidence.enqueue(0, on: driver, generation: generation)
        evidence.enqueue(1, on: driver, generation: generation)
        try await f.recorder.finish()
        try await assertSaved(f, driver, evidence)
    }

    @Test func savedStateRequiresCommit() async throws {
        let (f, driver, evidence, generation) = try await prepare()
        defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        driver.holdStop = false; driver.holdDrain = false
        evidence.enqueue(0, on: driver, generation: generation)
        evidence.enqueue(1, on: driver, generation: generation)
        try install(.saved, in: f)
        await #expect(throws: (any Error).self) { try await f.recorder.finish() }
        let stored = try #require(await f.recorder.inspect())
        #expect(await f.recorder.snapshot().run?.state == .saving, "SAVE_DURABILITY_STATE: failed final commit must not publish saved")
        #expect(stored.run.state == .saving)
        try f.sql("DROP TRIGGER fail_save_schedule;")
        f.clock.advance(100)
        try await f.recorder.retry()
        try await assertSaved(f, driver, evidence)
    }

    @Test func reviewSurvivesReopenAndRequiresAnExplicitSave() async throws {
        let (f, driver, evidence, generation) = try await prepare()
        defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        driver.holdStop = false
        driver.holdDrain = false
        evidence.enqueue(0, on: driver, generation: generation)
        evidence.enqueue(1, on: driver, generation: generation)
        try install(.firstDrain, in: f)
        await #expect(throws: (any Error).self) { try await f.recorder.prepareReview() }
        #expect(await f.recorder.snapshot().run?.state == .finishing)
        #expect(try await f.recorder.savedRuns().isEmpty)
        try f.sql("DROP TRIGGER fail_save_schedule;")
        f.clock.advance(100)
        try await f.recorder.retry()
        #expect(await f.recorder.snapshot().run?.state == .reviewing)
        #expect(try await f.recorder.savedRuns().isEmpty)
        #expect(driver.deliveries.queuedObservationCount == 0)

        let reopened = Recorder(store: try SQLiteStore(url: f.url), clock: f.clock)
        try await reopened.open()
        let review = try #require(await reopened.inspect())
        #expect(review.run.state == .reviewing)
        #expect(review.run.endedAt == review.run.startedAt + 3)
        #expect(review.locations.map(\.id) == evidence.locations.map(\.id))
        #expect(review.heartRates.map(\.packet) == evidence.heartRates.map(\.packet))
        try install(.saved, in: f)
        await #expect(throws: (any Error).self) { try await reopened.finish() }
        #expect(await reopened.snapshot().run?.state == .reviewing)
        #expect(try await reopened.savedRuns().isEmpty)
        try f.sql("DROP TRIGGER fail_save_schedule;")
        try await reopened.finish()
        let saved = try #require(await reopened.inspect())
        #expect(saved.run.state == .saved)
        #expect(saved.run.endedAt == review.run.endedAt)
        #expect(saved.locations.map(\.id) == review.locations.map(\.id))
        #expect(saved.heartRates.map(\.packet) == review.heartRates.map(\.packet))
    }

    @Test func discardFromReviewNeverAppearsInSavedRuns() async throws {
        let (f, driver, evidence, generation) = try await prepare()
        defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        driver.holdStop = false
        driver.holdDrain = false
        evidence.enqueue(0, on: driver, generation: generation)
        try await f.recorder.prepareReview()
        try await f.recorder.discard()
        #expect(await f.recorder.snapshot().run?.state == .discarded)
        #expect(try await f.recorder.savedRuns().isEmpty)
        await #expect(throws: RecorderError.invalidState) { try await f.recorder.finish() }
        try await f.recorder.start(heartRate: .gpsOnly)
        #expect(await f.recorder.snapshot().run?.state == .recording)
    }

    @Test func resumeReviewKeepsEvidenceAndExcludesTimeSpentInReview() async throws {
        let (f, driver, evidence, generation) = try await prepare()
        defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        driver.holdStop = false
        driver.holdDrain = false
        evidence.enqueue(0, on: driver, generation: generation)
        try await f.recorder.prepareReview()
        let review = try #require(await f.recorder.inspect())
        f.clock.advance(60)
        try f.sql("CREATE TRIGGER fail_resume BEFORE UPDATE ON runs WHEN NEW.state='recording' BEGIN SELECT RAISE(ABORT,'injected resume failure'); END;")
        let earlyFix = f.gps(id: "before-resume-commit")
        driver.onStart = { [weak recorder = f.recorder] run in
            try await recorder?.ingest(locations: [earlyFix], generation: run.generation)
        }
        await #expect(throws: (any Error).self) { try await f.recorder.resume() }
        let failedResume = try #require(await f.recorder.inspect())
        #expect(failedResume.run.state == .reviewing)
        #expect(failedResume.run.endedAt == review.run.endedAt)
        #expect(failedResume.locations.map(\.id) == review.locations.map(\.id))
        try f.sql("DROP TRIGGER fail_resume;")
        try await f.recorder.resume()
        let resumed = try #require(await f.recorder.snapshot().run)
        #expect(resumed.id == review.run.id)
        #expect(resumed.generation != generation)
        #expect(resumed.heartRate == review.run.heartRate)
        f.clock.advance(2)
        let newFix = f.gps(id: "after-resume")
        driver.deliveries.enqueue(locations: [newFix], generation: resumed.generation)
        try await f.recorder.prepareReview()
        try await f.recorder.finish()
        let saved = try #require(await f.recorder.inspect())
        #expect(saved.run.activeSeconds == 5)
        #expect(saved.run.intervals.count == 2)
        #expect(saved.locations.map(\.id) == [evidence.locations[0].id, newFix.id])
        #expect(saved.heartRates.map(\.packet) == [evidence.heartRates[0].packet])
    }

    @Test func ordinaryAndDurableTasksOverlap() async throws {
        let (f, driver, evidence, generation) = try await prepare()
        defer { try? FileManager.default.removeItem(at: f.url.deletingLastPathComponent()) }
        var events = driver.events.makeAsyncIterator()
        evidence.enqueue(0, on: driver, generation: generation)
        let finishing = Task {
            do { try await f.recorder.finish(); driver.announce.yield(.finished); return true }
            catch { driver.announce.yield(.failed); return false }
        }
        try #require(await events.next() == .stop)
        evidence.enqueue(1, on: driver, generation: generation)
        driver.releaseStop()
        try #require(await events.next() == .drain)
        let ordinary = Task { try await driver.deliveries.drain(to: f.recorder, generation: generation) }
        driver.releaseDrain()
        try await f.recorder.checkpoint()
        try await ordinary.value
        #expect(await finishing.value)
        try await assertSaved(f, driver, evidence)
    }
}
