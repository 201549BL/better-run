import Foundation
import RecorderCore
import Testing

/// A run recorded and exported by the Android app in an emulator, with one pause. Android's tests read the same file.
@Suite struct AndroidExportTests {
    private let export = URL(fileURLWithPath: #filePath)
        .appendingPathComponent("../../../../../rune-app/contract/android-export.json").standardizedFileURL

    @Test func theIPhoneReadsAndMeasuresARunFromAndroid() throws {
        let recording = try RecordingInspection(json: Data(contentsOf: export))
        #expect(recording.run.state == .saved)
        #expect(recording.locations.count == 22)
        #expect(recording.events.map(\.kind.rawValue) == ["recording", "pause", "resume", "reviewing", "saved"])

        // Worked out from the file with the haversine formula, outside this code.
        let metrics = RunMetricsCalculator.calculate(recording)
        #expect(abs(try #require(metrics.summary.activeSeconds) - 18.874385) < 0.001)
        #expect(abs(try #require(metrics.summary.distanceMetres) - 63.937171) < 0.001)
        #expect(abs(try #require(metrics.summary.elapsedSeconds) - 22.546) < 0.001)
        #expect(metrics.routeSegments.count == 2)
        #expect(metrics.issues.isDisjoint(with: [.ambiguousClock, .invalidEvidence]))
    }
}
