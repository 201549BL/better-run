import Foundation

public struct RecorderSnapshot: Sendable {
    public var run: RunRecord?
    public var liveActiveSeconds: Double
    public var gpsCount: Int
    public var hrCount: Int
    public var lastGPS: GPSObservation?
    public var lastHR: HRObservation?
    public var pendingCount: Int
    public var lastCommit: Date?
    public var lastPersistenceDelay: Double
    public var worstPersistenceDelay: Double
    public var largestCheckpointSpacing: Double
    /// What keeps the latest part of the run from being saved. Nil again once it is saved.
    public var issue: RecordingIssue?
    /// Set until the run resumes.
    public var captureStop: CaptureStop?
}

public enum RecordingIssue: Sendable {
    /// The last save failed. The recorder keeps what it holds, and tries again at the next checkpoint.
    case notSaved(StoreError)
    /// Capture stopped, and what it left hasn't been saved yet.
    case captureStopped(CaptureStop)
    /// The last readings couldn't be collected, so the run can't be closed yet.
    case notCollected(any Error)
}

public struct CurrentRecordingRead: Sendable {
    public let inspection: RecordingInspection
    public let status: RecorderSnapshot
}

public enum RecorderError: Error {
    /// The run's state doesn't allow this.
    case invalidState
    /// Too many readings wait to be saved. The ones offered are not taken.
    case backlogFull
    /// Capture stopped, and what it left has to be saved before the run continues.
    case unsaved
    /// It belongs to a capture that has ended.
    case staleCallback
}
