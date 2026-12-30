/// A stretch of the route without a gap, and how far along the run each of its points is.
public struct RouteSegment: Sendable {
    public private(set) var points: [RoutePoint] = []
    /// Measured distance from the start of the run. It never goes down, and a GPS gap adds nothing.
    public private(set) var metresAlong: [Double] = []

    public init() {}

    public mutating func append(_ point: RoutePoint, metresAlong metres: Double) {
        points.append(point)
        metresAlong.append(max(metres, metresAlong.last ?? 0))
    }

    /// Only for a distance inside the segment.
    fileprivate func point(at metres: Double) -> RoutePoint {
        let next = metresAlong.firstIndex(atLeast: metres)
        guard next < points.count else { return points[points.count - 1] }
        guard next > 0, metresAlong[next] > metresAlong[next - 1] else { return points[next] }
        let start = points[next - 1], end = points[next]
        let share = (metres - metresAlong[next - 1]) / (metresAlong[next] - metresAlong[next - 1])
        // The shorter way round, so a route across the date line stays in one piece.
        let east = (end.longitude - start.longitude).remainder(dividingBy: 360)
        return RoutePoint(latitude: start.latitude + (end.latitude - start.latitude) * share,
                          longitude: (start.longitude + east * share).remainder(dividingBy: 360))
    }
}

extension [RouteSegment] {
    /// Distances are sums of many steps, so two that mean the same place can differ a little.
    private static var tolerance: Double { 0.5 }

    /// Where the runner was after some distance, or nil if no position was measured there.
    public func point(at metres: Double) -> RoutePoint? {
        for segment in self {
            guard let first = segment.metresAlong.first, let last = segment.metresAlong.last,
                  metres >= first - Self.tolerance, metres <= last + Self.tolerance else { continue }
            return segment.point(at: metres)
        }
        return nil
    }

    /// The parts of the route between two distances.
    public func lines(from start: Double, to end: Double) -> [[RoutePoint]] {
        compactMap { segment in
            guard let first = segment.metresAlong.first, let last = segment.metresAlong.last else { return nil }
            let lower = Swift.max(start, first), upper = Swift.min(end, last)
            guard upper > lower else { return nil }
            let inside = segment.metresAlong.firstIndex(atLeast: lower.nextUp)..<segment.metresAlong.firstIndex(atLeast: upper)
            return [segment.point(at: lower)] + segment.points[inside] + [segment.point(at: upper)]
        }
    }
}

extension [Double] {
    /// The first of these rising values that is at least `value`, or `count` if none is.
    func firstIndex(atLeast value: Double) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
