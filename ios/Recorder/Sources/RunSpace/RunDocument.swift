import CryptoKit
import Foundation
import RecorderCore
import TrackFiles

/// A recorded run in the shared format: its activity record and the FIT file that goes with it.
public struct RunDocument: Sendable {
    public internal(set) var activity: ActivityRecord
    public let file: Data
    /// Whether the file holds everything the recording could place in time. After a clock change it may not.
    public let isComplete: Bool

    public init(_ inspection: RecordingInspection, metrics: RunMetrics? = nil, now: Date = .now) throws {
        let metrics = metrics ?? RunMetricsCalculator.calculate(inspection), run = inspection.run
        isComplete = metrics.track != nil && metrics.clockAmbiguousActiveSeconds == 0
        let track = metrics.track ?? Track(startedAt: run.startedAt, periods: run.intervals.map {
            .init(start: $0.start.timeIntervalSince(run.startedAt), end: ($0.end ?? run.checkpoint.utc).timeIntervalSince(run.startedAt))
        }.filter { (0...31 * 86_400).contains($0.start) && (0...31 * 86_400).contains($0.end) }, samples: [])
        activity = ActivityRecord(describing: inspection, metrics: metrics, track: track, now: now)
        file = try FITFile.write(track, summary: TrackSummary(
            elapsed: Double(activity.elapsedTime ?? 0), movingSeconds: activity.movingTime.map(Double.init),
            distanceMetres: metrics.summary.distanceMetres, gainMetres: metrics.elevation?.change.gainMetres,
            lossMetres: metrics.elevation?.change.lossMetres, averageBPM: metrics.heartRate.averageBPM,
            maximumBPM: metrics.heartRate.maximumBPM, utcOffsetSeconds: run.localOffsetSeconds,
            laps: zip(activity.laps ?? [], metrics.splits).map { lap, split in
                .init(start: Double(lap.startOffsetMs ?? 0) / 1_000, elapsed: Double(lap.elapsedTimeMs) / 1_000, active: split.activeSeconds,
                      distanceMetres: split.distanceMetres, averageBPM: metrics.splitHeartRates[split.ordinal]?.averageBPM)
            }))
        activity.sources = [.init(service: ActivityRecord.betterRun,
                                  file: .init(ref: .init(link: PreparedRun.cid(file)), mimeType: Self.mimeType, size: file.count),
                                  originalFileSha256: PreparedRun.hex(SHA256.hash(data: file)))]
    }

    static let mimeType = "application/vnd.ant.fit"
}

/// A run's track file, read and ready to draw or share.
public struct RunFile: Sendable {
    public let data: Data
    public let format: TrackFile
    public let track: Track

    public init(_ data: Data) throws {
        guard let format = TrackFile(data) else { throw TrackFileError.unreadable }
        self.data = data
        self.format = format
        track = try TrackFile.read(data)
    }

    /// Converts the recording an early build saved, so it opens like any other run.
    init(recording: Data) throws { try self.init(RunDocument(Self.inspection(recording)).file) }

    static func inspection(_ recording: Data) throws -> RecordingInspection {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(RecordingInspection.self, from: recording)
    }
}
