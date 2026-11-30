public struct RunMovement: Sendable {
    public let movingSeconds: Double
    public let coveredActiveSeconds: Double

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
    static func movement(_ edges: [RunDistanceEdge]) -> RunMovement? {
        var covered = 0.0
        var moving = 0.0
        var windowSeconds = 0.0
        var windowDistance = 0.0
        var previous: RunDistanceEdge?
        func finishWindow() {
            guard windowSeconds > 0 else { return }
            covered += windowSeconds
            if windowDistance / windowSeconds >= 0.9 { moving += windowSeconds }
            windowSeconds = 0
            windowDistance = 0
        }
        for edge in edges where edge.end > edge.start {
            if let previous, previous.segment != edge.segment || previous.end != edge.start { finishWindow() }
            let duration = edge.end - edge.start
            let speed = edge.speed ?? edge.distance / duration
            windowSeconds += duration
            windowDistance += speed * duration
            if windowSeconds >= 5 { finishWindow() }
            previous = edge
        }
        finishWindow()
        return covered > 0 ? RunMovement(movingSeconds: moving, coveredActiveSeconds: covered) : nil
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
