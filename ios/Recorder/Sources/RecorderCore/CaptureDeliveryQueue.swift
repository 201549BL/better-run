import Foundation

@MainActor
public final class CaptureDeliveryQueue {
    private struct Batch {
        var locations: [GPSObservation]
        var heartRates: [HRObservation]
        var cursor: Data?
    }
    private var batches: [UUID: [Batch]] = [:]
    private var delivery: (id: UUID, task: Task<Void, Error>)?

    public init() {}

    public var queuedObservationCount: Int {
        batches.values.flatMap { $0 }.reduce(0) { $0 + $1.locations.count + $1.heartRates.count }
    }
    public var queuedPacketBytes: Int {
        batches.values.flatMap { $0 }.flatMap(\.heartRates).reduce(0) { $0 + ($1.packet?.count ?? 0) }
    }
    @discardableResult
    public func enqueue(locations: [GPSObservation] = [], heartRates: [HRObservation] = [], cursor: Data? = nil, generation: UUID) -> Bool {
        batches[generation, default: []].append(Batch(locations: locations, heartRates: heartRates, cursor: cursor))
        return queuedObservationCount >= 1_000 || queuedPacketBytes >= 1_048_576
    }

    public func locationCount(generation: UUID) -> Int {
        batches[generation, default: []].reduce(0) { $0 + $1.locations.count }
    }

    // A successful durable drain commits every queued batch for this generation. Failures retain the batch and cursor for retry.
    public func drain(to recorder: Recorder, generation: UUID, durably: Bool = false) async throws {
        let previous = delivery?.task
        let id = UUID()
        let task = Task {
            _ = try? await previous?.value
            while var batch = self.batches[generation]?.first {
                let isPrefix = durably && batch.locations.count + batch.heartRates.count > Recorder.pendingObservationLimit
                if isPrefix {
                    batch.locations = Array(batch.locations.prefix(Recorder.pendingObservationLimit))
                    batch.heartRates = Array(batch.heartRates.prefix(Recorder.pendingObservationLimit - batch.locations.count))
                    batch.cursor = nil
                }
                do {
                    try await recorder.ingest(locations: batch.locations, heartRates: batch.heartRates, cursor: batch.cursor, generation: generation)
                } catch RecorderError.backlogFull where durably {
                    try await recorder.checkpoint()
                    try await recorder.ingest(locations: batch.locations, heartRates: batch.heartRates, cursor: batch.cursor, generation: generation)
                }
                if durably { try await recorder.checkpoint() }
                if isPrefix {
                    self.batches[generation]?[0].locations.removeFirst(batch.locations.count)
                    self.batches[generation]?[0].heartRates.removeFirst(batch.heartRates.count)
                } else {
                    self.batches[generation]?.removeFirst()
                }
                if self.batches[generation]?.isEmpty == true { self.batches.removeValue(forKey: generation) }
            }
        }
        delivery = (id, task)
        defer { if delivery?.id == id { delivery = nil } }
        try await task.value
    }
}
