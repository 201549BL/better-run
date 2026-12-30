import Foundation

/// A run over time, in the terms every track file shares. Better Run's own runs and other apps' files both become this.
public struct Track: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        /// Clock time since the start, pauses included.
        public var seconds: Double
        public var position: RoutePoint?
        public var altitudeMetres: Double?
        /// Distance covered so far.
        public var distanceMetres: Double?
        public var heartRate: Double?
        public var accuracyMetres: Double?

        public init(seconds: Double, position: RoutePoint? = nil, altitudeMetres: Double? = nil, distanceMetres: Double? = nil,
                    heartRate: Double? = nil, accuracyMetres: Double? = nil) {
            self.seconds = seconds; self.position = position; self.altitudeMetres = altitudeMetres
            self.distanceMetres = distanceMetres; self.heartRate = heartRate; self.accuracyMetres = accuracyMetres
        }
    }

    /// A stretch without a pause, in clock time since the start.
    public struct Period: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public init(start: Double, end: Double) { self.start = start; self.end = end }
    }

    public let startedAt: Date
    public let periods: [Period]
    public let samples: [Sample]

    /// Puts samples and periods in time order. Without periods, the whole track counts as one.
    public init(startedAt: Date, periods: [Period], samples: [Sample]) {
        self.startedAt = startedAt
        let samples = samples.filter(\.seconds.isFinite).enumerated()
            .sorted { ($0.element.seconds, $0.offset) < ($1.element.seconds, $1.offset) }.map(\.element)
        self.samples = samples
        var ordered: [Period] = []
        for period in periods.filter({ $0.end > $0.start && $0.start.isFinite && $0.end.isFinite }).sorted(by: { $0.start < $1.start }) {
            ordered.append(Period(start: max(period.start, ordered.last?.end ?? -.infinity), end: period.end))
        }
        ordered.removeAll { $0.end <= $0.start }
        if ordered.isEmpty, let first = samples.first, let last = samples.last, last.seconds > first.seconds {
            ordered = [Period(start: first.seconds, end: last.seconds)]
        }
        self.periods = ordered
    }

    public var activeSeconds: Double { periods.reduce(0) { $0 + $1.end - $1.start } }
}

/// What a run page draws from a track. The same for every run, whichever app recorded it.
public struct TrackMetrics: Sendable {
    public let activeSeconds: Double
    public let routeSegments: [RouteSegment]
    public let splits: [RunSplit]
    public let splitHeartRates: [Int: SplitHeartRate]
    public let heartRateChart: RunChart?
    public let paceChart: RunChart?
    public let elevationChart: RunChart?
    public let bestEfforts: [RunBestEffort]
    public let elevation: RunElevation?
    /// Distance and moving time at the end of each measured step, for looking up one from the other.
    private let progress: (metres: [Double], movingSeconds: [Double])

    private enum Policy {
        /// A longer gap means the signal was lost, unless the file kept measuring distance through it.
        static let maximumGap = 15.0
        static let maximumMeasuredGap = 60.0
        /// Some watches save a reading only every few seconds.
        static let heartRateSupport = 10.0
        /// Files don't say how accurate their altitude is.
        static let altitudeAccuracy = 3.0
        /// Faster than any sport here, so the position jumped.
        static let maximumSpeed = 60.0
    }

