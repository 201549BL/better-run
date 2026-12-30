public struct RunMovement: Sendable {
    public let movingSeconds: Double
    /// The active-time stretches spent moving, in order.
    public let stretches: [Range<Double>]
    public let coveredActiveSeconds: Double

    /// Time spent moving within a part of the run.
    public func movingSeconds(from start: Double, to end: Double) -> Double {
        stretches.reduce(0) { $0 + max(0, min(end, $1.upperBound) - max(start, $1.lowerBound)) }
    }

    public var stoppedSeconds: Double { max(0, coveredActiveSeconds - movingSeconds) }
}

public enum RunBenchmark: Double, CaseIterable, Hashable, Sendable {
    case metres400 = 400
    case metres800 = 800
    case kilometre = 1000
    case mile = 1609.344
    case fiveKilometres = 5000
    case tenKilometres = 10000
    case halfMarathon = 21097.5
    case marathon = 42195
}

public struct RunBestEffort: Sendable {
    public let benchmark: RunBenchmark
    public let elapsedSeconds: Double
}

struct RunDistanceEdge {
    let start: Double
    let end: Double
    let distance: Double
    let segment: Int
    let observedStart: Double
    let observedEnd: Double
    let speed: Double?
}

enum RunPerformance {
    static let minimumPaceDistance = 100.0
    static let roundingTolerance = 0.000001

    static func pace(distance: Double?, seconds: Double?) -> Double? {
        guard let distance, distance >= minimumPaceDistance, let seconds, seconds > 0 else { return nil }
        let value = seconds / distance * 1000
        return value.isFinite ? value : nil
    }

    static func splits(_ edges: [RunDistanceEdge], activeSeconds: Double) -> [RunSplit] {
        let totalDistance = edges.reduce(0) { $0 + $1.distance }
        var splits: [RunSplit] = []
        var splitStart = 0.0
        var distanceBeforeEdge = 0.0
        var nextKilometre = 1000.0
        func append(endingAt end: Double, distance: Double, kind: RunSplit.Kind) {
            let seconds = max(0, end - splitStart)
            let located = edges.reduce(0) { sum, edge in
                sum + max(0, min(end, edge.end) - max(splitStart, edge.start))
            }
            splits.append(RunSplit(ordinal: splits.count + 1, kind: kind, distanceMetres: distance,
                                   activeSeconds: seconds, unlocatedActiveSeconds: max(0, seconds - located),
                                   secondsPerKilometre: pace(distance: distance, seconds: seconds)))
            splitStart = end
        }
        for edge in edges {
            while edge.distance > 0 && nextKilometre <= distanceBeforeEdge + edge.distance + roundingTolerance {
                let fraction = min(1, max(0, (nextKilometre - distanceBeforeEdge) / edge.distance))
                append(endingAt: min(activeSeconds, edge.start + (edge.end - edge.start) * fraction),
                       distance: min(1000, totalDistance - (nextKilometre - 1000)), kind: .kilometre)
                nextKilometre += 1000
            }
            distanceBeforeEdge += edge.distance
        }
        let remainingDistance = max(0, totalDistance - (nextKilometre - 1000))
        if remainingDistance > roundingTolerance {
            append(endingAt: activeSeconds, distance: remainingDistance, kind: .partial)
        } else if activeSeconds > splitStart {
            append(endingAt: activeSeconds, distance: 0, kind: .timeOnly)
        }
        return splits
    }

    static func splitHeartRates(_ splits: [RunSplit], spans: [HeartRateSpan]) -> [Int: SplitHeartRate] {
        var result: [Int: SplitHeartRate] = [:]
        var firstSpan = 0
        var start = 0.0
        for split in splits {
            let end = start + split.activeSeconds
            while firstSpan < spans.count, spans[firstSpan].endActiveSeconds <= start { firstSpan += 1 }
            var covered = 0.0
            var weightedBPM = 0.0
            for span in spans[firstSpan...] {
                guard span.startActiveSeconds < end else { break }
                let overlap = max(0, min(end, span.endActiveSeconds) - max(start, span.startActiveSeconds))
                covered += overlap
                weightedBPM += overlap * span.bpm
            }
            if covered > 0 {
                result[split.ordinal] = SplitHeartRate(averageBPM: weightedBPM / covered, coveredActiveSeconds: covered)
            }
            start = end
        }
        return result
    }

