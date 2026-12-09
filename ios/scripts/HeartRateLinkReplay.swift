import Foundation
import RecorderCore
import SQLiteRecordingStore

final class ReplayClock: RecordingClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value = TimeMark(utc: Date(timeIntervalSince1970: 1_800_000_000.125), uptime: 100, epoch: UUID())
    func now() -> TimeMark { lock.withLock { value } }
    func advance(_ seconds: Double) { lock.withLock { value.utc += seconds; value.uptime += seconds } }
}

@MainActor
final class ReplayDriver: CaptureDriver {
    let link: HeartRateLink
    let queue = CaptureDeliveryQueue()
    var recorder: Recorder?
    init(clock: ReplayClock) {
        link = HeartRateLink(clock: clock, nativeEnabled: false)
        link.onPacket = { [weak self] envelope in
            guard let self, let generation = envelope.generation else { return }
            self.queue.enqueue(heartRates: [envelope.observation], generation: generation)
        }
    }
    func start(run: RunRecord, cursor: Data?) async throws {
        link.setIntent(.record(run.heartRate.source!, generation: run.generation))
    }
    func stop(at: Date, generation: UUID) async { link.setIntent(.off) }
    func drain(generation: UUID) async throws { try await queue.drain(to: recorder!, generation: generation, durably: true) }
}

