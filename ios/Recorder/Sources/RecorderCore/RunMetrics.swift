import Foundation

public struct RunMetricsSource: Hashable, Sendable {
    public let runID: RunID
    public let generation: UUID
    public let revision: Int
    public let calculationVersion: Int
}

public struct RunSummary: Sendable {
    public let activeSeconds: Double?
    public let elapsedSeconds: Double?
    public let distanceMetres: Double?
    public let secondsPerKilometre: Double?
}

public struct RoutePoint: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct RunSplit: Sendable {
    public enum Kind: Sendable { case kilometre, partial, timeOnly }
    public let ordinal: Int
    public let kind: Kind
    public let distanceMetres: Double
    public let activeSeconds: Double
    public let unlocatedActiveSeconds: Double
    public let secondsPerKilometre: Double?
}

public struct SplitHeartRate: Sendable {
    public let averageBPM: Double
    public let coveredActiveSeconds: Double
}

public enum HeartRateProvenance: String, Sendable {
    case bluetoothPhoneReceipt, healthKitInterval, trackFile
}

public struct HeartRateSpan: Sendable {
    public let startActiveSeconds: Double
    public let endActiveSeconds: Double
    public let bpm: Double
    public let provenance: HeartRateProvenance
    public let segment: Int
}

public struct HeartRateMetrics: Sendable {
    public let averageBPM: Double?
    public let maximumBPM: Double?
    public let coveredActiveSeconds: Double
    public let activeSeconds: Double
    public let spans: [HeartRateSpan]
    public var coverageFraction: Double? {
        activeSeconds > 0 ? coveredActiveSeconds / activeSeconds : nil
    }
}

public enum RunMetricsIssue: String, Hashable, Sendable {
    case ambiguousClock, invalidTiming, invalidEvidence, rejectedGPS
    case locationGap, insufficientDistance, heartRateGap, noHeartRate
}

public struct LiveRunSummary: Sendable {
    public let source: RunMetricsSource
    public let activeSeconds: Double
    public let distanceMetres: Double?
    public let secondsPerKilometre: Double?
}

public struct RunMetrics: Sendable {
    public let source: RunMetricsSource
    public let summary: RunSummary
    public let routeSegments: [RouteSegment]
    public let gpsCoveredActiveSeconds: Double
    public let clockAmbiguousActiveSeconds: Double
    public let splits: [RunSplit]
    public let splitHeartRates: [Int: SplitHeartRate]
    public let movement: RunMovement?
    public let bestEfforts: [RunBestEffort]
    public let heartRate: HeartRateMetrics
    /// The finished run as a track. Nil while it is recording, or if its timing can't be trusted.
    public let track: Track?
    public let elevation: RunElevation?
    public let paceChart: RunChart?
    /// The last moment that distance was measured. Nil if it never was.
    public let distanceMeasuredAt: Date?
    /// The average pace at that moment. Without GPS time runs on and distance doesn't, so the summary's pace gets slower by itself.
    public let paceWhenMeasured: Double?
    public let issues: Set<RunMetricsIssue>

    public func liveSummary(matching snapshot: RecorderSnapshot) -> LiveRunSummary? {
        guard let run = snapshot.run, run.id == source.runID,
              run.generation == source.generation, run.revision == source.revision,
              !issues.contains(.invalidTiming), let committedSeconds = summary.activeSeconds,
              snapshot.liveActiveSeconds.isFinite, snapshot.liveActiveSeconds >= committedSeconds else { return nil }
        let pace = summary.secondsPerKilometre.flatMap { _ -> Double? in
            guard let distance = summary.distanceMetres else { return nil }
            let value = snapshot.liveActiveSeconds / distance * 1000
            return value.isFinite ? value : nil
        }
        return LiveRunSummary(source: source, activeSeconds: snapshot.liveActiveSeconds,
                              distanceMetres: summary.distanceMetres, secondsPerKilometre: pace)
    }
}