    public init(_ track: Track) {
        var pieces: [(period: Track.Period, offset: Double)] = [], active = 0.0
        for period in track.periods {
            pieces.append((period, active))
            active += period.end - period.start
        }
        activeSeconds = active

        // The file's own distance is better than one measured from its positions, and treadmill runs have only that.
        let usesDistance = track.samples.lazy.filter { $0.distanceMetres != nil }.prefix(2).count == 2
        var edges: [RunDistanceEdge] = [], elevationEdges: [ElevationEdge] = [], heartRate: [HeartRateSpan] = []
        var segments: [RouteSegment] = [], route = RouteSegment()
        var travelled = 0.0, segment = 0, piece = 0, heartSegment = 0
        var last: (sample: Track.Sample, piece: Int)?
        var lastPositioned: (sample: Track.Sample, piece: Int)?
        var lastHeart: (seconds: Double, bpm: Double, piece: Int)?

        func activeTime(_ seconds: Double, in index: Int) -> Double {
            pieces[index].offset + min(max(seconds, pieces[index].period.start), pieces[index].period.end) - pieces[index].period.start
        }
        func finishRoute() {
            if route.points.count > 1 { segments.append(route) }
            route = RouteSegment()
        }
        func finishHeart(at seconds: Double) {
            guard let held = lastHeart else { return }
            let start = activeTime(held.seconds, in: held.piece)
            let end = activeTime(min(seconds, held.seconds + Policy.heartRateSupport), in: held.piece)
            guard end > start else { return }
            if let previous = heartRate.last, previous.endActiveSeconds != start { heartSegment += 1 }
            if let previous = heartRate.last, previous.bpm == held.bpm, previous.endActiveSeconds == start {
                heartRate[heartRate.count - 1] = HeartRateSpan(startActiveSeconds: previous.startActiveSeconds, endActiveSeconds: end,
                                                               bpm: held.bpm, provenance: previous.provenance, segment: previous.segment)
            } else {
                heartRate.append(HeartRateSpan(startActiveSeconds: start, endActiveSeconds: end, bpm: held.bpm,
                                               provenance: .trackFile, segment: heartSegment))
            }
        }

        for sample in track.samples {
            while piece < pieces.count, pieces[piece].period.end < sample.seconds { piece += 1 }
            guard piece < pieces.count else { break }
            guard sample.seconds >= pieces[piece].period.start else { continue }

            if let bpm = sample.heartRate, bpm.isFinite, bpm > 0 {
                finishHeart(at: sample.seconds)
                lastHeart = (sample.seconds, bpm, piece)
            }

            // ── Distance ──
            let hasDistance = usesDistance ? sample.distanceMetres?.isFinite == true : sample.position != nil
            if hasDistance {
                if let previous = last, previous.piece == piece, sample.seconds > previous.sample.seconds {
                    let gap = sample.seconds - previous.sample.seconds
                    let metres = usesDistance ? max(0, sample.distanceMetres! - previous.sample.distanceMetres!)
                        : Self.metres(previous.sample.position!, sample.position!)
                    let connected = metres <= Policy.maximumSpeed * gap
                        && (gap <= Policy.maximumGap || usesDistance && metres > 0 && gap <= Policy.maximumMeasuredGap)
                    if connected {
                        let start = activeTime(previous.sample.seconds, in: piece), end = activeTime(sample.seconds, in: piece)
                        edges.append(RunDistanceEdge(start: start, end: end, distance: metres, segment: segment,
                                                     observedStart: previous.sample.seconds, observedEnd: sample.seconds, speed: nil))
                        if let lower = previous.sample.altitudeMetres, let upper = sample.altitudeMetres, lower.isFinite, upper.isFinite {
                            elevationEdges.append(ElevationEdge(
                                segment: segment, startSeconds: start, endSeconds: end, startMetres: travelled, distanceMetres: metres,
                                start: ElevationFix(altitude: lower, accuracy: Policy.altitudeAccuracy),
                                end: ElevationFix(altitude: upper, accuracy: Policy.altitudeAccuracy)))
                        }
                        travelled += metres
                    } else { segment += 1 }
                } else if last?.piece != piece { segment += 1 }
                if last.map({ $0.piece != piece || sample.seconds > $0.sample.seconds }) ?? true { last = (sample, piece) }
            }

            // ── Route ──
            if let position = sample.position {
                if let previous = lastPositioned {
                    let gap = sample.seconds - previous.sample.seconds
                    let measured = usesDistance ? (sample.distanceMetres ?? 0) > (previous.sample.distanceMetres ?? 0) : false
                    if previous.piece != piece || gap > (measured ? Policy.maximumMeasuredGap : Policy.maximumGap)
                        || Self.metres(previous.sample.position!, position) > Policy.maximumSpeed * max(1, gap) { finishRoute() }
                }
                route.append(position, metresAlong: travelled)
                lastPositioned = (sample, piece)
            }
        }
        finishHeart(at: .infinity)
        finishRoute()

        routeSegments = segments
        splits = RunPerformance.splits(edges, activeSeconds: active)
        splitHeartRates = RunPerformance.splitHeartRates(splits, spans: heartRate)
        bestEfforts = RunPerformance.bestEfforts(edges)
        elevation = RunElevation.calculate(edges: elevationEdges, splits: splits)
        heartRateChart = .heartRate(heartRate, edges: edges, activeSeconds: active)
        paceChart = .pace(edges)
        elevationChart = .elevation(elevation, edges: edges)
        progress = RunPerformance.progress(edges)
    }

    /// How long the runner had been moving after some distance, counted like a record's moving time.
    public func movingSeconds(at metres: Double) -> Double? {
        guard let total = progress.metres.last, total > 0, metres.isFinite else { return nil }
        let metres = min(total, max(0, metres)), next = progress.metres.firstIndex(atLeast: metres)
        guard next > 0, progress.metres[next] > progress.metres[next - 1] else { return progress.movingSeconds[next] }
        let share = (metres - progress.metres[next - 1]) / (progress.metres[next] - progress.metres[next - 1])
        return progress.movingSeconds[next - 1] + (progress.movingSeconds[next] - progress.movingSeconds[next - 1]) * share
    }

    private static func metres(_ start: RoutePoint, _ end: RoutePoint) -> Double {
        let radians = Double.pi / 180
        let north = (end.latitude - start.latitude) * radians, east = (end.longitude - start.longitude) * radians
        let half = pow(sin(north / 2), 2) + cos(start.latitude * radians) * cos(end.latitude * radians) * pow(sin(east / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, max(0, half).squareRoot()))
    }
}
