import Foundation
import Testing
@testable import RecorderCore

@Suite struct RunMetricsTests {
    private let f = MetricsFixture()

    @Test func knownGeometryUsesAllActiveTimeForPace() throws {
        var endpoint = f.gps(10, metres: 0)
        endpoint.longitude = 0.001
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 20, gps: [f.gps(0, metres: 0), endpoint]))
        let distance = try #require(metrics.summary.distanceMetres)
        #expect(abs(distance - 111.1950802335329) < 0.000001)
        #expect(metrics.summary.activeSeconds == 20)
        #expect(metrics.summary.elapsedSeconds == 20)
        #expect(abs(try #require(metrics.summary.secondsPerKilometre) - 179.8640727449076) < 0.000001)
        #expect(metrics.routeSegments.count == 1)
        #expect(metrics.routeSegments[0].points.count == 2)
        #expect(metrics.gpsCoveredActiveSeconds == 10)
        let split = try #require(metrics.splits.first)
        #expect(split.kind == .partial && split.activeSeconds == 20 && split.unlocatedActiveSeconds == 10)
    }

    @Test func kilometreCrossingInterpolatesAndConservesLeadingAndTrailingTime() throws {
        let gps = (0...8).map { f.gps(Double($0 * 15 + 5), metres: Double($0 * 150)) }
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 170, gps: gps.reversed()))
        #expect(abs(try #require(metrics.summary.distanceMetres) - 1200) < 0.000001)
        #expect(metrics.splits.count == 2)
        #expect(metrics.splits[0].kind == .kilometre)
        #expect(abs(metrics.splits[0].activeSeconds - 105) < 0.000001)
        #expect(abs(metrics.splits[0].unlocatedActiveSeconds - 5) < 0.000001)
        #expect(metrics.splits[1].kind == .partial)
        #expect(abs(metrics.splits[1].distanceMetres - 200) < 0.000001)
        #expect(abs(metrics.splits[1].activeSeconds - 65) < 0.000001)
        #expect(abs(metrics.splits[1].unlocatedActiveSeconds - 45) < 0.000001)
        #expect(abs(metrics.splits.reduce(0) { $0 + $1.activeSeconds } - 170) < 0.000001)
        #expect(abs(metrics.gpsCoveredActiveSeconds - 120) < 0.000001)
    }

    @Test func elevationFindsSustainedClimbsAndDescentsAndAllocatesThemToSplits() throws {
        let gps = (0...20).map { (index: Int) -> GPSObservation in
            let altitude = Double(100 + min(index, 20 - index) * 6)
            return f.elevationFix(Double(index * 10), metres: Double(index * 60), altitude: altitude)
        }
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 200, gps: gps))
        let elevation = try #require(metrics.elevation)
        #expect(elevation.segments.count == 1)
        #expect(elevation.segments[0].first?.metresAlong == 0)
        #expect(abs((elevation.segments[0].last?.metresAlong ?? 0) - (metrics.summary.distanceMetres ?? -1)) < 0.001)
        #expect(abs(elevation.change.gainMetres - 60) <= 6)
        #expect(abs(elevation.change.lossMetres - 60) <= 6)
        #expect(elevation.change.coveredActiveSeconds == 200)
        let first = try #require(elevation.splits[1])
        let last = try #require(elevation.splits[2])
        #expect(first.gainMetres > first.lossMetres)
        #expect(last.gainMetres == 0 && last.lossMetres > 0)
        #expect(abs(first.lossMetres + last.lossMetres - elevation.change.lossMetres) < 0.000001)
    }

    @Test func aGentleClimbKeepsItsFullHeight() throws {
        // 1 m up for every 60 m along: each step is smaller than the 3 m altitude error.
        let gps: [GPSObservation] = (0...160).map { step in
            let climbed = Double(min(step, 160 - step)) / 2
            return f.elevationFix(Double(step * 10), metres: Double(step * 30), altitude: 100 + climbed)
        }
        let change = try #require(RunMetricsCalculator.calculate(f.inspection(duration: 1600, gps: gps)).elevation?.change)
        #expect(abs(change.gainMetres - 40) <= 1 && abs(change.lossMetres - 40) <= 1)
    }

    @Test func altitudeNoiseOnTheFlatIsNotClimbing() throws {
        let noise = [0, 1.4, -1.2, 0.8]
        let gps: [GPSObservation] = (0...160).map { step in
            f.elevationFix(Double(step * 10), metres: Double(step * 30), altitude: 100 + noise[step % 4])
        }
        let change = try #require(RunMetricsCalculator.calculate(f.inspection(duration: 1600, gps: gps)).elevation?.change)
        #expect(change.gainMetres == 0 && change.lossMetres == 0)
    }

    @Test func aRecordingsTrackGivesTheSameRun() throws {
        let steps = (0...60).filter { !(20...24).contains($0) }
        let gps: [GPSObservation] = steps.map { step in
            f.elevationFix(Double(step * 10), metres: Double(step * 30), altitude: Double(100 + step))
        }
        let hr: [HRObservation] = (0...600).map { second in f.packet(Double(second), UInt8(140 + second / 100)) }
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: [f.interval(0, 300), f.interval(400, 600)], gps: gps, hr: hr))
        let track = try #require(metrics.track)
        let drawn = TrackMetrics(track)
        #expect(track.periods == [.init(start: 0, end: 300), .init(start: 400, end: 600)])
        #expect(drawn.activeSeconds == metrics.summary.activeSeconds)
        #expect(drawn.routeSegments.map(\.points) == metrics.routeSegments.map(\.points))
        #expect(drawn.splits.count == metrics.splits.count)
        for (drawn, original) in zip(drawn.splits, metrics.splits) {
            #expect(abs(drawn.distanceMetres - original.distanceMetres) < 0.001 && abs(drawn.activeSeconds - original.activeSeconds) < 0.001)
        }
        #expect(drawn.bestEfforts.map(\.benchmark) == metrics.bestEfforts.map(\.benchmark))
        #expect(abs((drawn.splitHeartRates[1]?.averageBPM ?? 0) - (metrics.splitHeartRates[1]?.averageBPM ?? 1)) < 1)
    }

    @Test func aTreadmillRunUsesItsOwnDistance() {
        let track = Track(startedAt: f.date(0), periods: [], samples: (0...100).map { step -> Track.Sample in
            Track.Sample(seconds: Double(step * 4), distanceMetres: Double(step * 12), heartRate: 150)
        })
        let drawn = TrackMetrics(track)
        #expect(drawn.routeSegments.isEmpty)
        #expect(drawn.splits.map { $0.distanceMetres.rounded() } == [1000, 200])
        #expect(drawn.heartRateChart?.axis == .metres && drawn.heartRateChart?.lines.count == 1)
    }

    @Test func impossibleTrackValuesAreSkipped() {
        let drawn = TrackMetrics(Track(startedAt: f.date(0), periods: [.init(start: 5, end: 1), .init(start: .nan, end: 4)], samples: [
            .init(seconds: .infinity, distanceMetres: 1), .init(seconds: 0, distanceMetres: 50, heartRate: .nan),
            .init(seconds: 1, distanceMetres: 10), .init(seconds: 1, distanceMetres: 1e12), .init(seconds: 2, distanceMetres: .infinity),
            .init(seconds: 3, altitudeMetres: .nan, distanceMetres: 14),
        ]))
        #expect(drawn.splits.reduce(0) { $0 + $1.distanceMetres } < 20)
        #expect(TrackMetrics(Track(startedAt: f.date(0), periods: [], samples: [])).splits.isEmpty)
    }

    @Test func elevationKeepsPausesAndUnreliableFixesOutOfClimbTotals() throws {
        let gps = [
            f.elevationFix(0, metres: 0, altitude: 100),
            f.elevationFix(10, metres: 70, altitude: 101),
            f.elevationFix(20, metres: 140, altitude: 100),
            f.elevationFix(30, metres: 160, altitude: 130),
            f.elevationFix(40, metres: 200, altitude: 200),
            f.elevationFix(50, metres: 270, altitude: 201),
            f.elevationFix(60, metres: 320, altitude: 590, accuracy: 0),
            f.elevationFix(70, metres: 370, altitude: 240),
            f.elevationFix(80, metres: 440, altitude: 240),
        ]
        let intervals = [f.interval(0, 20), f.interval(40, 80)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: intervals, gps: gps))
        let elevation = try #require(metrics.elevation)
        #expect(metrics.routeSegments.count == 2)
        #expect(elevation.segments.count == 3)
        #expect(elevation.change.gainMetres == 0 && elevation.change.lossMetres == 0)
        #expect(elevation.change.coveredActiveSeconds == 40)
        #expect(elevation.change.gradeAdjustedPace == nil)
        #expect(RunMetricsCalculator.calculate(f.inspection(duration: 20, gps: [gps[6]])).elevation == nil)
    }

    @Test func movingTimeUsesOnlySupportedGPSAndRejectsApparentDriftWhenPhoneReportsNoMotion() throws {
        let edges = [
            RunDistanceEdge(start: 0, end: 5, distance: 12, segment: 0, observedStart: 0, observedEnd: 5, speed: 0),
            RunDistanceEdge(start: 5, end: 10, distance: 12, segment: 0, observedStart: 5, observedEnd: 10, speed: nil),
            RunDistanceEdge(start: 20, end: 25, distance: 0, segment: 1, observedStart: 20, observedEnd: 25, speed: nil),
        ]
        let result = try #require(RunPerformance.movement(edges))
        #expect(result.movingSeconds == 5 && result.stoppedSeconds == 10 && result.coveredActiveSeconds == 15)
        #expect(RunPerformance.movement([]) == nil)
    }

    @Test func bestEffortsKeepElapsedStopsAndRejectDisconnectedStretches() throws {
        let edges = [
            RunDistanceEdge(start: 0, end: 40, distance: 200, segment: 0, observedStart: 0, observedEnd: 40, speed: nil),
            RunDistanceEdge(start: 40, end: 60, distance: 200, segment: 0, observedStart: 40, observedEnd: 60, speed: nil),
            RunDistanceEdge(start: 60, end: 90, distance: 0, segment: 0, observedStart: 60, observedEnd: 90, speed: nil),
            RunDistanceEdge(start: 90, end: 130, distance: 400, segment: 0, observedStart: 90, observedEnd: 130, speed: nil),
            RunDistanceEdge(start: 130, end: 180, distance: 200, segment: 0, observedStart: 130, observedEnd: 180, speed: nil),
            RunDistanceEdge(start: 180, end: 210, distance: 300, segment: 1, observedStart: 200, observedEnd: 230, speed: nil),
        ]
        let results = RunPerformance.bestEfforts(edges)
        #expect(results.map(\.benchmark) == [.metres400, .metres800, .kilometre])
        #expect(results.map(\.elapsedSeconds) == [40, 130, 180])
    }

    @Test func fullKilometreWithTrailingTimeGetsATimeOnlySplit() throws {
        let gps = (0...10).map { f.gps(Double($0 * 10), metres: Double($0 * 100)) }
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 130, gps: gps))
        #expect(metrics.splits.count == 2)
        #expect(metrics.splits[0].kind == .kilometre)
        #expect(abs(metrics.splits[0].activeSeconds - 100) < 0.000001)
        #expect(metrics.splits[1].kind == .timeOnly)
        #expect(abs(metrics.splits[1].activeSeconds - 30) < 0.000001)
        #expect(metrics.splits[1].distanceMetres == 0)
        #expect(metrics.splits[1].secondsPerKilometre == nil)
    }

    @Test func stationarySupportDiffersFromMissingDistance() throws {
        let empty = RunMetricsCalculator.calculate(f.inspection(duration: 30))
        let single = RunMetricsCalculator.calculate(f.inspection(duration: 30, gps: [f.gps(0, metres: 0)]))
        let stationary = RunMetricsCalculator.calculate(f.inspection(duration: 30, gps: [f.gps(0, metres: 0), f.gps(10, metres: 0)]))
        #expect(empty.summary.distanceMetres == nil && single.summary.distanceMetres == nil)
        #expect(stationary.summary.distanceMetres == 0)
        #expect(stationary.summary.secondsPerKilometre == nil)
        #expect(empty.splits.count == 1 && stationary.splits.count == 1)
        #expect(empty.splits[0].kind == .timeOnly && stationary.splits[0].kind == .timeOnly)
        #expect(empty.splits[0].activeSeconds == 30 && empty.splits[0].unlocatedActiveSeconds == 30)
        #expect(stationary.splits[0].activeSeconds == 30 && stationary.splits[0].unlocatedActiveSeconds == 20)
        #expect(stationary.issues.contains(.insufficientDistance))
    }

    @Test func pausesExcludeRawEvidenceAndNeverConnectIntervals() throws {
        let intervals = [f.interval(0, 10), f.interval(20, 30)]
        let gps = [f.gps(0, metres: 0), f.gps(10, metres: 50), f.gps(15, metres: 700),
                   f.gps(20, metres: 1000), f.gps(30, metres: 1050)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: intervals, gps: gps))
        #expect(abs(try #require(metrics.summary.distanceMetres) - 100) < 0.000001)
        #expect(metrics.summary.activeSeconds == 20 && metrics.summary.elapsedSeconds == 30)
        #expect(metrics.routeSegments.count == 2)
        #expect(metrics.gpsCoveredActiveSeconds == 20)
        #expect(metrics.splits[0].activeSeconds == 20 && metrics.splits[0].unlocatedActiveSeconds == 0)
    }

    @Test func rejectedAccuracyAndLongGapsBreakThePath() throws {
        let gps = [f.gps(0, metres: 0), f.gps(5, metres: 20), f.gps(10, metres: 30, accuracy: 31),
                   f.gps(15, metres: 40), f.gps(20, metres: 60), f.gps(40, metres: 80), f.gps(45, metres: 100)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 50, gps: gps))
        #expect(abs(try #require(metrics.summary.distanceMetres) - 60) < 0.000001)
        #expect(metrics.routeSegments.count == 3 && metrics.gpsCoveredActiveSeconds == 15)
        #expect(metrics.splits[0].activeSeconds == 50 && metrics.splits[0].unlocatedActiveSeconds == 35)
        #expect(metrics.issues.contains(.rejectedGPS) && metrics.issues.contains(.locationGap))
    }

    @Test func conflictingSameTimeFixesBreakContinuityWhileDuplicatesCoalesce() throws {
        let first = f.gps(0, metres: 0)
        let gps = [first, first, f.gps(5, metres: 20, id: "a"), f.gps(5, metres: 40, id: "b"),
                   f.gps(10, metres: 50), f.gps(15, metres: 100)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 20, gps: gps))
        let reversed = RunMetricsCalculator.calculate(f.inspection(duration: 20, gps: gps.reversed()))
        #expect(abs(try #require(metrics.summary.distanceMetres) - 50) < 0.000001)
        #expect(metrics.summary.distanceMetres == reversed.summary.distanceMetres)
        #expect(metrics.routeSegments.count == 1 && metrics.routeSegments[0].points.count == 2)
        #expect(metrics.gpsCoveredActiveSeconds == 5 && metrics.issues.contains(.rejectedGPS))
        let duplicates = RunMetricsCalculator.calculate(f.inspection(duration: 10,
            gps: [first, first, f.gps(10, metres: 100), f.gps(10, metres: 100, id: "copy")]))
        #expect(abs(try #require(duplicates.summary.distanceMetres) - 100) < 0.000001)
        #expect(duplicates.routeSegments[0].points.count == 2)
    }

    @Test func impossibleSpeedRejectsThePointInsteadOfReconnectingThroughIt() throws {
        let gps = [f.gps(0, metres: 0), f.gps(5, metres: 1000), f.gps(10, metres: 20), f.gps(15, metres: 40)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 20, gps: gps))
        #expect(abs(try #require(metrics.summary.distanceMetres) - 20) < 0.000001)
        #expect(metrics.routeSegments[0].points.count == 2 && metrics.gpsCoveredActiveSeconds == 5)
        #expect(metrics.issues.contains(.rejectedGPS))
    }

    @Test func invalidCoordinatesAccuracyAndDuplicateIDsCannotBridge() {
        var invalid = f.gps(5, metres: 50)
        invalid.latitude = .nan
        var input = f.inspection(duration: 20, gps: [f.gps(0, metres: 0), invalid, f.gps(10, metres: 100)])
        #expect(RunMetricsCalculator.calculate(input).summary.distanceMetres == nil)
        for accuracy in [-1, Double.nan, .infinity] {
            invalid = f.gps(5, metres: 50, accuracy: accuracy)
            input.locations[1] = invalid
            #expect(RunMetricsCalculator.calculate(input).summary.distanceMetres == nil)
        }
        input.locations = [f.gps(0, metres: 0), f.gps(5, metres: 40, id: "collision"),
                           f.gps(10, metres: 80, id: "collision"), f.gps(15, metres: 120)]
        let collision = RunMetricsCalculator.calculate(input)
        #expect(collision.summary.distanceMetres == nil && collision.issues.contains(.invalidEvidence))
    }

    @Test func exactPolicyBoundariesAndTheDateLineRemainSupported() throws {
        let boundary = RunMetricsCalculator.calculate(f.inspection(duration: 15,
            gps: [f.gps(0, metres: 0, accuracy: 30), f.gps(15, metres: 180, accuracy: 30)]))
        #expect(abs(try #require(boundary.summary.distanceMetres) - 180) < 0.000001)
        #expect(boundary.gpsCoveredActiveSeconds == 15 && !boundary.issues.contains(.rejectedGPS))
        var first = f.gps(0, metres: 0)
        var last = f.gps(10, metres: 0)
        first.longitude = 179.9995
        last.longitude = -179.9995
        let crossing = RunMetricsCalculator.calculate(f.inspection(duration: 10, gps: [first, last]))
        #expect(abs(try #require(crossing.summary.distanceMetres) - 111.1950802335329) < 0.000001)
        #expect(crossing.routeSegments[0].points.count == 2)
    }

    @Test func gpsErrorsAndReceiptEpochChangesBreakEdges() throws {
        let gps = [f.gps(0, metres: 0), f.gps(5, metres: 50), f.gps(10, metres: 100)]
        let error = RunMetricsCalculator.calculate(f.inspection(duration: 10, gps: gps, events: [f.event(3, .gpsError)]))
        #expect(abs(try #require(error.summary.distanceMetres) - 50) < 0.000001)
        #expect(error.gpsCoveredActiveSeconds == 5)
        var input = f.inspection(duration: 10, gps: gps)
        input.locations[1].delivered.epoch = f.otherEpoch
        input.locations[2].delivered.epoch = f.otherEpoch
        input.run.checkpoint.epoch = f.otherEpoch
        let epoch = RunMetricsCalculator.calculate(input)
        #expect(abs(try #require(epoch.summary.distanceMetres) - 50) < 0.000001)
        #expect(epoch.gpsCoveredActiveSeconds == 5)
    }

    @Test func ambiguousClockRetainsTimeAndExcludesItsSensorMembership() throws {
        let intervals = [f.interval(0, 7200, seconds: 10, ambiguous: true), f.interval(7210, 7220)]
        let gps = [f.gps(0, metres: 0), f.gps(5, metres: 50), f.gps(7210, metres: 100), f.gps(7220, metres: 200)]
        let hr = [f.packet(0, 100), f.packet(7210, 150)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: intervals, gps: gps, hr: hr))
        #expect(metrics.summary.activeSeconds == 20 && metrics.summary.elapsedSeconds == nil)
        #expect(abs(try #require(metrics.summary.distanceMetres) - 100) < 0.000001)
        #expect(metrics.clockAmbiguousActiveSeconds == 10 && metrics.gpsCoveredActiveSeconds == 10)
        #expect(metrics.splits[0].activeSeconds == 20 && metrics.splits[0].unlocatedActiveSeconds == 10)
        #expect(metrics.heartRate.coveredActiveSeconds == 5 && metrics.heartRate.averageBPM == 150)
        #expect(metrics.heartRate.coverageFraction == 0.25)
        #expect(metrics.issues.contains(.ambiguousClock))
    }

    @Test func overlappingMembershipExcludesBothCopiesOfTheAmbiguousTime() throws {
        let intervals = [f.interval(0, 20), f.interval(10, 30)]
        let gps = [f.gps(0, metres: 0), f.gps(5, metres: 50), f.gps(15, metres: 100),
                   f.gps(25, metres: 150), f.gps(30, metres: 200)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: intervals, gps: gps, hr: [f.legacy(0, 30, 120)]))
        #expect(metrics.summary.activeSeconds == 40 && metrics.summary.elapsedSeconds == nil)
        #expect(abs(try #require(metrics.summary.distanceMetres) - 100) < 0.000001)
        #expect(metrics.gpsCoveredActiveSeconds == 10 && metrics.clockAmbiguousActiveSeconds == 20)
        #expect(metrics.heartRate.coveredActiveSeconds == 20)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [0, 30])
        #expect(metrics.splits.reduce(0) { $0 + $1.activeSeconds } == 40)
        let crossing = RunMetricsCalculator.calculate(f.inspection(intervals: intervals,
            gps: [f.gps(8, metres: 0), f.gps(22, metres: 100)]))
        #expect(crossing.summary.distanceMetres == nil)
    }

    @Test func sharedIntervalEndpointsHaveAmbiguousMembership() {
        let intervals = [f.interval(0, 10), f.interval(10, 20)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: intervals,
            gps: [f.gps(0, metres: 0), f.gps(10, metres: 50), f.gps(20, metres: 100)], hr: [f.packet(10, 150)]))
        #expect(metrics.summary.distanceMetres == nil)
        #expect(metrics.heartRate.coveredActiveSeconds == 0)
        #expect(metrics.splits[0].activeSeconds == 20)
    }

    @Test func inconsistentTimingKeepsAuthoritativeDurationWithoutInventingAllocations() throws {
        var input = f.inspection(duration: 20, gps: [f.gps(0, metres: 0), f.gps(10, metres: 100)], hr: [f.packet(0, 150)])
        input.run.activeSeconds = 99
        let metrics = RunMetricsCalculator.calculate(input)
        #expect(metrics.summary.activeSeconds == 99)
        #expect(abs(try #require(metrics.summary.distanceMetres) - 100) < 0.000001)
        #expect(metrics.summary.secondsPerKilometre == nil && metrics.splits.isEmpty)
        #expect(metrics.gpsCoveredActiveSeconds == 0 && metrics.heartRate.coveredActiveSeconds == 0)
        #expect(metrics.heartRate.averageBPM == nil && metrics.heartRate.maximumBPM == nil)
        #expect(metrics.issues.contains(.invalidTiming))
        #expect(metrics.liveSummary(matching: f.snapshot(input.run, seconds: 100)) == nil)
        for invalid in [-1, Double.nan, .infinity] {
            input.run.activeSeconds = invalid
            let result = RunMetricsCalculator.calculate(input)
            #expect(result.summary.activeSeconds == nil && result.summary.secondsPerKilometre == nil)
            #expect(result.splits.isEmpty && result.heartRate.coverageFraction == nil)
            #expect(result.issues.contains(.invalidTiming))
        }
    }

    @Test func invalidIntervalsNeverProvideTimingOrHideAmbiguousMembership() {
        for invalid in [-1, Double.nan, .infinity] {
            var input = f.inspection(intervals: [f.interval(0, 20), f.interval(5, 15)],
                gps: [f.gps(0, metres: 0), f.gps(10, metres: 100), f.gps(20, metres: 200)], hr: [f.packet(0, 150)])
            input.run.activeSeconds = 30
            input.run.intervals[1].seconds = invalid
            let result = RunMetricsCalculator.calculate(input)
            #expect(result.summary.activeSeconds == 30 && result.summary.distanceMetres == nil)
            #expect(result.splits.isEmpty && result.heartRate.coveredActiveSeconds == 0)
            #expect(result.issues.contains(.invalidTiming))
        }
        var input = f.inspection(duration: 10, gps: [f.gps(0, metres: 0), f.gps(10, metres: 100)])
        input.run.intervals[0].end = f.date(-1)
        #expect(RunMetricsCalculator.calculate(input).issues.contains(.invalidTiming))
        input.run.intervals[0].end = Date(timeIntervalSinceReferenceDate: .nan)
        let unknownBoundary = RunMetricsCalculator.calculate(input)
        #expect(unknownBoundary.summary.distanceMetres == nil && unknownBoundary.splits.isEmpty)
        input = f.inspection(duration: 10, gps: [f.gps(0, metres: 0), f.gps(10, metres: 100)], hr: [f.legacy(0, 10, 120)])
        input.run.activeSeconds -= 0.0000001
        let rounding = RunMetricsCalculator.calculate(input)
        #expect(rounding.gpsCoveredActiveSeconds <= input.run.activeSeconds)
        #expect(rounding.heartRate.coverageFraction == 1)
        #expect(rounding.splits.reduce(0) { $0 + $1.activeSeconds } == input.run.activeSeconds)
    }

    @Test func intervalDatesMapProportionallyToMonotonicSeconds() throws {
        let intervals = [f.interval(0, 10, seconds: 12)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: intervals,
            gps: [f.gps(0, metres: 0), f.gps(10, metres: 100)], hr: [f.legacy(0, 5, 120)]))
        #expect(metrics.summary.activeSeconds == 12 && metrics.summary.elapsedSeconds == 10)
        #expect(abs(try #require(metrics.summary.secondsPerKilometre) - 120) < 0.000001)
        #expect(metrics.gpsCoveredActiveSeconds == 12 && metrics.splits[0].activeSeconds == 12)
        #expect(metrics.heartRate.coveredActiveSeconds == 6)
        let point = RunMetricsCalculator.calculate(f.inspection(intervals: intervals, hr: [f.packet(0, 120)]))
        #expect(point.heartRate.coveredActiveSeconds == 5)
    }

    @Test func committedOpenIntervalAndRecoveryTailEndAtCheckpoint() throws {
        var input = f.inspection(duration: 10,
            gps: [f.gps(0, metres: 0), f.gps(10, metres: 100), f.gps(12, metres: 120)],
            hr: [f.packet(8, 130), f.packet(12, 180)])
        input.run.intervals[0].end = nil
        input.run.endedAt = nil
        input.run.state = .recording
        let open = RunMetricsCalculator.calculate(input)
        #expect(abs(try #require(open.summary.distanceMetres) - 100) < 0.000001)
        #expect(open.summary.activeSeconds == 10 && open.summary.elapsedSeconds == nil)
        #expect(open.heartRate.coveredActiveSeconds == 2 && open.heartRate.maximumBPM == 130)
        input.run.intervals[0].end = f.date(10)
        input.run.endedAt = f.date(10)
        input.run.state = .interrupted
        input.events = [f.event(1000, .init(rawValue: "interrupted"))]
        let recovered = RunMetricsCalculator.calculate(input)
        #expect(recovered.summary.distanceMetres == open.summary.distanceMetres)
        #expect(recovered.summary.activeSeconds == 10 && recovered.summary.elapsedSeconds == 10)
    }

    @Test func aRunInProgressHasItsPaceSoFar() throws {
        var input = f.inspection(duration: 200, gps: (0...20).map { f.gps(Double($0 * 10), metres: Double($0 * 30)) })
        input.run.intervals[0].end = nil
        input.run.endedAt = nil
        input.run.state = .recording
        let metrics = RunMetricsCalculator.calculate(input)
        let chart = try #require(metrics.paceChart)
        #expect(chart.axis == .metres && abs(chart.length - 600) < 0.001)
        #expect(chart.averages.allSatisfy { abs(($0 ?? 0) - 1_000.0 / 3) < 0.1 })
        #expect(metrics.distanceMeasuredAt == f.date(200))
        #expect(metrics.paceWhenMeasured == metrics.summary.secondsPerKilometre)
    }

    @Test func losingGPSKeepsThePaceFromWhenItWasLastMeasured() throws {
        let gps = (0...10).map { f.gps(Double($0 * 10), metres: Double($0 * 30)) }
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 400, gps: gps))
        #expect(metrics.distanceMeasuredAt == f.date(100))
        #expect(abs(try #require(metrics.paceWhenMeasured) - 1_000.0 / 3) < 0.001)
        #expect(abs(try #require(metrics.summary.secondsPerKilometre) - 4_000.0 / 3) < 0.001)
    }

    @Test func withoutDistanceNothingWasMeasured() {
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 60, gps: [f.gps(0, metres: 0)]))
        #expect(metrics.paceChart == nil && metrics.distanceMeasuredAt == nil && metrics.paceWhenMeasured == nil)
    }

    @Test func everyPointOfTheRouteKnowsItsDistance() throws {
        let gps = [0, 10, 20, 50, 60].map { f.gps(Double($0), metres: Double($0 * 3)) }
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 60, gps: gps))
        // The 30 seconds without a fix add neither a line nor any distance.
        let along = metrics.routeSegments.map { $0.metresAlong.map { $0.rounded() } }
        #expect(along == [[0, 30, 60], [60, 90]])
        #expect(try #require(TrackMetrics(#require(metrics.track)).routeSegments.map { $0.metresAlong.map { $0.rounded() } }) == along)
    }

    @Test func savedEventDoesNotMoveFrozenElapsedBoundary() {
        var input = f.inspection(duration: 10, events: [f.event(100, .init(rawValue: "saved"))])
        #expect(RunMetricsCalculator.calculate(input).summary.elapsedSeconds == 10)
        input.events.append(f.event(5, .wallClockChanged))
        #expect(RunMetricsCalculator.calculate(input).summary.elapsedSeconds == nil)
        input.events = []
        input.run.endedAt = f.date(-1)
        #expect(RunMetricsCalculator.calculate(input).summary.elapsedSeconds == nil)
    }

    @Test func bluetoothWeightsRepresentedSupportAndStopsAtInvalidPacketsAndDisconnects() throws {
        let hr = [f.packet(0, 100), f.packet(2, 140), f.packet(6, nil), f.packet(9, 200)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 20, hr: hr, events: [f.event(12, .bluetoothUnavailable)]))
        #expect(metrics.heartRate.coveredActiveSeconds == 9)
        #expect(abs(try #require(metrics.heartRate.averageBPM) - 1360.0 / 9) < 0.000001)
        #expect(metrics.heartRate.maximumBPM == 200 && metrics.heartRate.coverageFraction == 0.45)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [0, 2, 9])
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [2, 6, 12])
        #expect(metrics.heartRate.spans.map(\.segment) == [0, 0, 1])
        #expect(metrics.heartRate.spans.allSatisfy { $0.provenance == .bluetoothPhoneReceipt })
    }

    @Test func invalidPacketAtTheSameTimeDominatesAValidPacket() {
        let hr = [f.packet(0, 100), f.packet(2, 180, id: "valid"), f.packet(2, nil, id: "invalid"), f.packet(8, 140)]
        let forward = RunMetricsCalculator.calculate(f.inspection(duration: 20, hr: hr))
        let reverse = RunMetricsCalculator.calculate(f.inspection(duration: 20, hr: hr.reversed()))
        #expect(forward.heartRate.coveredActiveSeconds == 7)
        #expect(forward.heartRate.spans.map(\.endActiveSeconds) == [2, 13])
        #expect(forward.heartRate.maximumBPM == 140)
        #expect(reverse.heartRate.averageBPM == forward.heartRate.averageBPM)
        #expect(reverse.heartRate.coveredActiveSeconds == 7)
    }

    @Test func bluetoothSupportNeverExtendsAcrossPauseOrItsFiveSecondCap() {
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: [f.interval(0, 10), f.interval(20, 30)],
            hr: [f.packet(8, 100), f.packet(20, 150), f.packet(27, 170)]))
        #expect(metrics.heartRate.coveredActiveSeconds == 10)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [8, 10, 17])
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [10, 15, 20])
        #expect(metrics.heartRate.spans.map(\.segment) == [0, 1, 2])
        #expect(metrics.heartRate.coverageFraction == 0.5)
    }

    @Test func aKnownEpochBoundaryStopsSupportEvenWithoutANewPacket() {
        var input = f.inspection(duration: 12, hr: [f.packet(0, 100), f.packet(4, 150, epoch: f.otherEpoch)])
        input.events = [f.event(3, .init(rawValue: "interrupted"), epoch: f.otherEpoch)]
        input.run.checkpoint.epoch = f.otherEpoch
        let metrics = RunMetricsCalculator.calculate(input)
        #expect(metrics.heartRate.coveredActiveSeconds == 8)
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [3, 9])
        #expect(metrics.heartRate.spans.map(\.segment) == [0, 1])
    }

    @Test func contradictoryReceiptUTCAndUptimeCannotCreateHeartRateCoverage() {
        let bad = HRObservation(id: "bad-clock", packet: Data([0, 150]),
                                delivered: TimeMark(utc: f.date(2), uptime: 120, epoch: f.epoch), source: f.source)
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 10, hr: [f.packet(0, 100), bad]))
        #expect(metrics.heartRate.coveredActiveSeconds == 0 && metrics.heartRate.averageBPM == nil)
        #expect(metrics.heartRate.maximumBPM == nil && metrics.heartRate.spans.isEmpty)
        #expect(metrics.summary.activeSeconds == 10 && metrics.summary.elapsedSeconds == nil)
        #expect(metrics.issues.contains(.invalidEvidence) && metrics.issues.contains(.ambiguousClock))
    }

    @Test func receiptClockReversalAtInvalidPacketRemovesSupport() {
        let invalid = HRObservation(id: "invalid-after-valid", packet: Data([0]),
            delivered: TimeMark(utc: f.date(1.5), uptime: 103, epoch: f.epoch), source: f.source)
        var input = f.inspection(intervals: [f.interval(0, 10, seconds: 11.5)],
            hr: [f.packet(2, 100), invalid])
        input.run.checkpoint.uptime = 111.5
        let metrics = RunMetricsCalculator.calculate(input)
        #expect(metrics.heartRate.coveredActiveSeconds == 0)
        #expect(metrics.heartRate.averageBPM == nil)
        #expect(metrics.heartRate.spans.isEmpty)
        #expect(metrics.issues.contains(.ambiguousClock))
    }

    @Test func receiptClockReversalAtUnavailableEventRemovesSupport() {
        let unavailable = RecordingEvent(at: TimeMark(utc: f.date(1.5), uptime: 103, epoch: f.epoch),
            kind: .bluetoothUnavailable)
        var input = f.inspection(intervals: [f.interval(0, 10, seconds: 11.5)],
            hr: [f.packet(2, 100)], events: [unavailable])
        input.run.checkpoint.uptime = 111.5
        let metrics = RunMetricsCalculator.calculate(input)
        #expect(metrics.heartRate.coveredActiveSeconds == 0)
        #expect(metrics.heartRate.averageBPM == nil)
        #expect(metrics.heartRate.spans.isEmpty)
        #expect(metrics.issues.contains(.ambiguousClock))
    }

    @Test func receiptClockInflationAtInvalidPacketKeepsMonotonicSupportBound() {
        let invalid = HRObservation(id: "invalid-after-valid", packet: Data([0]),
            delivered: TimeMark(utc: f.date(3.5), uptime: 102.5, epoch: f.epoch), source: f.source)
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 10,
            hr: [f.packet(2, 100), invalid]))
        #expect(metrics.heartRate.coveredActiveSeconds == 0.5)
        #expect(metrics.heartRate.averageBPM == 100)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [2])
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [2.5])
        #expect(!metrics.issues.contains(.ambiguousClock))
    }

    @Test func receiptClockInflationAtUnavailableEventKeepsMonotonicSupportBound() {
        let unavailable = RecordingEvent(at: TimeMark(utc: f.date(3.5), uptime: 102.5, epoch: f.epoch),
            kind: .bluetoothUnavailable)
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 10,
            hr: [f.packet(2, 100)], events: [unavailable]))
        #expect(metrics.heartRate.coveredActiveSeconds == 0.5)
        #expect(metrics.heartRate.averageBPM == 100)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [2])
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [2.5])
        #expect(!metrics.issues.contains(.ambiguousClock))
    }

    @Test func capturedConcurrentClockSamplingPreservesHealthyMetrics() throws {
        // This replays real-clock-inspection.json from the 2026-11-01 M2 review.
        // The production clock supplied every timestamp; GPS and BPM are synthetic.
        let captured = #"""
        {
          "run": {
            "id": {"value": "F651A4F8-B3EC-4302-B87C-8CE75E94B2D0"},
            "generation": "62557E96-706F-4055-A5B4-9AD2728A796C",
            "state": "saved", "formatVersion": 2, "revision": 1,
            "startedAt": 1793546176.326641, "endedAt": 1793546176.381495,
            "localOffsetSeconds": 0, "appVersion": "review",
            "activeSeconds": 0.054851083317771554,
            "heartRate": {"source": {"_0": {
              "device": "00000000-0000-0000-0000-000000000003",
              "id": "bluetooth:00000000-0000-0000-0000-000000000003", "name": "Belt"
            }}},
            "intervals": [{"start": 1793546176.326641, "end": 1793546176.381495,
              "seconds": 0.054851083317771554, "clockAmbiguous": false}],
            "checkpoint": {"utc": 1793546176.381495, "uptime": 381959.605512125,
              "epoch": "62557E96-706F-4055-A5B4-9AD2728A796C"}
          },
          "locations": [
            {"id": "real-clock-gps-0", "latitude": 0, "longitude": 0, "horizontalAccuracy": 5,
              "observedAt": 1793546176.326641,
              "delivered": {"utc": 1793546176.326641, "uptime": 381959.5506610417,
                "epoch": "62557E96-706F-4055-A5B4-9AD2728A796C"}},
            {"id": "real-clock-gps-1", "latitude": 0, "longitude": 0, "horizontalAccuracy": 5,
              "observedAt": 1793546176.381495,
              "delivered": {"utc": 1793546176.381495, "uptime": 381959.605512125,
                "epoch": "62557E96-706F-4055-A5B4-9AD2728A796C"}}
          ],
          "heartRates": [{"id": "real-clock-packet",
            "delivered": {"utc": 1793546176.326707, "uptime": 381959.5507238334,
              "epoch": "62557E96-706F-4055-A5B4-9AD2728A796C"},
            "evidence": {"kind": "bluetoothReceipt", "packet": "AGQ="},
            "source": {"device": "00000000-0000-0000-0000-000000000003",
              "id": "bluetooth:00000000-0000-0000-0000-000000000003", "name": "Belt"}}],
          "events": [{"id": "8C6EC6D1-4916-45F6-ADCE-731851342AA4", "kind": "diagnostic", "detail": "",
            "at": {"utc": 1793546176.326706, "uptime": 381959.550723875,
              "epoch": "62557E96-706F-4055-A5B4-9AD2728A796C"}}],
          "checkpoints": []
        }
        """#
        let input = try RecordingInspection(json: Data(captured.utf8))
        let original = try input.json()
        var withoutDiagnostic = input
        withoutDiagnostic.events = []
        let baseline = RunMetricsCalculator.calculate(withoutDiagnostic)
        let metrics = RunMetricsCalculator.calculate(input)
        #expect(abs(baseline.heartRate.coveredActiveSeconds - 0.054785044925515905) < 0.000001)
        #expect(metrics.heartRate.coveredActiveSeconds == baseline.heartRate.coveredActiveSeconds)
        #expect(metrics.heartRate.averageBPM == 100)
        #expect(metrics.summary.distanceMetres == 0)
        #expect(metrics.gpsCoveredActiveSeconds == input.run.activeSeconds)
        #expect(metrics.summary.elapsedSeconds == baseline.summary.elapsedSeconds)
        #expect(!metrics.issues.contains(.ambiguousClock))
        #expect(try input.json() == original)
    }

    @Test func reversedBluetoothCutoffRetainsGPSAndLaterHeartRateInTheSameEpoch() {
        let invalid = HRObservation(id: "invalid-after-valid", packet: Data([0]),
            delivered: TimeMark(utc: f.date(1.5), uptime: 103, epoch: f.epoch), source: f.source)
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 10,
            gps: [f.gps(0, metres: 0), f.gps(10, metres: 0)],
            hr: [f.packet(2, 100), invalid, f.packet(4, 150)]))
        #expect(metrics.heartRate.coveredActiveSeconds == 5)
        #expect(metrics.heartRate.averageBPM == 150)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [4])
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [9])
        #expect(metrics.summary.distanceMetres == 0 && metrics.gpsCoveredActiveSeconds == 10)
        #expect(metrics.issues.contains(.ambiguousClock))
    }

    @Test func packetsBeforeEarlierCutoffUTCStayUnknownUntilRecovery() {
        let unavailable = RecordingEvent(at: TimeMark(utc: f.date(3.5), uptime: 102, epoch: f.epoch),
            kind: .bluetoothUnavailable)
        let invalid = HRObservation(id: "invalid-before-valid", packet: Data([0]),
            delivered: TimeMark(utc: f.date(2.5), uptime: 102.5, epoch: f.epoch), source: f.source)
        let hr = [invalid, f.packet(3, 100), f.packet(4, 150)]
        let forward = RunMetricsCalculator.calculate(f.inspection(duration: 10, hr: hr, events: [unavailable]))
        let reversed = RunMetricsCalculator.calculate(f.inspection(duration: 10, hr: hr.reversed(), events: [unavailable]))
        #expect(forward.heartRate.coveredActiveSeconds == 5)
        #expect(forward.heartRate.averageBPM == 150)
        #expect(forward.heartRate.spans.map(\.startActiveSeconds) == [4])
        #expect(forward.heartRate.spans.map(\.endActiveSeconds) == [9])
        #expect(reversed.heartRate.coveredActiveSeconds == forward.heartRate.coveredActiveSeconds)
        #expect(reversed.heartRate.averageBPM == forward.heartRate.averageBPM)
        #expect(forward.issues.contains(.ambiguousClock))
    }

    @Test func competingBluetoothCutoffsUseReceiptOrderAndKeepLaterSupport() throws {
        let unavailable = RecordingEvent(at: TimeMark(utc: f.date(3.5), uptime: 102.5, epoch: f.epoch),
            kind: .bluetoothUnavailable)
        let invalid = HRObservation(id: "invalid-after-unavailable", packet: Data([0]),
            delivered: TimeMark(utc: f.date(3), uptime: 103, epoch: f.epoch), source: f.source)
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 10,
            hr: [invalid, f.packet(4, 200), f.packet(2, 100)], events: [unavailable]))
        #expect(metrics.heartRate.coveredActiveSeconds == 5.5)
        #expect(abs(try #require(metrics.heartRate.averageBPM) - 1050.0 / 5.5) < 0.000001)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [2, 4])
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [2.5, 9])
        #expect(metrics.issues.contains(.ambiguousClock))
    }

    @Test func monotonicCutoffBoundsExpandedActiveProjection() throws {
        let invalid = HRObservation(id: "invalid-after-valid", packet: Data([0]),
            delivered: TimeMark(utc: f.date(3.5), uptime: 102.5, epoch: f.epoch), source: f.source)
        let metrics = RunMetricsCalculator.calculate(f.inspection(intervals: [f.interval(0, 10, seconds: 12)],
            hr: [f.packet(2, 100), invalid]))
        #expect(abs(metrics.heartRate.coveredActiveSeconds - 0.5) < 0.000001)
        let span = try #require(metrics.heartRate.spans.first)
        #expect(abs(span.startActiveSeconds - 2.4) < 0.000001)
        #expect(abs(span.endActiveSeconds - 2.9) < 0.000001)
        #expect(!metrics.issues.contains(.ambiguousClock))
    }

    @Test func activeBoundaryCanEndSupportBeforeTheMonotonicCutoff() {
        let invalid = HRObservation(id: "invalid-after-valid", packet: Data([0]),
            delivered: TimeMark(utc: f.date(3.5), uptime: 102.5, epoch: f.epoch), source: f.source)
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 2.25, hr: [f.packet(2, 100), invalid]))
        #expect(metrics.heartRate.coveredActiveSeconds == 0.25)
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [2.25])
        #expect(!metrics.issues.contains(.ambiguousClock))
    }

    @Test func equalUptimeForwardUTCKeepsOnlyTheLaterPacketSupport() {
        let later = HRObservation(id: "later", packet: Data([0, 200]),
            delivered: TimeMark(utc: f.date(3.5), uptime: 102, epoch: f.epoch), source: f.source)
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 10, hr: [f.packet(2, 100), later]))
        #expect(metrics.heartRate.coveredActiveSeconds == 5)
        #expect(metrics.heartRate.averageBPM == 200)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [3.5])
        #expect(!metrics.issues.contains(.ambiguousClock))
    }

    @Test func sameUTCPacketsUseLatestReceiptWithoutInputOrderDependence() {
        let duplicate = HRObservation(id: "duplicate", packet: Data([0, 100]),
            delivered: TimeMark(utc: f.date(2), uptime: 102.25, epoch: f.epoch), source: f.source)
        let invalid = HRObservation(id: "invalid-after-valid", packet: Data([0]),
            delivered: TimeMark(utc: f.date(3.5), uptime: 102.5, epoch: f.epoch), source: f.source)
        let hr = [f.packet(2, 100), duplicate, invalid]
        let forward = RunMetricsCalculator.calculate(f.inspection(duration: 10, hr: hr))
        let reversed = RunMetricsCalculator.calculate(f.inspection(duration: 10, hr: hr.reversed()))
        #expect(forward.heartRate.coveredActiveSeconds == 0.25)
        #expect(forward.heartRate.spans.map(\.endActiveSeconds) == [2.25])
        #expect(reversed.heartRate.coveredActiveSeconds == forward.heartRate.coveredActiveSeconds)
        #expect(!forward.issues.contains(.ambiguousClock))
    }

    @Test func legacyOverlapCoalescesIdenticalValuesAndExcludesConflictingCoverage() throws {
        let hr = [f.legacy(0, 10, 100), f.legacy(5, 15, 100), f.legacy(8, 18, 150), f.legacy(20, 20, 120)]
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 30, hr: hr))
        #expect(metrics.heartRate.coveredActiveSeconds == 16)
        #expect(abs(try #require(metrics.heartRate.averageBPM) - 1850.0 / 16) < 0.000001)
        #expect(metrics.heartRate.maximumBPM == 150)
        #expect(metrics.heartRate.spans.map(\.startActiveSeconds) == [0, 15, 20])
        #expect(metrics.heartRate.spans.map(\.endActiveSeconds) == [8, 18, 25])
        #expect(metrics.heartRate.spans.allSatisfy { $0.provenance == .healthKitInterval })
        #expect(metrics.issues.contains(.invalidEvidence))
    }

    @Test func maximumRequiresSupportedDurationAndLegacyProvenanceSurvivesBluetoothNames() {
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 10,
            hr: [f.legacy(0, 5, 100), f.legacy(1, 4, 250), f.packet(10, 240)]))
        #expect(metrics.heartRate.coveredActiveSeconds == 2)
        #expect(metrics.heartRate.averageBPM == 100 && metrics.heartRate.maximumBPM == 100)
        #expect(metrics.heartRate.spans.allSatisfy { $0.provenance == .healthKitInterval })
        let boundaryOnly = RunMetricsCalculator.calculate(f.inspection(duration: 10, hr: [f.packet(10, 240)]))
        #expect(boundaryOnly.heartRate.averageBPM == nil && boundaryOnly.heartRate.maximumBPM == nil)
    }

    @Test func onlyTheSelectedSourceContributesAndGPSOnlyHasNoHeartRate() {
        let other = CaptureSource(id: "another-source", name: "Other")
        var input = f.inspection(duration: 20, hr: [f.packet(0, 100), f.packet(2, 220, source: other)])
        let metrics = RunMetricsCalculator.calculate(input)
        #expect(metrics.heartRate.coveredActiveSeconds == 5 && metrics.heartRate.averageBPM == 100)
        input.run.heartRate = .gpsOnly
        let gpsOnly = RunMetricsCalculator.calculate(input)
        #expect(gpsOnly.heartRate.spans.isEmpty && gpsOnly.heartRate.averageBPM == nil)
        #expect(gpsOnly.heartRate.coveredActiveSeconds == 0 && gpsOnly.issues.contains(.noHeartRate))
    }

    @Test func duplicatePacketsDoNotAddCoverageAndConflictingIDsStopSupport() {
        let first = f.packet(0, 100)
        var input = f.inspection(duration: 20, hr: [first, first, f.packet(2, 140, id: "collision"),
                                                  f.packet(4, 180, id: "collision"), f.packet(8, 120)])
        let metrics = RunMetricsCalculator.calculate(input)
        #expect(metrics.heartRate.coveredActiveSeconds == 7)
        #expect(metrics.heartRate.maximumBPM == 120 && metrics.issues.contains(.invalidEvidence))
        input.heartRates = [first, first]
        #expect(RunMetricsCalculator.calculate(input).heartRate.coveredActiveSeconds == 5)
    }

    @Test func liveProjectionRequiresExactIdentityAndFiniteNondecreasingTime() throws {
        let input = f.inspection(duration: 10, gps: [f.gps(0, metres: 0), f.gps(10, metres: 100)], hr: [f.packet(0, 120)])
        let metrics = RunMetricsCalculator.calculate(input)
        let live = try #require(metrics.liveSummary(matching: f.snapshot(input.run, seconds: 15)))
        #expect(live.activeSeconds == 15 && live.source == metrics.source)
        #expect(live.distanceMetres == metrics.summary.distanceMetres)
        #expect(abs(try #require(live.secondsPerKilometre) - 150) < 0.000001)
        #expect(metrics.summary.activeSeconds == 10 && metrics.gpsCoveredActiveSeconds == 10)
        #expect(metrics.heartRate.coveredActiveSeconds == 5 && metrics.splits[0].activeSeconds == 10)
        #expect(metrics.liveSummary(matching: f.snapshot(input.run, seconds: 10)) != nil)
        for invalid in [9, Double.nan, .infinity, -1] {
            #expect(metrics.liveSummary(matching: f.snapshot(input.run, seconds: invalid)) == nil)
        }
        var snapshot = f.snapshot(input.run, seconds: 15)
        snapshot.run?.revision += 1
        #expect(metrics.liveSummary(matching: snapshot) == nil)
        snapshot = f.snapshot(input.run, seconds: 15)
        snapshot.run?.generation = f.otherEpoch
        #expect(metrics.liveSummary(matching: snapshot) == nil)
        snapshot = f.snapshot(input.run, seconds: 15)
        snapshot.run?.id = RunID(f.otherEpoch)
        #expect(metrics.liveSummary(matching: snapshot) == nil)
        snapshot.run = nil
        #expect(metrics.liveSummary(matching: snapshot) == nil)
    }

    @Test func emptyZeroDurationHasNoInventedValues() {
        let metrics = RunMetricsCalculator.calculate(f.inspection(duration: 0))
        #expect(metrics.summary.activeSeconds == 0 && metrics.summary.elapsedSeconds == 0)
        #expect(metrics.summary.distanceMetres == nil && metrics.summary.secondsPerKilometre == nil)
        #expect(metrics.routeSegments.isEmpty && metrics.splits.isEmpty)
        #expect(metrics.heartRate.averageBPM == nil && metrics.heartRate.maximumBPM == nil)
        #expect(metrics.heartRate.coverageFraction == nil && metrics.heartRate.coveredActiveSeconds == 0)
    }

    @Test func calculationPreservesRawEvidenceAndConservationAcrossGapPatterns() throws {
        for offset in 0..<12 {
            let gps = (0...30).map { index in
                f.gps(Double(index * 5), metres: Double(index * 35), accuracy: (index + offset) % 7 == 0 ? 80 : 5)
            }
            let hr = (0...30).map { index in f.packet(Double(index * 5), (index + offset) % 6 == 0 ? nil : 120) }
            let input = f.inspection(duration: 170, gps: gps.reversed(), hr: hr.reversed())
            let original = try input.json()
            let metrics = RunMetricsCalculator.calculate(input)
            #expect(try input.json() == original)
            #expect(abs(metrics.splits.reduce(0) { $0 + $1.activeSeconds } - 170) < 0.000001)
            #expect(abs(metrics.splits.reduce(0) { $0 + $1.distanceMetres } - (metrics.summary.distanceMetres ?? 0)) < 0.000001)
            #expect(abs(metrics.splits.reduce(0) { $0 + $1.unlocatedActiveSeconds } + metrics.gpsCoveredActiveSeconds - 170) < 0.000001)
            #expect((0...170).contains(metrics.gpsCoveredActiveSeconds))
            #expect((0...170).contains(metrics.heartRate.coveredActiveSeconds))
            #expect((0...1).contains(try #require(metrics.heartRate.coverageFraction)))
            #expect(metrics.splits.allSatisfy { $0.unlocatedActiveSeconds >= 0 && $0.unlocatedActiveSeconds <= $0.activeSeconds })
            #expect(zip(metrics.heartRate.spans, metrics.heartRate.spans.dropFirst()).allSatisfy { $0.endActiveSeconds <= $1.startActiveSeconds })
        }
    }
}

private struct MetricsFixture {
    let epoch = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let otherEpoch = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    let source = CaptureSource.bluetooth(peripheral: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, name: "Belt")

    func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }
    func mark(_ seconds: Double, epoch: UUID? = nil) -> TimeMark {
        TimeMark(utc: date(seconds), uptime: 100 + seconds, epoch: epoch ?? self.epoch)
    }
    func interval(_ start: Double, _ end: Double, seconds: Double? = nil, ambiguous: Bool = false) -> ActiveInterval {
        ActiveInterval(start: date(start), end: date(end), seconds: seconds ?? (end - start), clockAmbiguous: ambiguous)
    }
    func gps(_ seconds: Double, metres: Double, accuracy: Double = 5, id: String? = nil) -> GPSObservation {
        GPSObservation(id: id ?? "gps-\(seconds)", observedAt: date(seconds), delivered: mark(seconds),
                       latitude: 0, longitude: metres / 6_371_008.8 * 180 / .pi, horizontalAccuracy: accuracy)
    }
    func elevationFix(_ seconds: Double, metres: Double, altitude: Double, accuracy: Double = 3) -> GPSObservation {
        var fix = gps(seconds, metres: metres)
        fix.altitude = altitude
        fix.verticalAccuracy = accuracy
        return fix
    }
    func packet(_ seconds: Double, _ bpm: UInt8?, id: String? = nil, epoch: UUID? = nil, source: CaptureSource? = nil) -> HRObservation {
        HRObservation(id: id ?? "hr-\(seconds)", packet: bpm.map { Data([0, $0]) } ?? Data([0]),
                      delivered: mark(seconds, epoch: epoch), source: source ?? self.source)
    }
    func legacy(_ start: Double, _ end: Double, _ bpm: Double) -> HRObservation {
        let id = "legacy-\(start)-\(end)-\(bpm)"
        return HRObservation(id: id, sampleID: epoch, start: date(start), end: date(end), bpm: bpm,
                             delivered: mark(end), source: source)
    }
    func event(_ seconds: Double, _ kind: RecordingEvent.Kind, epoch: UUID? = nil) -> RecordingEvent {
        RecordingEvent(at: mark(seconds, epoch: epoch), kind: kind)
    }
    func inspection(duration: Double, gps: [GPSObservation] = [], hr: [HRObservation] = [], events: [RecordingEvent] = []) -> RecordingInspection {
        inspection(intervals: [interval(0, duration)], gps: gps, hr: hr, events: events)
    }
    func inspection(intervals: [ActiveInterval], gps: [GPSObservation] = [], hr: [HRObservation] = [], events: [RecordingEvent] = []) -> RecordingInspection {
        let end = intervals.last?.end ?? date(0)
        let run = RunRecord(id: RunID(epoch), generation: epoch, state: .saved, startedAt: date(0), endedAt: end,
                            localOffsetSeconds: 0, appVersion: "test", heartRate: .source(source),
                            activeSeconds: intervals.reduce(0) { $0 + $1.seconds }, intervals: intervals,
                            checkpoint: mark(end.timeIntervalSince(date(0))), revision: 7)
        return RecordingInspection(run: run, locations: gps, heartRates: hr, events: events, checkpoints: [], cursor: nil)
    }
    func snapshot(_ run: RunRecord, seconds: Double) -> RecorderSnapshot {
        RecorderSnapshot(run: run, liveActiveSeconds: seconds, gpsCount: 0, hrCount: 0, lastGPS: nil, lastHR: nil,
                         pendingCount: 0, lastCommit: nil, lastPersistenceDelay: 0, worstPersistenceDelay: 0,
                         largestCheckpointSpacing: 0, issue: nil, captureStop: nil)
    }
}
