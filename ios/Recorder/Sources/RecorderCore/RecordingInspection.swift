import Foundation

public struct TimingCheckpoint: Codable, Sendable {
    public var at: TimeMark
    public var state: RunState
    public var activeSeconds: Double
}

/// Everything a recording holds.
public struct RecordingInspection: Codable, Sendable {
    public var run: RunRecord
    public var locations: [GPSObservation]
    public var heartRates: [HRObservation]
    public var events: [RecordingEvent]
    public var checkpoints: [TimingCheckpoint]
    public var cursor: Data?
    public init(run: RunRecord, locations: [GPSObservation], heartRates: [HRObservation], events: [RecordingEvent], checkpoints: [TimingCheckpoint], cursor: Data?) {
        self.run = run; self.locations = locations; self.heartRates = heartRates
        self.events = events; self.checkpoints = checkpoints; self.cursor = cursor
    }
    public func activity(at date: Date) -> String {
        if run.intervals.contains(where: { $0.clockAmbiguous && date >= min($0.start, $0.end ?? date) && date <= max($0.start, $0.end ?? date) }) { return "clock ambiguous" }
        return run.intervals.contains(where: { !$0.clockAmbiguous && date >= $0.start && ($0.end == nil || date < $0.end!) }) ? "active" : "outside active interval"
    }
    public func json() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(self)
    }
    /// Reads what `json()` writes.
    public init(json: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        self = try decoder.decode(RecordingInspection.self, from: json)
    }
    private enum CodingKeys: String, CodingKey { case run, locations, heartRates, events, checkpoints, cursor }
    public func encode(to encoder: any Encoder) throws {
        guard run.canHold(heartRates) else {
            throw EncodingError.invalidValue(heartRates, .init(codingPath: encoder.codingPath, debugDescription: "Belt readings need recording format 2."))
        }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(run, forKey: .run); try values.encode(locations, forKey: .locations)
        try values.encode(heartRates, forKey: .heartRates); try values.encode(events, forKey: .events)
        try values.encode(checkpoints, forKey: .checkpoints); try values.encodeIfPresent(cursor, forKey: .cursor)
    }
}
