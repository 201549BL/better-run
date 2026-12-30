import Foundation
import Observation
import UIKit
import RecorderCore
import RunSpace

struct RunRevision: Hashable {
    let id: RunID
    let generation: UUID
    let revision: Int
    let calculationVersion = RunMetricsCalculator.calculationVersion

    init(_ run: RunRecord) {
        id = run.id; generation = run.generation; revision = run.revision
    }
    func matches(_ source: RunMetricsSource) -> Bool {
        id == source.runID && generation == source.generation && revision == source.revision
            && calculationVersion == source.calculationVersion
    }
}

struct SavedRunSummary: Sendable {
    let source: RunMetricsSource
    let summary: RunSummary
    let bestEfforts: [RunBestEffort]
}

/// A finished run as it will be saved: the record and its track file, read back from the file's own bytes.
struct RunDetail: Sendable {
    let source: RunMetricsSource
    let activity: ActivityRecord
    let track: RunTrack
}

/// What is happening to the current run. Unlike the snapshot it doesn't change every second.
enum RunPhase {
    /// The recordings from earlier launches haven't been read yet.
    case opening
    case none, starting, inProgress, reviewing, interrupted, saved, discarded

    init(_ state: RunState?) {
        self = switch state {
        case nil: .none
        case .starting: .starting
        case .recording, .paused, .finishing: .inProgress
        case .reviewing: .reviewing
        // `saving` never gets here. The app reviews a run before it saves it, and a relaunch turns `saving` into `interrupted`.
        case .saving, .interrupted: .interrupted
        case .saved: .saved
        case .discarded: .discarded
        }
    }
}

@MainActor @Observable
final class RunModel {
    let capture: AppleCapture
    let account: AccountModel
    let recorder: Recorder?
    private(set) var snapshot: RecorderSnapshot? {
        didSet {
            let new = RunPhase(snapshot?.run?.state)
            if phase != new { phase = new }
        }
    }
    private(set) var phase: RunPhase
    var currentMetrics: RunMetrics?
    /// Why distance and pace are missing for the current run.
    private(set) var resultsIssue: String?
    var history: [RunRecord] = []
    var summaries: [RunID: SavedRunSummary] = [:]
    /// Why the last thing the runner asked for didn't happen, or why the recordings aren't open.
    private(set) var issue: String?
    /// Whether `issue` says that readings aren't saved. It ends when they are.
    private var issueEndsWhenSaved = false
    var busy = false
    let protection: String
    private var gpsSearchStartedAt: Date?
    private var started = false
    /// Whether the recordings from earlier launches have been read.
    private var isOpen = false
    private var retiredGenerations: Set<UUID> = []
    private var desiredCurrent: RunRevision?
    private var historyRequest = 0
    private let runActivity = RunLiveActivity()
    @ObservationIgnored private var metricsTask: Task<Void, Never>?

