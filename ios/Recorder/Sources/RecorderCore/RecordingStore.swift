import Foundation

/// Where recordings are kept. A commit is saved whole or not at all.
public protocol RecordingStore: AnyObject {
    func commit(_ batch: RecordingCommit) throws(StoreError) -> StoreReceipt
    func latest() throws(StoreError) -> RunRecord?
    func savedRuns() throws(StoreError) -> [RunRecord]
    func inspect(_ id: RunID) throws(StoreError) -> RecordingInspection
    /// Removes an exact saved revision, succeeds if it is already absent,
    /// and returns false if the stored recording does not match.
    func retireSaved(_ id: RunID, generation: UUID, revision: Int) throws(StoreError) -> Bool
}

public struct RecordingCommit: Sendable {
    public var run: RunRecord
    public var locations: [GPSObservation]
    public var heartRates: [HRObservation]
    public var events: [RecordingEvent]
    public var checkpoint: TimingCheckpoint
    public var cursor: Data?
}

public struct StoreReceipt: Sendable {
    public var gpsCount: Int
    public var hrCount: Int
    public init(gpsCount: Int, hrCount: Int) { self.gpsCount = gpsCount; self.hrCount = hrCount }
}

public enum StoreError: Error {
    /// No space is left.
    case full
    /// What is stored can't be read back.
    case damaged(cause: String)
    /// The store holds no such recording.
    case missing
    /// The recording's format can't hold what was added to it.
    case incompatibleEvidence
    /// Anything else, such as a file that can't be opened.
    case failed(cause: String)
}
