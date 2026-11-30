import Foundation

public struct CurrentRecordingRead: Sendable {
    public let inspection: RecordingInspection
    public let status: RecorderSnapshot
}

public protocol SavedRecordingRetirement: RecordingStore {
    /// Removes an exact saved revision, succeeds if it is already absent,
    /// and returns false if the stored recording does not match.
    func retireSaved(_ id: RunID, generation: UUID, revision: Int) throws -> Bool
}
