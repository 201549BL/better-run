import Foundation

/// What the iPhone app asks Rune to draw. `rune-app/src/model.rs` reads the same JSON.
/// The samples in `rune-app/contract` are checked on both sides, so a field can't change on one only.
public enum RuneScreen: Encodable, Equatable, Sendable {
    case recordStats(RuneRecordStats)
    case recordSplits([RuneSplit])

    private enum CodingKeys: String, CodingKey { case screen, stats, splits }
    private enum Name: String, Encodable { case recordStats, recordSplits }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .recordStats(let stats):
            try values.encode(Name.recordStats, forKey: .screen)
            try values.encode(stats, forKey: .stats)
        case .recordSplits(let splits):
            try values.encode(Name.recordSplits, forKey: .screen)
            try values.encode(splits, forKey: .splits)
        }
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }
}

/// Sizes are in points, measured with the fonts SwiftUI would use.
public struct RuneRecordStats: Encodable, Equatable, Sendable {
    public let activeTime: Value
    public let pace: Value
    public let distance: Value
    public let labelSize: Double
    public let labelLineHeight: Double
    public let valueSize: Double
    public let valueLineHeight: Double

    public struct Value: Encodable, Equatable, Sendable {
        public let text: String
        /// Smaller than `valueSize` when the text is too wide for its column.
        public let size: Double
        public init(text: String, size: Double) { self.text = text; self.size = size }
    }

    public init(activeTime: Value, pace: Value, distance: Value, labelSize: Double, labelLineHeight: Double,
                valueSize: Double, valueLineHeight: Double) {
        self.activeTime = activeTime; self.pace = pace; self.distance = distance
        self.labelSize = labelSize; self.labelLineHeight = labelLineHeight
        self.valueSize = valueSize; self.valueLineHeight = valueLineHeight
    }
}

public struct RuneSplit: Encodable, Equatable, Sendable {
    public let ordinal: Int
    public let pace: String
    /// How much of the kilometre is covered, from 0 to 1.
    public let progress: Double
    /// The kilometre the runner is on.
    public let partial: Bool
    public init(ordinal: Int, pace: String, progress: Double, partial: Bool) {
        self.ordinal = ordinal; self.pace = pace; self.progress = progress; self.partial = partial
    }
}
