import Foundation

public protocol CaptureDriver: Sendable {
    func start(run: RunRecord, cursor: Data?) async throws
    func stop(at: Date, generation: UUID) async
    // Drain retained delivered observations for this generation, or throw so saving stays incomplete.
    func drain(generation: UUID) async throws
}

public struct NoCaptureDriver: CaptureDriver {
    public init() {}
    public func start(run: RunRecord, cursor: Data?) async throws {}
    public func stop(at: Date, generation: UUID) async {}
    public func drain(generation: UUID) async throws {}
}

/// Why the recorder stopped taking readings during a run. What came before is kept.
public enum CaptureStop: Equatable, Sendable {
    /// Too many readings wait to reach the recorder.
    case queueFull
    /// Too many readings wait to be saved.
    case unsavedLimit
    /// The recorder couldn't take a reading.
    case deliveryFailed(cause: String)
}
