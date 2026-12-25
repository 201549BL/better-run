/// One measure along a run, averaged over equal steps so that every chart is as smooth as the next.
public struct RunChart: Sendable {
    /// What the run is measured by from start to end.
    public enum Axis: Sendable { case metres, activeSeconds }

    public struct Point: Equatable, Sendable {
        public let position: Double
        public let value: Double
    }

    private enum Policy {
        static let maximumSteps = 60
        /// About half a minute of running. In shorter steps, GPS errors look like changes of pace.
        static let minimumMetres = 80.0
        static let minimumSeconds = 30.0
    }

    public let axis: Axis
    public let length: Double
    /// The average in each step, or nil where nothing was measured.
    public let averages: [Double?]

    private var step: Double { length / Double(averages.count) }

    /// Nil if nothing was measured.
    private init?(_ axis: Axis, length: Double, adding: (inout Steps) -> Void) {
        guard length.isFinite, length > 0 else { return nil }
        let shortest = axis == .metres ? Policy.minimumMetres : Policy.minimumSeconds
        var steps = Steps(length: length, count: Int(min(Double(Policy.maximumSteps), max(1, length / shortest))))
        adding(&steps)
        guard steps.weights.contains(where: { $0 > 0 }) else { return nil }
        self.axis = axis
        self.length = length
        averages = zip(steps.sums, steps.weights).map { $1 > 0 ? $0 / $1 : nil }
    }

    /// The parts of the run that were measured. A line never crosses a step without a reading.
    public var lines: [[Point]] {
        var lines: [[Point]] = [], line: [Point] = []
        func finish(at end: Int) {
            guard let last = line.last else { return }
            lines.append(line + [Point(position: Double(end) * step, value: last.value)])
            line = []
        }
        for (index, average) in averages.enumerated() {
            guard let average else { finish(at: index); continue }
            // Each average holds for its whole step, so a line also reaches the outer edges of its first and last one.
            if line.isEmpty { line.append(Point(position: Double(index) * step, value: average)) }
            line.append(Point(position: (Double(index) + 0.5) * step, value: average))
        }
        finish(at: averages.count)
        return lines
    }

    /// The step at a position: its middle, and its average if it has one.
    public func reading(at position: Double) -> (position: Double, value: Double?) {
        let index = Steps.index(position / step, count: averages.count)
        return ((Double(index) + 0.5) * step, averages[index])
    }
}

extension RunChart {
    /// Heart rate by distance, or by time if the run has no distance to place it on.
    static func heartRate(_ spans: [HeartRateSpan], edges: [RunDistanceEdge], activeSeconds: Double) -> RunChart? {
        let total = edges.reduce(0) { $0 + $1.distance }
        guard total >= RunPerformance.minimumPaceDistance else {
            return RunChart(.activeSeconds, length: activeSeconds) { steps in
                for span in spans {
                    steps.add(span.bpm, from: span.startActiveSeconds, to: span.endActiveSeconds,
                              weight: span.endActiveSeconds - span.startActiveSeconds)
                }
            }
        }
        return RunChart(.metres, length: total) { steps in
            forEachOverlap(edges, spans.map { ($0.startActiveSeconds, $0.endActiveSeconds, $0.bpm) }) { start, end, seconds, bpm in
                steps.add(bpm, from: start, to: end, weight: seconds)
            }
        }
    }

    /// Seconds per kilometre while moving, so that a stop is no slower than the running around it.
    static func pace(_ edges: [RunDistanceEdge]) -> RunChart? {
        let total = edges.reduce(0) { $0 + $1.distance }
        guard total >= RunPerformance.minimumPaceDistance, let movement = RunPerformance.movement(edges) else { return nil }
        return RunChart(.metres, length: total) { steps in
            forEachOverlap(edges, movement.stretches.map { ($0.lowerBound, $0.upperBound, ()) }) { start, end, seconds, _ in
                guard end > start else { return }
                steps.add(seconds / (end - start) * 1_000, from: start, to: end, weight: end - start)
            }
        }
    }

    static func elevation(_ elevation: RunElevation?, edges: [RunDistanceEdge]) -> RunChart? {
        elevation.flatMap { RunChart(altitudes: $0.segments.map { $0.map { ($0.metresAlong, $0.altitudeMetres) } },
                                     metres: edges.reduce(0) { $0 + $1.distance }) }
    }

    /// Altitude by distance. Each segment is measured without a gap.
    public init?(altitudes segments: [[(metresAlong: Double, altitudeMetres: Double)]], metres: Double) {
        self.init(.metres, length: metres) { steps in
            for segment in segments {
                for (start, end) in zip(segment, segment.dropFirst()) where end.metresAlong > start.metresAlong {
                    steps.add(start.altitudeMetres, to: end.altitudeMetres, from: start.metresAlong, to: end.metresAlong,
                              weight: end.metresAlong - start.metresAlong)
                }
            }
        }
    }

    /// Finds where along the run each timed value was measured. Time without distance has no place there.
    private static func forEachOverlap<Value>(_ edges: [RunDistanceEdge], _ values: [(start: Double, end: Double, value: Value)],
                                              _ body: (_ startMetres: Double, _ endMetres: Double, _ seconds: Double, Value) -> Void) {
        var first = 0, travelled = 0.0
        for edge in edges {
            defer { travelled += edge.distance }
            guard edge.end > edge.start else { continue }
            while first < values.count, values[first].end <= edge.start { first += 1 }
            for value in values[first...] {
                guard value.start < edge.end else { break }
                let start = max(value.start, edge.start), end = min(value.end, edge.end)
                guard end > start else { continue }
                let metresPerSecond = edge.distance / (edge.end - edge.start)
                body(travelled + (start - edge.start) * metresPerSecond, travelled + (end - edge.start) * metresPerSecond,
                     end - start, value.value)
            }
        }
    }
}

/// Weighted sums for equal steps along a run.
private struct Steps {
    let width: Double
    var sums: [Double]
    var weights: [Double]

    init(length: Double, count: Int) {
        width = length / Double(count)
        sums = Array(repeating: 0, count: count)
        weights = sums
    }

    static func index(_ step: Double, count: Int) -> Int { Int(min(Double(count - 1), max(0, step))) }

    mutating func add(_ value: Double, from start: Double, to end: Double, weight: Double) {
        add(value, to: value, from: start, to: end, weight: weight)
    }

    /// Adds a value that changes evenly from `first` to `last` between two positions.
    mutating func add(_ first: Double, to last: Double, from start: Double, to end: Double, weight: Double) {
        let lower = Self.index(start / width, count: sums.count), upper = Self.index(end / width, count: sums.count)
        // Standing still, everything belongs to one place.
        guard end > start, upper > lower else {
            sums[lower] += (first + last) / 2 * weight
            weights[lower] += weight
            return
        }
        for index in lower...upper {
            let from = max(start, Double(index) * width), to = min(end, Double(index + 1) * width)
            guard to > from else { continue }
            let share = (to - from) / (end - start) * weight
            let middle = ((from + to) / 2 - start) / (end - start)
            sums[index] += (first + (last - first) * middle) * share
            weights[index] += share
        }
    }
}
