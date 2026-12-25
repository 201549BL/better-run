import Foundation
import Testing
import RecorderCore

@Suite struct RunChartTests {
    /// A run at 3 m/s with a sample every second.
    private func run(seconds: Int, heartRate: (Int) -> Double? = { _ in nil }, altitude: (Double) -> Double? = { _ in nil },
                     stop: Range<Int> = 0..<0, distance: Bool = true) -> TrackMetrics {
        var metres = 0.0
        return TrackMetrics(Track(startedAt: Date(timeIntervalSince1970: 1_800_000_000), periods: [], samples: (0...seconds).map { second in
            if second > 0, !stop.contains(second) { metres += 3 }
            return Track.Sample(seconds: Double(second), altitudeMetres: altitude(metres), distanceMetres: distance ? metres : nil,
                                heartRate: heartRate(second))
        }))
    }

    @Test func everyChartOfARunHasTheSameStepsAndReachesBothEnds() throws {
        let run = run(seconds: 2_700, heartRate: { 150 + Double($0 % 7) }, altitude: { 50 + $0 / 100 })
        let charts = try [#require(run.heartRateChart), #require(run.paceChart), #require(run.elevationChart)]
        for chart in charts {
            #expect(chart.axis == .metres && abs(chart.length - 8_100) < 0.001 && chart.averages.count == 60)
            let line = try #require(chart.lines.first)
            #expect(chart.lines.count == 1)
            #expect(line.first?.position == 0 && abs((line.last?.position ?? 0) - 8_100) < 0.001)
            // The drawn curve needs every point to be further along than the last.
            #expect(zip(line, line.dropFirst()).allSatisfy { $0.position < $1.position })
        }
        #expect(charts[1].averages.allSatisfy { abs(($0 ?? 0) - 1_000.0 / 3) < 0.001 })
        let climb = charts[2].reading(at: 4_050)
        #expect(abs((climb.value ?? 0) - (50 + climb.position / 100)) < 1)
    }

    @Test func aSilentBeltLeavesAGap() throws {
        let chart = try #require(run(seconds: 2_700, heartRate: { (900..<1_200).contains($0) ? nil : 150 }).heartRateChart)
        #expect(chart.lines.count == 2)
        // The last reading before the gap still counts for ten seconds.
        #expect(chart.reading(at: 3_150).value == nil)
        #expect(chart.reading(at: 2_000).value == 150 && chart.reading(at: 5_000).value == 150)
        #expect(chart.lines[0].allSatisfy { $0.position < 2_850 } && chart.lines[1].allSatisfy { $0.position > 3_500 })
    }

    @Test func missingAltitudesLeaveAGap() throws {
        let chart = try #require(run(seconds: 2_700, altitude: { (3_000..<4_000).contains($0) ? nil : 80 }).elevationChart)
        #expect(chart.lines.count == 2 && chart.reading(at: 3_500).value == nil)
    }

    @Test func aStopChangesNeitherThePaceNorTheOrderOfPoints() throws {
        let run = run(seconds: 2_700, heartRate: { (1_000..<1_300).contains($0) ? 100 : 160 }, stop: 1_000..<1_300)
        #expect(try #require(run.paceChart).averages.allSatisfy { abs(($0 ?? 0) - 1_000.0 / 3) < 2 })
        let line = try #require(run.heartRateChart?.lines.first)
        #expect(zip(line, line.dropFirst()).allSatisfy { $0.position < $1.position })
        #expect(try #require(line.map(\.value).min()) < 110)
    }

    @Test func aFasterStretchShowsWhereItWasRun() throws {
        var metres = 0.0
        let track = Track(startedAt: .distantPast, periods: [], samples: (0...1_000).map { second in
            if second > 0 { metres += second > 500 ? 4 : 2 }
            return .init(seconds: Double(second), distanceMetres: metres)
        })
        let pace = try #require(TrackMetrics(track).paceChart)
        #expect(abs((pace.reading(at: 500).value ?? 0) - 500) < 0.001)
        #expect(abs((pace.reading(at: 2_000).value ?? 0) - 250) < 0.001)
    }

    @Test func withoutDistanceHeartRateIsDrawnByTime() throws {
        let run = run(seconds: 600, heartRate: { _ in 140 }, distance: false)
        let chart = try #require(run.heartRateChart)
        #expect(chart.axis == .activeSeconds && chart.length == 600 && chart.averages == Array(repeating: 140, count: 20))
        #expect(run.paceChart == nil && run.elevationChart == nil)
    }

    @Test func nothingMeasuredGivesNoChart() {
        #expect(run(seconds: 600).heartRateChart == nil)
        #expect(RunChart(altitudes: [], metres: 1_000) == nil)
        #expect(RunChart(altitudes: [[(0, 10), (500, 20)]], metres: 0) == nil)
        #expect(RunChart(altitudes: [[(0, 10), (500, 20)]], metres: .nan) == nil)
    }

    @Test func positionsOutsideTheRunGiveItsEnds() throws {
        let chart = try #require(RunChart(altitudes: [[(0, 10), (1_000, 20)]], metres: 1_000))
        #expect(chart.reading(at: -50).position == chart.reading(at: 0).position)
        #expect(chart.reading(at: 9_999).position == chart.reading(at: 999).position)
    }
}
