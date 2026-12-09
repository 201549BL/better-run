import Foundation
import RecorderCore

public enum RunGuidanceIssue: Error, Sendable, LocalizedError {
    case limitReached, unavailable

    public var errorDescription: String? {
        switch self {
        case .limitReached: "Too many coaching requests. Try again later."
        case .unavailable: "Coaching is temporarily unavailable. Try again in a moment."
        }
    }
}

public struct RunGuidance: Decodable, Sendable {
    public let feedback: String
    public let nextRunSuggestion: String

    func validate() throws {
        guard !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !nextRunSuggestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              feedback.utf16.count <= 900, nextRunSuggestion.utf16.count <= 450 else { throw BackendIssue.integrity }
    }
}

public enum RunGuidanceQuestion: String, Decodable, Sendable {
    case goal, effort
}

public struct RunGuidanceContext: Encodable, Sendable {
    public enum Goal: String, CaseIterable, Encodable, Sendable {
        case easy, steady, workout, race, noGoal, skipped
    }

    public enum Effort: String, CaseIterable, Encodable, Sendable {
        case easy, moderate, hard, allOut, skipped
    }

    public var goal: Goal?
    public var effort: Effort?
    public var perceivedEffort: Int?

    public init(goal: Goal? = nil, effort: Effort? = nil, perceivedEffort: Int? = nil) {
        self.goal = goal
        self.effort = effort
        self.perceivedEffort = perceivedEffort
    }

    func hasAnswered(_ question: RunGuidanceQuestion) -> Bool {
        switch question {
        case .goal: goal != nil
        case .effort: effort != nil || perceivedEffort != nil
        }
    }
}

public enum RunGuidanceTurn: Decodable, Sendable {
    case question(RunGuidanceQuestion)
    case review(RunGuidance)

    private enum CodingKeys: CodingKey { case question, feedback, nextRunSuggestion }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.question) {
            guard !fields.contains(.feedback), !fields.contains(.nextRunSuggestion) else { throw BackendIssue.integrity }
            self = .question(try fields.decode(RunGuidanceQuestion.self, forKey: .question))
        } else {
            let review = try RunGuidance(from: decoder)
            try review.validate()
            self = .review(review)
        }
    }
}

struct GuidanceMetrics: Encodable {
    struct Elevation: Encodable {
        let gainMetres: Double
        let lossMetres: Double
        let coveredActiveSeconds: Double
        let gradeAdjustedPace: GradePace?

        init(_ change: ElevationChange) {
            gainMetres = change.gainMetres
            lossMetres = change.lossMetres
            coveredActiveSeconds = change.coveredActiveSeconds
            gradeAdjustedPace = change.gradeAdjustedPace.map {
                GradePace(secondsPerKilometre: $0.secondsPerKilometre, coveredActiveSeconds: $0.coveredActiveSeconds)
            }
        }
    }

    struct GradePace: Encodable {
        let secondsPerKilometre: Double
        let coveredActiveSeconds: Double
    }

    struct Movement: Encodable {
        let movingSeconds: Double
        let coveredActiveSeconds: Double
    }

    struct HeartRate: Encodable {
        let averageBPM: Double?
        let maximumBPM: Double?
        let coveredActiveSeconds: Double
    }

    struct SplitHeartRateSummary: Encodable {
        let averageBPM: Double
        let coveredActiveSeconds: Double

        init(_ heartRate: SplitHeartRate) {
            averageBPM = heartRate.averageBPM
            coveredActiveSeconds = heartRate.coveredActiveSeconds
        }
    }

    struct Split: Encodable {
        let ordinal: Int
        let kind: String
        let distanceMetres: Double
        let activeSeconds: Double
        let unlocatedActiveSeconds: Double
        let elevation: Elevation?
        let heartRate: SplitHeartRateSummary?

        init(_ split: RunSplit, elevation: ElevationChange?, heartRate: SplitHeartRate?) {
            ordinal = split.ordinal
            switch split.kind {
            case .kilometre: kind = "kilometre"
            case .partial: kind = "partial"
            case .timeOnly: kind = "timeOnly"
            }
            distanceMetres = split.distanceMetres
            activeSeconds = split.activeSeconds
            unlocatedActiveSeconds = split.unlocatedActiveSeconds
            self.elevation = elevation.map(Elevation.init)
            self.heartRate = heartRate.map(SplitHeartRateSummary.init)
        }
    }

    let summary: BackendSummary
    let gpsCoveredActiveSeconds: Double
    let heartRate: HeartRate
    let elevation: Elevation?
    let movement: Movement?
    let totalSplits: Int
    let splits: [Split]
    let issues: [String]

    init(_ metrics: RunMetrics) {
        summary = BackendSummary(metrics.summary)
        gpsCoveredActiveSeconds = metrics.gpsCoveredActiveSeconds
        heartRate = HeartRate(averageBPM: metrics.heartRate.averageBPM, maximumBPM: metrics.heartRate.maximumBPM,
                              coveredActiveSeconds: metrics.heartRate.coveredActiveSeconds)
        elevation = metrics.elevation.map { Elevation($0.change) }
        movement = metrics.movement.map {
            Movement(movingSeconds: $0.movingSeconds, coveredActiveSeconds: $0.coveredActiveSeconds)
        }
        totalSplits = metrics.splits.count
        let selected = if totalSplits <= 24 {
            metrics.splits
        } else {
            Array(metrics.splits.prefix(12) + metrics.splits.suffix(12))
        }
        splits = selected.map {
            Split($0, elevation: metrics.elevation?.splits[$0.ordinal], heartRate: metrics.splitHeartRates[$0.ordinal])
        }
        issues = metrics.issues.map(\.rawValue).sorted()
    }
}