@main
struct HeartRateLinkReplay {
    @MainActor static func main() async throws {
        let clock = ReplayClock()
        let driver = ReplayDriver(clock: clock)
        let link = driver.link
        let source = CaptureSource.bluetooth(peripheral: UUID(), name: "Selected HRM 200")
        let other = CaptureSource.bluetooth(peripheral: UUID(), name: "Other belt")
        try checkBeltPreference(clock: clock, source: source, replacement: other)
        func packet(_ context: HeartRateAttemptContext, id: String, bytes: [UInt8] = [0, 143], source override: CaptureSource? = nil, generation: UUID? = nil) -> HeartRateEnvelope {
            HeartRateEnvelope(id: id, packet: Data(bytes), source: override ?? source, received: clock.now(),
                              generation: generation ?? context.intent.generation, attempt: context.id)
        }
        func reconnectedContext() async throws -> HeartRateAttemptContext {
            let deadline = ContinuousClock.now + .seconds(10)
            while link.currentContext == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            guard let context = link.currentContext else { preconditionFailure("Reconnect must start a new attempt after its delay.") }
            return context
        }

        link.setIntent(.browse)
        let browse = link.currentContext!
        link.receive(.candidate(.init(source: source, discovery: "Replay discovery")), context: browse)
        link.receive(.candidate(.init(source: other, discovery: "Replay discovery")), context: browse)
        precondition(link.snapshot.candidates.count == 2, "Discovery must keep peers distinct.")
        precondition(link.intent == .browse && link.snapshot.source == nil, "Discovery alone must leave the belt unselected.")
        precondition(!link.previewIsFresh(source: source), "A discovered belt still needs to be selected and deliver a valid reading.")
        link.setIntent(.preview(source))
        let preview = link.currentContext!
        link.receive(.phase(.listening), context: preview)
        link.receive(.packet(packet(preview, id: "preview")), context: preview)
        precondition(link.previewIsFresh(source: source), "The selected valid preview must be usable.")
        precondition(driver.queue.queuedObservationCount == 0, "Preview packets must never enter recording delivery.")
        clock.advance(11)
        precondition(!link.previewIsFresh(source: source), "Stale preview must not authorize a new selection.")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("replay.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let recorder = Recorder(store: try SQLiteStore(url: url), driver: driver, clock: clock)
        driver.recorder = recorder
        try await recorder.start(heartRate: .source(source))
        let recording = link.currentContext!
        link.receive(.phase(.listening), context: recording)
        link.receive(.packet(packet(preview, id: "stale-preview")), context: preview)
        link.receive(.packet(packet(recording, id: "wrong-peer", source: other)), context: recording)
        link.receive(.packet(packet(recording, id: "wrong-generation", generation: UUID())), context: recording)
        let wrongAttempt = HeartRateEnvelope(id: "wrong-attempt", packet: Data([0, 80]), source: source, received: clock.now(), generation: recording.intent.generation, attempt: UUID())
        link.receive(.packet(wrongAttempt), context: recording)
        precondition(driver.queue.queuedObservationCount == 0, "Obsolete identity must be rejected before delivery.")
        let first = packet(recording, id: "record-1")
        let second = packet(recording, id: "record-2")
        link.receive(.packet(first), context: recording)
        link.receive(.packet(second), context: recording)
        precondition(driver.queue.queuedObservationCount == 2, "Equal notifications must enqueue synchronously with separate IDs.")
        link.receive(.packet(packet(recording, id: "contact-lost", bytes: [4, 143])), context: recording)
        precondition(link.snapshot.latest?.bpm == nil, "Invalid contact must clear live BPM immediately.")
        precondition(link.snapshot.packetCount == 3 && link.snapshot.usableReadingCount == 2, "Packets and usable readings must remain distinct.")

        clock.advance(2); try await recorder.pause()
        let pausedGeneration = await recorder.snapshot().run!.generation
        precondition(pausedGeneration == recording.intent.generation && link.currentContext == recording, "Pause must keep native capture and generation.")
        link.receive(.unavailable("Replay disconnect", reconnect: true), context: recording)
        precondition(link.snapshot.latest == nil && link.currentContext == nil, "Disconnect must clear BPM and fence the old attempt.")
        link.receive(.packet(packet(recording, id: "after-disconnect")), context: recording)
        let reconnect = try await reconnectedContext()
        precondition(reconnect.id != recording.id && reconnect.intent == recording.intent, "Reconnect must use a new attempt for the same peer and generation.")
        link.receive(.phase(.listening), context: reconnect)
        link.receive(.packet(packet(reconnect, id: "paused-packet")), context: reconnect)
        link.receive(.unavailable("Replay radio off", reconnect: false), context: reconnect)
        precondition(link.snapshot.latest == nil, "Radio loss must clear live BPM.")
        link.receive(.packet(packet(reconnect, id: "radio-off-packet")), context: reconnect)
        link.receive(.restart, context: reconnect)
        let radioReturn = link.currentContext!
        precondition(radioReturn.id != reconnect.id && radioReturn.intent == reconnect.intent, "Radio return must renew the native context.")
        link.receive(.packet(packet(reconnect, id: "stale-radio")), context: reconnect)
        link.receive(.phase(.listening), context: radioReturn)
        link.receive(.packet(packet(radioReturn, id: "returned-packet", bytes: [1])), context: radioReturn)
        try await recorder.resume()
        clock.advance(1)
        try await recorder.finish()
        precondition(link.intent == .off && driver.queue.queuedObservationCount == 0, "Finish must fence the link and durably drain all accepted packets.")
        precondition(link.snapshot.packetCount == 5 && link.snapshot.usableReadingCount == 3, "Finish must retain the packet and usable-reading counters for inspection.")
        link.receive(.packet(packet(radioReturn, id: "after-stop")), context: radioReturn)
        let reopened = Recorder(store: try SQLiteStore(url: url), clock: clock)
        try await reopened.open()
        let saved = try await reopened.inspect()!
        precondition(saved.run.state == .saved, "Reopen must preserve the saved recording.")
        precondition(Set(saved.heartRates.map(\.id)) == ["record-1", "record-2", "contact-lost", "paused-packet", "returned-packet"], "Only accepted notification IDs may reach SQLite.")
        precondition(saved.heartRates.first(where: { $0.id == "record-1" })?.delivered == first.received, "Delivery retries must preserve callback receipt time.")
        precondition(saved.heartRates.first(where: { $0.id == "returned-packet" })?.packet == Data([1]), "Malformed packets must survive persistence exactly.")

        link.setIntent(.record(source, generation: UUID()))
        let pending = link.currentContext!
        link.receive(.unavailable("Reconnect pending", reconnect: true), context: pending)
        link.setIntent(.off)
        try await Task.sleep(for: .seconds(3))
        precondition(link.currentContext == nil && link.intent == .off, "Stopping must cancel pending reconnects.")

        clock.advance(1)
        try await recorder.start(heartRate: .source(source))
        let interruptedContext = link.currentContext!
        clock.advance(2); try await recorder.checkpoint()
        link.setIntent(.off)
        clock.advance(100)
        let recoveryDriver = ReplayDriver(clock: clock)
        let recovery = Recorder(store: try SQLiteStore(url: url), driver: recoveryDriver, clock: clock)
        recoveryDriver.recorder = recovery
        try await recovery.open()
        let interrupted = await recovery.snapshot()
        precondition(interrupted.run?.state == .interrupted, "Process loss must require explicit recovery.")
        try await recovery.resume()
        let recoveredContext = recoveryDriver.link.currentContext!
        precondition(recoveredContext.intent.source == source && recoveredContext.intent.generation != interruptedContext.intent.generation, "Explicit resume must preserve the peer and create a new generation.")
        recoveryDriver.link.receive(.packet(packet(interruptedContext, id: "previous-process")), context: interruptedContext)
        recoveryDriver.link.receive(.unavailable("Belt absent during recovery", reconnect: false), context: recoveredContext)
        clock.advance(1)
        let gps = GPSObservation(id: "gps-without-belt", observedAt: clock.now().utc, delivered: clock.now(), latitude: 59, longitude: 10, horizontalAccuracy: 5)
        try await recovery.ingest(locations: [gps], generation: recoveredContext.intent.generation!)
        try await recovery.finish()
        let recovered = try await recovery.inspect()!
        precondition(recovered.locations.map(\.id) == [gps.id] && recovered.heartRates.isEmpty, "An absent belt must not prevent GPS recovery or import an old notification.")
        precondition(recovered.run.activeSeconds == 3 && recovered.run.intervals.count == 2, "Recovery must keep the interruption as a gap.")
        print("PASS: production HeartRateLink replay preserves remembered-belt selection with a fresh preview, preview isolation, peer/generation/attempt fences, synchronous delivery, invalid-contact clearing, same-peer reconnect, radio renewal, pause, stop/drain, SQLite reopen, and explicit GPS recovery with an absent belt.")
        print("This replay does not exercise CoreBluetooth object callbacks, radio hardware, or locked delivery.")
    }

    @MainActor private static func checkBeltPreference(clock: ReplayClock, source: CaptureSource, replacement: CaptureSource) throws {
        let suiteName = "HeartRateLinkReplay.\(UUID())"
        let preferences = UserDefaults(suiteName: suiteName)!
        defer { preferences.removePersistentDomain(forName: suiteName) }
        let original = HeartRateLink(clock: clock, nativeEnabled: false, preferences: preferences)
        try original.selectForPreview(source)
        let originalContext = original.currentContext!
        let oldPacket = HeartRateEnvelope(id: "old-preview", packet: Data([0, 143]), source: source,
                                          received: clock.now(), generation: nil, attempt: originalContext.id)
        original.receive(.phase(.listening), context: originalContext)
        original.receive(.packet(oldPacket), context: originalContext)
        precondition(original.previewIsFresh(source: source), "A live packet authorizes use of the selected belt.")

        original.setIntent(.off)
        original.restorePreview()
        precondition(original.intent == .preview(source), "Returning to Record must preview the previously selected belt.")
        let restoredContext = original.currentContext!
        original.receive(.phase(.listening), context: restoredContext)
        original.receive(.packet(oldPacket), context: originalContext)
        precondition(!original.previewIsFresh(source: source), "Restoring a belt must wait for a fresh packet from the new attempt.")
        let newPacket = HeartRateEnvelope(id: "restored-preview", packet: Data([0, 144]), source: source,
                                          received: clock.now(), generation: nil, attempt: restoredContext.id)
        original.receive(.packet(newPacket), context: restoredContext)
        precondition(original.previewIsFresh(source: source), "A new reading must authorize recording from the remembered belt.")

        let reopened = HeartRateLink(clock: clock, nativeEnabled: false, preferences: UserDefaults(suiteName: suiteName)!)
        reopened.restorePreview()
        precondition(reopened.intent == .preview(source), "Relaunching must remember the same belt.")
        reopened.setIntent(.browse)
        reopened.restorePreview()
        precondition(reopened.intent == .browse, "Restoring a preference must never interrupt a belt search.")
        try reopened.selectForPreview(replacement)
        reopened.setIntent(.off)
        reopened.restorePreview()
        precondition(reopened.intent == .preview(replacement), "Selecting another belt must replace the preference.")
        reopened.forgetBelt()
        reopened.restorePreview()
        precondition(reopened.intent == .off, "Forgetting a belt must prevent automatic preview.")
    }
}
