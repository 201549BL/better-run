import Foundation
import RecorderCore

/// What the Record screen's views need to know about the current run, worked out in one place.
extension RunModel {
    var state: RunState? { snapshot?.run?.state }
    var isUnavailable: Bool { busy || recorder == nil }
    /// Sensors stopped to protect readings that aren't saved yet.
    var hasBacklog: Bool { snapshot?.captureStop != nil && !ready }
    var isPaused: Bool { state == .paused || state == .reviewing }
    /// Whether there is a run to show on the map. An interrupted run has a page of its own.
    var isInProgress: Bool { state == .recording || isPaused || state == .finishing }
    /// `saving` never gets here. The app reviews a run before it saves it, and a relaunch turns `saving` into `interrupted`.
    var showsRecordingCanvas: Bool { ready || state == .starting || isInProgress }
    var needsGPSToResume: Bool { state == .interrupted || state == .reviewing || (state == .paused && hasBacklog) }

    var gpsReadiness: String {
        if capture.usableFix { return "GPS ready" }
        return capture.needsLocationSettings ? "Precise GPS needed" : "Waiting for GPS"
    }

    var liveStats: LiveStats {
        guard isInProgress else { return LiveStats(activeSeconds: 0, distanceMetres: 0, secondsPerKilometre: nil, splits: []) }
        let metrics = latestMetrics
        return LiveStats(activeSeconds: snapshot?.liveActiveSeconds ?? 0, distanceMetres: metrics?.summary.distanceMetres,
                         secondsPerKilometre: liveSummary?.secondsPerKilometre ?? metrics?.summary.secondsPerKilometre,
                         splits: metrics?.splits ?? [])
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
    var liveHeartRate: String {
        if let bpm = freshBPM { return RunFormatting.bpm(bpm) }
        guard snapshot?.run?.heartRate.source != nil else { return "GPS only" }
        return capture.heartRateSnapshot.phase == .listening ? "No reading" : "Signal lost"
    }

    var backlogExplanation: String {
        state == .recording
            ? "GPS and heart-rate capture stopped to protect retained data. The timer continues until you press Pause. Pause, retry local save, then resume."
            : "Capture stopped to protect retained data. Retry local save before resuming."
    }
}

/// A run as it is right now. Before Start nothing has been run, so time and distance are zero. Nil is unknown.
struct LiveStats {
    let activeSeconds: Double
    let distanceMetres: Double?
    let secondsPerKilometre: Double?
    let splits: [RunSplit]
}
