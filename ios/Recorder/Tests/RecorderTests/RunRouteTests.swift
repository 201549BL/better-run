import Foundation
import Testing
import RecorderCore

/// Where the runner was, and when, at a distance along the run.
@Suite struct RunRouteTests {
    /// North from the equator, with `metres` as the measured distance. A degree is about 111 km.
    private func segment(_ metres: [Double]) -> RouteSegment {
        var segment = RouteSegment()
        for metres in metres { segment.append(RoutePoint(latitude: metres / 100_000, longitude: 10), metresAlong: metres) }
        return segment
    }

    @Test func aPlaceBetweenTwoPointsIsOnTheLineBetweenThem() throws {
        let route = [segment([0, 100, 300])]
        #expect(try #require(route.point(at: 200)).latitude.rounded(6) == 0.002)
        #expect(try #require(route.point(at: 0)).latitude == 0)
        // Sums of many steps can end a hair past the last point.
        #expect(try #require(route.point(at: 300.1)).latitude.rounded(6) == 0.003)
        #expect(route.point(at: 310) == nil && route.point(at: -10) == nil)
        #expect([RouteSegment]().point(at: 0) == nil)
    }

    @Test func aStretchWithoutPositionsHasNoPlace() {
        // A file can measure distance through a tunnel.
        let route = [segment([0, 100]), segment([500, 600])]
        #expect(route.point(at: 300) == nil)
        #expect(route.point(at: 550) != nil)
    }

    @Test func standingStillKeepsOnePlace() throws {
        let route = [segment([0, 100, 100, 100, 200])]
        #expect(try #require(route.point(at: 100)).latitude.rounded(6) == 0.001)
        #expect(try #require(route.point(at: 150)).latitude.rounded(6) == 0.0015)
    }

    @Test func aPartOfTheRouteStartsAndEndsWhereItWasAskedTo() {
        let route = [segment([0, 100, 200]), segment([200, 300])]
        let lines = route.lines(from: 50, to: 250)
        #expect(lines.map { $0.map { ($0.latitude * 100_000).rounded() } } == [[50, 100, 200], [200, 250]])
        #expect(route.lines(from: 400, to: 500).isEmpty && route.lines(from: 100, to: 100).isEmpty)
        // Neighbouring parts meet, so the drawn line has no holes.
        #expect(route.lines(from: 0, to: 130)[0].last == route.lines(from: 130, to: 200)[0].first)
    }

    @Test func aRouteAcrossTheDateLineTakesTheShortWay() throws {
        var segment = RouteSegment()
        segment.append(RoutePoint(latitude: 0, longitude: 179.999), metresAlong: 0)
        segment.append(RoutePoint(latitude: 0, longitude: -179.999), metresAlong: 200)
        let middle = try #require([segment].point(at: 150))
        #expect(abs(middle.longitude + 179.9995) < 0.000001)
    }

    @Test func timeAtADistanceLeavesOutStops() throws {
        // 300 m in 100 s, a minute's stop, then 300 m in 100 s.
        var metres = 0.0
        let track = TrackMetrics(Track(startedAt: .distantPast, periods: [], samples: (0...260).map { second in
            if second > 0, !(101...160).contains(second) { metres += 3 }
            return .init(seconds: Double(second), distanceMetres: metres)
        }))
        #expect(try #require(track.movingSeconds(at: 150)).rounded() == 50)
        #expect(abs(try #require(track.movingSeconds(at: 450)) - 150) < 6)
        #expect(abs(try #require(track.movingSeconds(at: 600)) - 200) < 6)
        #expect(track.movingSeconds(at: 9_999) == track.movingSeconds(at: 600))
        #expect(track.movingSeconds(at: .nan) == nil)
    }

    @Test func timeAtADistanceNeverGoesBack() throws {
        var metres = 0.0
        let track = TrackMetrics(Track(startedAt: .distantPast, periods: [.init(start: 0, end: 300), .init(start: 400, end: 900)],
                                       samples: (0...900).map { second in
            metres += Double(second * 7 % 5)
            return .init(seconds: Double(second), distanceMetres: (600..<640).contains(second) ? nil : metres)
        }))
        let times = try stride(from: 0, through: metres, by: 5).map { try #require(track.movingSeconds(at: $0)) }
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 <= $1 } && times.allSatisfy { (0...800).contains($0) })
    }

    @Test func withoutDistanceThereIsNoTimeAtOne() {
        let track = TrackMetrics(Track(startedAt: .distantPast, periods: [], samples: (0...60).map { .init(seconds: Double($0), heartRate: 140) }))
        #expect(track.movingSeconds(at: 0) == nil)
    }
}

private extension Double {
    func rounded(_ places: Int) -> Double { (self * pow(10, Double(places))).rounded() / pow(10, Double(places)) }
}
