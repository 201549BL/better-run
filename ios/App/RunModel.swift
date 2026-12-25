import Foundation
import Observation
import UIKit
import RecorderCore
import RunSpace
import SQLiteRecordingStore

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

@MainActor @Observable
final class RunModel {
    let capture: AppleCapture
    let account: AccountModel
    let recorder: Recorder?
    var snapshot: RecorderSnapshot?
    var currentMetrics: RunMetrics?
    var currentReadIssue: String?
    var history: [RunRecord] = []
    var summaries: [RunID: SavedRunSummary] = [:]
    var summaryIssues: [RunID: String] = [:]
    var historyIssue: String?
    var historyLoaded = false
    var issue: String?
    var busy = false
    var protection = ""
    private var started = false
    private var retiredGenerations: Set<UUID> = []
    private var desiredCurrent: RunRevision?
    private var historyRequest = 0
    private let runActivity = RunLiveActivity()
    @ObservationIgnored private var metricsTask: Task<Void, Never>?

    init() {
        let clock = SystemRecordingClock()
        let data = Result { try AppData() }
        let preferences = (try? data.get().preferences) ?? .standard
        capture = AppleCapture(clock: clock, preferences: preferences)
        account = AccountModel(data: try? data.get())
        do {
            var directory = try data.get().directory.appendingPathComponent("Recordings", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let store = try SQLiteStore(url: directory.appendingPathComponent("recordings.sqlite"))
            protection = try store.protectionDescription().sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            let recorder = Recorder(store: store, driver: capture, clock: clock)
            self.recorder = recorder; capture.recorder = recorder
        } catch {
            recorder = nil
            issue = "Local storage could not open: \(error.localizedDescription)"
        }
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

    func boot() async {
        guard !started else { return }
        guard let recorder else {
            refreshRunActivity()
            return
        }
        started = true; busy = true
        do {
            try await recorder.open()
            await account.boot(recorder)
            if await recorder.snapshot().run?.state == .finishing {
                try await recorder.prepareReview()
            }
        } catch { issue = error.localizedDescription }
        let recovered = await recorder.snapshot()
        receive(recovered)
        if RecoveryNotice.requested || recovered.run?.state == .interrupted {
            capture.beginWorkoutRecovery(for: recovered.run)
            RecoveryNotice.requested = false
        }
        busy = false
        Task { [weak self] in await self?.account.foreground() }
        Task { [weak self] in
            for await value in await recorder.snapshots() { self?.receive(value) }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                do { try await recorder.checkpoint() } catch { self?.issue = error.localizedDescription }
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
        snapshot = value
        refreshRunActivity()
        let revision = value.run.map(RunRevision.init)
        guard desiredCurrent != revision else { return }
        desiredCurrent = revision
        metricsTask?.cancel()
        currentReadIssue = nil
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
                self.currentReadIssue = error.localizedDescription
            }
        }
        account.captureChanged(value.run)
    }

    private func refreshRunActivity() {
        runActivity.refresh(snapshot: snapshot, summary: liveSummary)
    }

    func action(_ operation: @escaping @MainActor (Recorder) async throws -> Void) {
        guard let recorder, !busy else { return }
        busy = true; issue = nil
        Task {
            do { try await operation(recorder) } catch { issue = error.localizedDescription }
            busy = false
        }
    }

    func startSelected() {
        action { recorder in
            let source = try self.capture.reserveSelectedSource()
            defer { self.capture.releaseSelectedSource() }
            let owner = self.account.owner
            try await recorder.start(heartRate: .source(source))
            await self.account.captureBegan(recorder.snapshot().run, owner: owner)
            self.batteryObservation()
        }
    }

    func startGPS() {
        action { recorder in
            let owner = self.account.owner
            try await recorder.start(heartRate: .gpsOnly)
            await self.account.captureBegan(recorder.snapshot().run, owner: owner)
            self.batteryObservation()
        }
    }

    func retry() {
        action { recorder in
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
            history = records; historyLoaded = true; historyIssue = nil
            let revisions = Dictionary(uniqueKeysWithValues: records.map { ($0.id, RunRevision($0)) })
            summaries = summaries.filter { revisions[$0.key]?.matches($0.value.source) == true }
            summaryIssues = summaryIssues.filter { revisions[$0.key] != nil }
        } catch {
            guard request == historyRequest else { return }
            historyIssue = error.localizedDescription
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
            summaries[run.id] = summary; summaryIssues[run.id] = nil
        } catch {
            guard !Task.isCancelled, history.contains(where: { RunRevision($0) == revision }) else { return }
            summaryIssues[run.id] = error.localizedDescription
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
            summaryIssues[id] = nil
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
        if currentReadIssue != nil { retryResults() }
        Task { await refreshHistory() }
    }

    func batteryObservation() {
        guard let recorder else { return }
        Task {
            await recorder.recordEvent(kind: "battery", detail: "level=\(UIDevice.current.batteryLevel), state=\(UIDevice.current.batteryState.rawValue), lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
            try? await recorder.checkpoint()
        }
    }
}