    /// Without a recorder this iPhone's storage couldn't open, and `storageError` says why.
    init(capture: AppleCapture, account: AccountModel, recorder: Recorder? = nil, protection: String = "", storageError: (any Error)? = nil) {
        self.capture = capture
        self.account = account
        self.recorder = recorder
        self.protection = protection
        // Without a recorder there is nothing to wait for.
        phase = recorder == nil ? .none : .opening
        issue = storageError.map(RecordingMessage.open)
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    var ready: Bool { snapshot?.run == nil || snapshot?.run?.state == .saved || snapshot?.run?.state == .discarded }
    var legacyHeartRate: Bool {
        guard let source = snapshot?.run?.heartRate.source else { return false }
        return source.bluetoothPeripheralID == nil
    }
    var liveSummary: LiveRunSummary? {
        guard let snapshot else { return nil }
        return currentMetrics?.liveSummary(matching: snapshot)
    }
    var committedDistanceMetres: Double? {
        guard let run = snapshot?.run, let currentMetrics,
              RunRevision(run).matches(currentMetrics.source) else { return nil }
        return currentMetrics.summary.distanceMetres
    }

    func findGPS() {
        gpsSearchStartedAt = .now
        capture.prepareLocation()
    }
    /// Whether to say that the app is looking. After a few seconds the runner can ask again.
    func isFindingGPS(at date: Date) -> Bool {
        guard let gpsSearchStartedAt, !capture.needsLocationSettings, !capture.usableFix else { return false }
        return date.timeIntervalSince(gpsSearchStartedAt) < 8
    }

    func boot() async {
        guard !started else { return }
        guard let recorder else {
            refreshRunActivity()
            return
        }
        started = true; busy = true
        await account.boot()
        do { try await open(recorder) } catch { issue = RecordingMessage.open(error) }
        busy = false
        Task { [weak self] in await self?.account.foreground() }
        Task { [weak self] in
            for await value in await recorder.snapshots() { self?.receive(value) }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                // The snapshot says what isn't saved, and stops saying so when it is.
                try? await recorder.checkpoint()
                // `issue` says that the recordings aren't open, until this works.
                if let self, !self.isOpen, !self.busy { try? await self.open(recorder) }
            }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                let value = await recorder.snapshot()
                guard let self else { return }
                if let run = value.run, let current = self.snapshot,
                   RunRevision(run) == current.run.map(RunRevision.init),
                   value.liveActiveSeconds >= current.liveActiveSeconds {
                    self.snapshot?.liveActiveSeconds = value.liveActiveSeconds
                }
            }
        }
    }

    /// Reads what earlier launches recorded, and picks up a run that was cut short.
    private func open(_ recorder: Recorder) async throws {
        try await recorder.open()
        isOpen = true
        issue = nil
        if await recorder.snapshot().run?.state == .finishing {
            do { try await recorder.prepareReview() } catch { issue = RecordingMessage.finish(error) }
        }
        let recovered = await recorder.snapshot()
        receive(recovered)
        if RecoveryNotice.requested || recovered.run?.state == .interrupted {
            capture.beginWorkoutRecovery(for: recovered.run)
            RecoveryNotice.requested = false
        }
    }

    private func receive(_ value: RecorderSnapshot) {
        var value = value
        if let run = value.run {
            guard !retiredGenerations.contains(run.generation) else { return }
            if let previous = snapshot?.run {
                if run.generation == previous.generation, run.revision < previous.revision { return }
                if run.generation != previous.generation { retiredGenerations.insert(previous.generation) }
                if RunRevision(run) == RunRevision(previous), let activeSeconds = snapshot?.liveActiveSeconds {
                    value.liveActiveSeconds = max(value.liveActiveSeconds, activeSeconds)
                }
            }
        }
        if issueEndsWhenSaved, value.issue == nil { issue = nil }
        snapshot = value
        refreshRunActivity()
        let revision = value.run.map(RunRevision.init)
        guard desiredCurrent != revision else { return }
        desiredCurrent = revision
        metricsTask?.cancel()
        resultsIssue = nil
        guard let revision, let recorder else { currentMetrics = nil; return }
        metricsTask = Task { [weak self] in
            do {
                guard let read = try await recorder.readCurrent(), RunRevision(read.inspection.run) == revision else { return }
                let metrics = await Task.detached(priority: .userInitiated) {
                    RunMetricsCalculator.calculate(read.inspection)
                }.value
                guard !Task.isCancelled, let self, self.desiredCurrent == revision, revision.matches(metrics.source) else { return }
                self.currentMetrics = metrics
                self.refreshRunActivity()
            } catch {
                guard !Task.isCancelled, let self, self.desiredCurrent == revision else { return }
                self.resultsIssue = RecordingMessage.results(error)
            }
        }
        account.captureChanged(value.run)
    }

    private func refreshRunActivity() {
        runActivity.refresh(snapshot: snapshot, summary: liveSummary)
    }

    /// Does what the runner asked for. `message` says it in their words if it fails, and stays until they ask for
    /// something else, because it still hasn't happened when saving works again.
    func action(_ message: @escaping (any Error) -> String, _ operation: @escaping @MainActor (Recorder) async throws -> Void) {
        guard let recorder, !busy else { return }
        busy = true; issue = nil; issueEndsWhenSaved = false
        Task {
            do { try await operation(recorder) } catch { issue = message(error) }
            busy = false
        }
    }

    func startSelected() {
        action(RecordingMessage.start) { recorder in
            let source = try self.capture.reserveSelectedSource()
            defer { self.capture.releaseSelectedSource() }
            let owner = self.account.owner
            try await recorder.start(heartRate: .source(source))
            await self.account.captureBegan(recorder.snapshot().run, owner: owner)
            self.batteryObservation()
        }
    }

    func startGPS() {
        action(RecordingMessage.start) { recorder in
            let owner = self.account.owner
            try await recorder.start(heartRate: .gpsOnly)
            await self.account.captureBegan(recorder.snapshot().run, owner: owner)
            self.batteryObservation()
        }
    }

    func retry() {
        action(RecordingMessage.retry) { recorder in
            self.issueEndsWhenSaved = true
            try await recorder.retry()
            try await self.capture.retryDelivery()
            try await recorder.checkpoint()
        }
    }

    func refreshHistory() async {
        guard let recorder else { return }
        historyRequest += 1
        let request = historyRequest
        do {
            let records = try await recorder.savedRuns()
            guard request == historyRequest else { return }
            history = records
            let revisions = Dictionary(uniqueKeysWithValues: records.map { ($0.id, RunRevision($0)) })
            summaries = summaries.filter { revisions[$0.key]?.matches($0.value.source) == true }
        } catch {
            // `RunSync` reads the same recordings, and reports it when it can't.
        }
    }

    func loadSummary(for run: RunRecord) async {
        let revision = RunRevision(run)
        guard summaries[run.id].map({ revision.matches($0.source) }) != true, let recorder else { return }
        do {
            let inspection = try await recorder.inspect(run.id)
            guard !Task.isCancelled else { return }
            guard RunRevision(inspection.run) == revision else { await refreshHistory(); return }
            let summary = await Task.detached(priority: .utility) {
                let metrics = RunMetricsCalculator.calculate(inspection)
                return SavedRunSummary(source: metrics.source, summary: metrics.summary, bestEfforts: metrics.bestEfforts)
            }.value
            guard !Task.isCancelled, history.contains(where: { RunRevision($0) == revision }), revision.matches(summary.source) else { return }
            summaries[run.id] = summary
        } catch {
            // Its row then shows only the date. Opening the run says what is wrong.
        }
    }

    func detail(_ id: RunID, reusing previous: RunDetail?) async throws -> RunDetail? {
        guard let recorder else { return nil }
        let inspection = try await recorder.inspect(id)
        try Task.checkCancellation()
        let revision = RunRevision(inspection.run)
        if let previous, revision.matches(previous.source) { return previous }
        let metrics: RunMetrics
        if let currentMetrics, revision.matches(currentMetrics.source) {
            metrics = currentMetrics
        } else {
            metrics = await Task.detached(priority: .userInitiated) {
                RunMetricsCalculator.calculate(inspection)
            }.value
        }
        try Task.checkCancellation()
        if history.contains(where: { RunRevision($0).matches(metrics.source) }) {
            summaries[id] = SavedRunSummary(source: metrics.source, summary: metrics.summary, bestEfforts: metrics.bestEfforts)
        }
        return try await Task.detached(priority: .userInitiated) {
            let document = try RunDocument(inspection, metrics: metrics)
            return RunDetail(source: metrics.source, activity: document.activity, track: try RunTrack(RunFile(document.file)))
        }.value
    }

    func retryResults() {
        guard let snapshot else { return }
        desiredCurrent = nil
        receive(snapshot)
    }

    func foreground() {
        if started { refreshRunActivity() }
        Task { await account.foreground() }
        if resultsIssue != nil { retryResults() }
        Task { await refreshHistory() }
    }

    func batteryObservation() {
        guard let recorder else { return }
        Task {
            await recorder.recordEvent(kind: .battery, detail: "level=\(UIDevice.current.batteryLevel), state=\(UIDevice.current.batteryState.rawValue), lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
            // The checkpoint every two seconds tries again.
            try? await recorder.checkpoint()
        }
    }
}