    static func movement(_ edges: [RunDistanceEdge]) -> RunMovement? {
        var covered = 0.0
        var moving = 0.0
        var windowSeconds = 0.0
        var windowDistance = 0.0
        var windowStart = 0.0
        var stretches: [Range<Double>] = []
        var previous: RunDistanceEdge?
        func finishWindow() {
            guard windowSeconds > 0, let end = previous?.end else { return }
            covered += windowSeconds
            if windowDistance / windowSeconds >= 0.9 {
                moving += windowSeconds
                if let last = stretches.last, last.upperBound == windowStart {
                    stretches[stretches.count - 1] = last.lowerBound..<end
                } else { stretches.append(windowStart..<end) }
            }
            windowSeconds = 0
            windowDistance = 0
        }
        for edge in edges where edge.end > edge.start {
            if let previous, previous.segment != edge.segment || previous.end != edge.start { finishWindow() }
            let duration = edge.end - edge.start
            let speed = edge.speed ?? edge.distance / duration
            if windowSeconds == 0 { windowStart = edge.start }
            windowSeconds += duration
            windowDistance += speed * duration
            previous = edge
            if windowSeconds >= 5 { finishWindow() }
        }
        finishWindow()
        return covered > 0 ? RunMovement(movingSeconds: moving, stretches: stretches, coveredActiveSeconds: covered) : nil
    }

    /// Distance and moving time at both ends of every edge. Time without GPS counts as moving,
    /// because nothing shows that the runner stood still.
    static func progress(_ edges: [RunDistanceEdge]) -> (metres: [Double], movingSeconds: [Double]) {
        let stretches = movement(edges)?.stretches ?? []
        var metres: [Double] = [], moving: [Double] = [], travelled = 0.0, stopped = 0.0, first = 0
        for edge in edges {
            metres.append(travelled)
            moving.append(edge.start - stopped)
            while first < stretches.count, stretches[first].upperBound <= edge.start { first += 1 }
            var movingHere = 0.0, index = first
            while index < stretches.count, stretches[index].lowerBound < edge.end {
                movingHere += max(0, min(edge.end, stretches[index].upperBound) - max(edge.start, stretches[index].lowerBound))
                index += 1
            }
            travelled += edge.distance
            stopped += max(0, edge.end - edge.start - movingHere)
            metres.append(travelled)
            moving.append(edge.end - stopped)
        }
        return (metres, moving)
    }

    private struct DistancePoint {
        let metres: Double
        let observedSeconds: Double
    }

    static func bestEfforts(_ edges: [RunDistanceEdge]) -> [RunBestEffort] {
        var fastest: [RunBenchmark: Double] = [:]
        var points: [DistancePoint] = []
        var previous: RunDistanceEdge?
        func finishSegment() {
            guard let last = points.last else { return }
            for benchmark in RunBenchmark.allCases {
                let distance = benchmark.rawValue
                guard last.metres + 0.000001 >= distance else { break }
                var best = fastest[benchmark] ?? .infinity
                var departure = 0
                var arrival = 1
                // A minimum can start at a fix or end at one. Between those
                // boundaries both times follow straight lines in distance.
                var startIndex = 0
                var endIndex = 0
                while startIndex < points.count || endIndex < points.count {
                    let fromStart = startIndex < points.count ? points[startIndex].metres : .infinity
                    let fromEnd = endIndex < points.count ? points[endIndex].metres - distance : .infinity
                    let start = min(fromStart, fromEnd)
                    if fromStart <= fromEnd { startIndex += 1 } else { endIndex += 1 }
                    guard start >= 0 else { continue }
                    if start + distance > last.metres + 0.000001 { break }
                    let end = min(start + distance, last.metres)
                    // At a stop, take the latest departure and the earliest arrival.
                    while departure + 1 < points.count, points[departure + 1].metres <= start { departure += 1 }
                    while arrival < points.count - 1, points[arrival].metres < end { arrival += 1 }
                    let begin = interpolate(start, from: points[departure], to: points[departure + 1])
                    let finish = interpolate(end, from: points[arrival - 1], to: points[arrival])
                    if finish > begin { best = min(best, finish - begin) }
                }
                if best.isFinite { fastest[benchmark] = best }
            }
        }
        for edge in edges {
            if previous?.segment != edge.segment || previous?.observedEnd != edge.observedStart {
                finishSegment()
                points = [DistancePoint(metres: 0, observedSeconds: edge.observedStart)]
            }
            points.append(DistancePoint(metres: (points.last?.metres ?? 0) + edge.distance,
                                        observedSeconds: edge.observedEnd))
            previous = edge
        }
        finishSegment()
        return RunBenchmark.allCases.compactMap { benchmark in
            fastest[benchmark].map { RunBestEffort(benchmark: benchmark, elapsedSeconds: $0) }
        }
    }

    private static func interpolate(_ metres: Double, from left: DistancePoint, to right: DistancePoint) -> Double {
        let fraction = (metres - left.metres) / (right.metres - left.metres)
        return left.observedSeconds + fraction * (right.observedSeconds - left.observedSeconds)
    }
}
