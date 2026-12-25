import Foundation
import RuneContract
import Testing

/// Rust reads the same files in `rune-app/src/model.rs`.
@Suite struct RuneContractTests {
    @Test func recordStatsMatchTheSample() throws {
        try expect(.recordStats(.init(activeTime: .init(text: "0:31:07", size: 25), pace: .init(text: "5:12 /km", size: 21.5),
                                      distance: .init(text: "5.98 km", size: 25), labelSize: 12, labelLineHeight: 14.25,
                                      valueSize: 25, valueLineHeight: 29.75)), matches: "ios-record-stats")
    }

    @Test func recordSplitsMatchTheSample() throws {
        try expect(.recordSplits([.init(ordinal: 5, pace: "5:09 /km", progress: 1, partial: false),
                                  .init(ordinal: 6, pace: "5:21 /km", progress: 0.75, partial: true)]), matches: "ios-record-splits")
    }

    private func expect(_ screen: RuneScreen, matches sample: String) throws {
        let folder = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../../rune-app/contract").standardizedFileURL
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("\(sample).json"))) as? NSDictionary
        let sent = try JSONSerialization.jsonObject(with: screen.json()) as? NSDictionary
        #expect(sent != nil && sent == expected)
    }
}
