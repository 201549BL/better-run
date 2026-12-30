import Foundation
import RecorderCore

/// What the Record screen's views need to know about the current run, worked out in one place.
extension RunModel {
    var state: RunState? { snapshot?.run?.state }
    var isUnavailable: Bool { busy || recorder == nil }
    /// Sensors stopped to protect readings that aren't saved yet.
    var hasBacklog: Bool { snapshot?.captureStop != nil && !ready }
    /// The runner can go back from a review. Until they resume, the run is paused.
    var isPaused: Bool { state == .paused || state == .reviewing }
    var needsGPSToResume: Bool { state == .interrupted || state == .reviewing || (state == .paused && hasBacklog) }

    /// Whether time is running without any distance being measured, because GPS is missing or too inaccurate.
    func hasLostGPS(at date: Date) -> Bool {
        guard state == .recording, !hasBacklog, let resumed = snapshot?.run?.intervals.last?.start else { return false }
        var latest = snapshot?.lastGPS?.observedAt ?? resumed
        // The results say when a fix was last good enough, unless the results themselves are behind.
        if snapshot?.issue == nil, resultsIssue == nil, let metrics = latestMetrics {
            latest = min(latest, metrics.distanceMeasuredAt ?? resumed)
        }
        // A gap this long is one that the distance leaves out.
        return date.timeIntervalSince(max(resumed, latest)) > 15
    }

    func liveStats(at date: Date) -> LiveStats {
        let metrics = latestMetrics, isLost = hasLostGPS(at: date) || hasBacklog
        let split = metrics?.splits.last.flatMap { $0.kind == .kilometre ? nil : $0.secondsPerKilometre }
        let pace = liveSummary?.secondsPerKilometre ?? metrics?.summary.secondsPerKilometre
        return LiveStats(activeSeconds: snapshot?.liveActiveSeconds, distanceMetres: metrics?.summary.distanceMetres,
                         // Time that has no distance would make the pace slower than anything that was run.
                         secondsPerKilometre: isLost ? metrics?.paceWhenMeasured : pace,
                         kilometrePace: isLost ? nil : split,
                         recent: Array((metrics?.splits ?? []).filter { $0.kind != .timeOnly }.suffix(3)),
                         paceScale: metrics?.paceChart.map { RunScale($0, .pace) })
    }

    /// The current run's newest results. They can be a revision behind while the next ones are worked out.
    var latestMetrics: RunMetrics? {
        guard let run = snapshot?.run, let metrics = currentMetrics,
              metrics.source.runID == run.id, metrics.source.generation == run.generation else { return nil }
        return metrics
    }

    /// The belt's last reading, unless it is old or belongs to another belt than this run's.
    var freshBPM: Double? {
        guard let reading = capture.heartRateSnapshot.latest, reading.isFresh(at: capture.clock.now()) else { return nil }
        if !ready, snapshot?.run?.heartRate.source?.id != reading.source.id { return nil }
        return reading.bpm
    }
    /// Nil if the run has no belt.
    var liveHeartRate: String? {
        if let bpm = freshBPM { return RunFormatting.bpm(bpm) }
        guard snapshot?.run?.heartRate.source != nil else { return nil }
        return capture.heartRateSnapshot.phase == .listening ? "No reading" : "Signal lost"
    }

    var backlogExplanation: String {
        state == .recording
            ? "GPS and heart rate stopped, to protect what isn’t saved yet. The clock runs until you pause. Tap Pause, then Retry saving, then Resume."
            : "GPS and heart rate stopped, to protect what isn’t saved yet. Tap Retry saving before you resume."
    }
}

/// A run as it is right now. Nil is unknown.
struct LiveStats {
    let activeSeconds: Double?
    let distanceMetres: Double?
    let secondsPerKilometre: Double?
    /// The pace of the kilometre being run.
    let kilometrePace: Double?
    /// The last three kilometres, with the one being run.
    let recent: [RunSplit]
    let paceScale: RunScale?
}
