#if BETTER_RUN_RUNE
import Foundation

enum RuneSurface: String, Encodable {
    case account, recordCompact, recordSplits
}

struct RuneRecordStats: Encodable {
    let activeTime: String
    let pace: String
    let distance: String
    let labelSize: Double
    let valueSize: Double
    let valueSizes: [Double]
    let labelLineHeight: Double
    let valueLineHeight: Double
}

struct RuneSplit: Encodable {
    let ordinal: Int
    let pace: String
    let progress: Double
    let partial: Bool
}

struct RuneSurfaceSnapshot: Encodable {
    let surface: RuneSurface
    var recordStats: RuneRecordStats?
    var recentSplits: [RuneSplit]?

    func encode() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)) ?? Data()
    }
}
#endif
