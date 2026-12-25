import Foundation

public actor Recorder {
    static let pendingObservationLimit = 10_000
    private let store: any RecordingStore
    private let driver: any CaptureDriver
    private let clock: any RecordingClock
    private var run: RunRecord?
    private var activeStart: TimeMark?
    private var pendingGPS: [GPSObservation] = []
    private var pendingHR: [HRObservation] = []
    private var pendingEvents: [RecordingEvent] = []
    private var pendingCursor: Data?
    private var cursor: Data?
    private var issue: RecordingIssue?
    private var busy = false
    private var resumingGeneration: UUID?
    /// Whether the store has been read. Until then, no `run` doesn't mean that there is none.
    private var isOpen = false
    private var captureStop: CaptureStop?
    private var gpsCount = 0
    private var hrCount = 0
    private var lastGPS: GPSObservation?
    private var lastHR: HRObservation?
    private var lastCommit: Date?
    private var lastDelay = 0.0
    private var worstDelay = 0.0
    private var checkpointSpacing = 0.0
    private var listeners: [UUID: AsyncStream<RecorderSnapshot>.Continuation] = [:]

    public init(store: sending any RecordingStore, driver: any CaptureDriver = NoCaptureDriver(), clock: any RecordingClock = SystemRecordingClock()) {
        self.store = store; self.driver = driver; self.clock = clock
    }
    public func snapshots() -> AsyncStream<RecorderSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            listeners[id] = continuation
            continuation.yield(snapshot())
            continuation.onTermination = { [weak self] _ in Task { await self?.removeListener(id) } }
        }
    }
    private func removeListener(_ id: UUID) { listeners.removeValue(forKey: id) }
    private func publish() { let value = snapshot(); listeners.values.forEach { $0.yield(value) } }
    public func snapshot() -> RecorderSnapshot {
        RecorderSnapshot(run: run, liveActiveSeconds: duration(at: clock.now()), gpsCount: gpsCount, hrCount: hrCount,
                         lastGPS: lastGPS, lastHR: lastHR, pendingCount: pendingGPS.count + pendingHR.count,
                         lastCommit: lastCommit, lastPersistenceDelay: lastDelay, worstPersistenceDelay: worstDelay,
                         largestCheckpointSpacing: checkpointSpacing, issue: currentIssue, captureStop: captureStop)
    }
    /// Whether something would be lost if the app stopped now.
    private var hasUnsaved: Bool {
        if !pendingGPS.isEmpty || !pendingHR.isEmpty || !pendingEvents.isEmpty || pendingCursor != nil { return true }
        return switch run?.state {
        case .starting, .recording, .paused, .finishing, .saving: true
        case .interrupted, .reviewing, .saved, .discarded, nil: false
        }
    }
    private var currentIssue: RecordingIssue? { hasUnsaved ? issue : nil }
    /// Finds what an earlier launch recorded. If this fails, nothing has changed, and it can be asked again.
    public func open() throws {
        guard !isOpen else { return }
        guard var loaded = try store.latest() else { isOpen = true; publish(); return }
        let inspection = try store.inspect(loaded.id)
        if loaded.state.unfinished && loaded.state != .finishing && loaded.state != .reviewing {
            let previous = loaded.state
            if let index = loaded.intervals.indices.last, loaded.intervals[index].end == nil {
                loaded.intervals[index].end = loaded.checkpoint.utc
            }
            loaded.endedAt = loaded.endedAt ?? loaded.checkpoint.utc
            loaded.state = .interrupted
            try transition(loaded, at: loaded.checkpoint, kind: .init(.interrupted),
                           detail: "Recovered \(previous.rawValue) at last durable checkpoint; observations after it are not assumed.", eventTime: clock.now())
        } else { run = loaded }
        gpsCount = inspection.locations.count; hrCount = inspection.heartRates.count
        lastGPS = inspection.locations.last; lastHR = inspection.heartRates.max(by: { $0.end < $1.end })
        cursor = inspection.cursor
        isOpen = true
        publish()
    }
    public func start(heartRate: HeartRateChoice, appVersion: String = "1") async throws {
        // An unfinished run must be found before a new one can take its place.
        try open()
        guard !busy, run == nil || run?.state == .saved || run?.state == .discarded else { throw RecorderError.invalidState }
        busy = true
        defer { busy = false; publish() }
        if let previous = run, previous.state == .saved {
            try await driver.drain(generation: previous.generation)
            try checkpoint()
        }
        let now = clock.now()
        let candidate = RunRecord(id: RunID(), generation: UUID(), state: .starting, startedAt: now.utc,
                                  endedAt: nil, localOffsetSeconds: TimeZone.current.secondsFromGMT(for: now.utc),
                                  appVersion: appVersion, heartRate: heartRate, activeSeconds: 0,
                                  intervals: [], checkpoint: now, revision: 0)
        try transition(candidate, at: now, kind: .init(.starting))
        gpsCount = 0; hrCount = 0; lastGPS = nil; lastHR = nil; cursor = nil; captureStop = nil
        publish()
        do {
            try await driver.start(run: candidate, cursor: nil)
            guard var current = run, current.generation == candidate.generation, current.state == .starting else { throw RecorderError.staleCallback }
            let started = clock.now()
            current.state = .recording
            current.intervals.append(ActiveInterval(start: started.utc, end: nil, seconds: 0, clockAmbiguous: false))
            try transition(current, at: started, kind: .init(.recording))
            activeStart = started
        } catch {
            await driver.stop(at: clock.now().utc, generation: candidate.generation)
            if var current = run, current.state == .starting {
                current.state = .interrupted; current.endedAt = current.checkpoint.utc
                pendingEvents.append(RecordingEvent(at: clock.now(), kind: .startFailed, detail: String(describing: error)))
                // The next checkpoint tries again.
                try? persist(current, at: current.checkpoint)
            }
            throw error
        }
    }
    public func pause() throws {
        guard !busy, var current = run, current.state == .recording else { throw RecorderError.invalidState }
        let now = clock.now()
        current = closing(current, at: now); current.state = .paused
        try transition(current, at: now, kind: .pause, detail: "Raw capture continues during manual pause.")
        activeStart = nil; publish()
    }
    public func resume() async throws {
        guard !busy, var current = run, [.paused, .interrupted, .reviewing].contains(current.state) else { throw RecorderError.invalidState }
        if captureStop != nil && currentIssue != nil { throw RecorderError.unsaved }
        let needsCapture = current.state != .paused || captureStop != nil
        busy = true
        defer { resumingGeneration = nil; busy = false; publish() }
        if needsCapture {
            try await driver.drain(generation: current.generation)
            guard let drained = run, drained.generation == current.generation else { throw RecorderError.staleCallback }
            current = drained
            current.generation = UUID()
            try persist(current, at: current.checkpoint)
            resumingGeneration = current.generation
            var capture = current
            capture.endedAt = nil
            do {
                try await driver.start(run: capture, cursor: cursor)
            } catch {
                await driver.stop(at: current.checkpoint.utc, generation: current.generation)
                throw error
            }
            guard let resumed = run, resumed.generation == current.generation else { throw RecorderError.staleCallback }
            current = resumed
        }
        let now = clock.now()
        current.state = .recording; current.endedAt = nil
        current.intervals.append(ActiveInterval(start: now.utc, end: nil, seconds: 0, clockAmbiguous: false))
        do {
            try transition(current, at: now, kind: .resume, detail: needsCapture ? "New active interval after interruption; missing observations remain gaps." : "")
        } catch {
            if needsCapture { await driver.stop(at: current.checkpoint.utc, generation: current.generation) }
            throw error
        }
        activeStart = now; captureStop = nil
    }
    public func finish() async throws {
        if var current = run, current.state == .reviewing {
            guard !busy else { throw RecorderError.invalidState }
            current.state = .saved
            try transition(current, at: current.checkpoint, kind: .init(.saved), eventTime: clock.now())
            publish()
            return
        }
        try await closeRecording(forReview: false)
    }

    public func prepareReview() async throws {
        try await closeRecording(forReview: true)
    }

    private func closeRecording(forReview: Bool) async throws {
        let stopping: RunState = forReview ? .finishing : .saving
        let destination: RunState = forReview ? .reviewing : .saved
        guard !busy, var current = run else { throw RecorderError.invalidState }
        if current.state == destination { return }
        guard [.recording, .paused, .interrupted, stopping].contains(current.state) else {
            throw RecorderError.invalidState
        }
        busy = true
        defer { busy = false; publish() }
        if current.state != stopping {
            let boundary = current.state == .interrupted ? current.checkpoint : clock.now()
            current = closing(current, at: boundary)
            current.endedAt = current.endedAt ?? boundary.utc; current.state = stopping
            try transition(current, at: boundary, kind: .init(stopping))
            activeStart = nil
        }
        publish()
        let generation = current.generation
        await driver.stop(at: current.endedAt!, generation: generation)
        do { try await driver.drain(generation: generation) }
        catch { issue = .notCollected(error); throw error }
        guard let afterStop = run, afterStop.generation == generation, afterStop.state == stopping else { throw RecorderError.staleCallback }
        current = afterStop; current.state = destination
        try transition(current, at: current.checkpoint, kind: .init(destination), eventTime: clock.now())
    }
    public func discard() async throws {
        guard !busy, var current = run, [.interrupted, .reviewing].contains(current.state) else { throw RecorderError.invalidState }
        current.state = .discarded
        try transition(current, at: current.checkpoint, kind: .init(.discarded), detail: "Explicit action. Raw evidence retained for diagnostics.", eventTime: clock.now())
        await driver.stop(at: current.endedAt ?? current.checkpoint.utc, generation: current.generation)
        publish()
    }
    public func retry() async throws {
        guard !busy else { throw RecorderError.invalidState }
        if run?.state == .saving { try await finish(); return }
        if run?.state == .finishing { try await prepareReview(); return }
        try checkpoint()
    }
    public func checkpoint() throws {
        guard var current = run, current.state != .discarded else { return }
        if current.state == .starting && !busy {
            current.state = .interrupted
            current.endedAt = current.checkpoint.utc
        }
        // Writing it again would only give the run a new revision.
        guard hasUnsaved else { return }
        let mark = current.state == .recording || current.state == .paused || current.state == .starting ? clock.now() : current.checkpoint
        try persist(current, at: mark)
        publish()
    }
    public func recordEvent(kind: RecordingEvent.Kind, detail: String, generation: UUID? = nil) {
        // A saved run's revision is what the upload sealed, and a discarded run's pending events would land in the next run.
        guard let current = run, current.state != .saved, current.state != .discarded,
              generation == nil || current.generation == generation else { return }
        pendingEvents.append(RecordingEvent(at: clock.now(), kind: kind, detail: detail))
        if pendingEvents.count > 1000 { pendingEvents.removeFirst(pendingEvents.count - 1000) }
    }
    public func captureStopped(_ stop: CaptureStop, generation: UUID) {
        guard let current = run, current.generation == generation, captureStop == nil else { return }
        captureStop = stop; issue = .captureStopped(stop)
        pendingEvents.append(RecordingEvent(at: clock.now(), kind: .captureStopped, detail: String(describing: stop)))
        publish()
        Task { await driver.stop(at: current.checkpoint.utc, generation: current.generation) }
    }
    // These ingestion calls are the adapter boundary. Raw callbacks never use a dropping stream.
    public func ingest(locations: [GPSObservation] = [], heartRates: [HRObservation] = [], cursor nextCursor: Data? = nil, generation: UUID) async throws {
        guard let current = run, current.generation == generation, current.state != .discarded else { throw RecorderError.staleCallback }
        // A review keeps its original cutoff until the next active interval commits.
        if current.state == .reviewing, resumingGeneration == generation { return }
        let now = clock.now()
        let shifted = now.epoch == current.checkpoint.epoch && abs(now.utc.timeIntervalSince(current.checkpoint.utc) - (now.uptime - current.checkpoint.uptime)) > 2
        let captureEnd = resumingGeneration == current.generation ? nil : current.endedAt
        let ambiguousLiveWindow = captureEnd == nil && (shifted || current.intervals.contains(where: \.clockAmbiguous))
        let validGPS = locations.filter { (ambiguousLiveWindow || $0.observedAt >= current.startedAt) && (captureEnd == nil || $0.observedAt <= captureEnd!) }
        let validHR = heartRates.filter { $0.source.id == current.heartRate.source?.id && (ambiguousLiveWindow || $0.start >= current.startedAt) && (captureEnd == nil || $0.end <= captureEnd!) }
        if pendingGPS.count + pendingHR.count + validGPS.count + validHR.count > Self.pendingObservationLimit {
            captureStop = .unsavedLimit; issue = .captureStopped(.unsavedLimit); publish()
            Task { await driver.stop(at: current.checkpoint.utc, generation: current.generation) }
            throw RecorderError.backlogFull
        }
        pendingGPS.append(contentsOf: validGPS); pendingHR.append(contentsOf: validHR)
        if let nextCursor { pendingCursor = nextCursor }
        if let latest = validGPS.max(by: { $0.observedAt < $1.observedAt }), lastGPS == nil || latest.observedAt > lastGPS!.observedAt { lastGPS = latest }
        if let latest = validHR.max(by: { $0.end < $1.end }), lastHR == nil || latest.end > lastHR!.end { lastHR = latest }
        if current.state == .saved && (!validGPS.isEmpty || !validHR.isEmpty) {
            pendingEvents.append(RecordingEvent(at: clock.now(), kind: .lateArrival, detail: "Raw data appended without extending the saved boundary."))
            try checkpoint()
        }
        publish()
    }
    public func savedRuns() throws -> [RunRecord] { try store.savedRuns() }
    /// Retire local evidence only after a matching cloud receipt is durable.
    public func retireSaved(_ id: RunID, generation: UUID, revision: Int) throws -> Bool {
        let isCurrent = run?.id == id
        if isCurrent {
            guard !busy, let run, run.generation == generation, run.revision == revision,
                  run.state == .saved, pendingGPS.isEmpty, pendingHR.isEmpty,
                  pendingEvents.isEmpty else { return false }
        }
        guard try store.retireSaved(id, generation: generation, revision: revision) else { return false }
        if isCurrent {
            run = nil
            cursor = nil; pendingCursor = nil; activeStart = nil
            gpsCount = 0; hrCount = 0; lastGPS = nil; lastHR = nil
            captureStop = nil; issue = nil
            publish()
        }
        return true
    }
    public func inspect(_ id: RunID) throws -> RecordingInspection { try store.inspect(id) }
    public func inspect() throws -> RecordingInspection? { try run.map { try store.inspect($0.id) } }
    public func readCurrent() throws -> CurrentRecordingRead? {
        guard let run else { return nil }
        return CurrentRecordingRead(inspection: try store.inspect(run.id), status: snapshot())
    }
    private func duration(at mark: TimeMark) -> Double {
        guard let current = run else { return 0 }
        guard let activeStart, activeStart.epoch == mark.epoch, current.state == .recording else { return current.activeSeconds }
        return current.activeSeconds + max(0, mark.uptime - activeStart.uptime)
    }
    private func closing(_ input: RunRecord, at mark: TimeMark) -> RunRecord {
        var value = input
        value.activeSeconds = duration(at: mark)
        if let i = value.intervals.indices.last, value.intervals[i].end == nil {
            value.intervals[i].end = mark.utc
            value.intervals[i].seconds += activeStart.map { max(0, mark.uptime - $0.uptime) } ?? 0
        }
        return value
    }
    private func transition(_ candidate: RunRecord, at mark: TimeMark, kind: RecordingEvent.Kind, detail: String = "", eventTime: TimeMark? = nil) throws {
        let event = RecordingEvent(at: eventTime ?? mark, kind: kind, detail: detail)
        pendingEvents.append(event)
        do { try persist(candidate, at: mark) }
        catch {
            // It didn't happen, so nothing of it is left to save.
            pendingEvents.removeAll { $0.id == event.id }
            publish()
            throw error
        }
    }
    private func persist(_ input: RunRecord, at mark: TimeMark) throws(StoreError) {
        var candidate = input
        let sameRun = run?.id == input.id
        if input.state == .recording, let activeStart, activeStart.epoch == mark.epoch {
            let delta = max(0, mark.uptime - activeStart.uptime)
            candidate.activeSeconds += delta
            if let i = candidate.intervals.indices.last, candidate.intervals[i].end == nil { candidate.intervals[i].seconds += delta }
        }
        if sameRun, let previous = run?.checkpoint, previous.epoch == mark.epoch {
            let spacing = max(0, mark.uptime - previous.uptime)
            checkpointSpacing = max(checkpointSpacing, spacing)
            if abs(mark.utc.timeIntervalSince(previous.utc) - spacing) > 2 {
                if let i = candidate.intervals.indices.last, activeStart != nil { candidate.intervals[i].clockAmbiguous = true }
                pendingEvents.append(RecordingEvent(at: mark, kind: .wallClockChanged, detail: "UTC and monotonic deltas differ. Observation activity membership may be ambiguous."))
            }
        }
        candidate.checkpoint = mark; candidate.revision += 1
        let oldest = (pendingGPS.map(\.delivered) + pendingHR.map(\.delivered)).filter { $0.epoch == mark.epoch }.map(\.uptime).min()
        do {
            let counts = try store.commit(RecordingCommit(run: candidate, locations: pendingGPS, heartRates: pendingHR, events: pendingEvents,
                                            checkpoint: TimingCheckpoint(at: mark, state: candidate.state, activeSeconds: candidate.activeSeconds), cursor: pendingCursor))
            let receipt = clock.now()
            if !sameRun { worstDelay = 0; checkpointSpacing = 0 }
            lastDelay = oldest.map { max(0, receipt.uptime - $0) } ?? 0
            worstDelay = max(worstDelay, lastDelay); lastCommit = receipt.utc
            if let pendingCursor { cursor = pendingCursor }
            run = candidate
            if candidate.state == .recording { activeStart = mark }
            pendingGPS.removeAll(); pendingHR.removeAll(); pendingEvents.removeAll(); pendingCursor = nil
            gpsCount = counts.gpsCount; hrCount = counts.hrCount
            issue = nil
            if [.starting, .recording, .paused, .finishing, .saving].contains(candidate.state) {
                pendingEvents.append(RecordingEvent(at: receipt, kind: .durableReceipt, detail: "revision=\(candidate.revision), receiptToCommitSeconds=\(lastDelay), worstSeconds=\(worstDelay), largestCheckpointSpacingSeconds=\(checkpointSpacing). This receipt is written by the following transaction."))
            }
        } catch {
            issue = .notSaved(error); publish(); throw error
        }
    }
}
