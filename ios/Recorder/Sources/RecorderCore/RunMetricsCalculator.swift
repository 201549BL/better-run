import Foundation

public enum RunMetricsCalculator {
    public static let calculationVersion = 2

    public static func calculate(_ inspection: RecordingInspection) -> RunMetrics {
        var issues: Set<RunMetricsIssue> = []
        let timeline = ActiveTimeline(inspection.run, issues: &issues)
        let receipts = ReceiptTimeline(inspection, issues: &issues)
        let complete = inspection.run.state == .saved || inspection.run.state == .reviewing
        let path = DistancePath(inspection, timeline: timeline, receipts: receipts,
                                includeElevation: complete && timeline.valid, issues: &issues)
        let heartRate = heartRate(inspection, timeline: timeline, receipts: receipts, issues: &issues)
        let distance = path.edges.isEmpty ? nil : path.distance
        if (distance ?? 0) < RunPerformance.minimumPaceDistance { issues.insert(.insufficientDistance) }
        if timeline.valid, path.coveredSeconds < (timeline.activeSeconds ?? 0) { issues.insert(.locationGap) }
        let clockAmbiguous = issues.contains(.ambiguousClock)
            || inspection.events.contains { $0.kind == .wallClockChanged }
        if clockAmbiguous { issues.insert(.ambiguousClock) }
        let elapsed = inspection.run.endedAt.flatMap { end -> Double? in
            let seconds = end.timeIntervalSince(inspection.run.startedAt)
            return !clockAmbiguous && seconds.isFinite && seconds >= 0 ? seconds : nil
        }
        let splits = timeline.valid ? RunPerformance.splits(path.edges, activeSeconds: timeline.activeSeconds ?? 0) : []
        return RunMetrics(
            source: RunMetricsSource(runID: inspection.run.id, generation: inspection.run.generation,
                                     revision: inspection.run.revision, calculationVersion: calculationVersion),
            summary: RunSummary(activeSeconds: timeline.activeSeconds, elapsedSeconds: elapsed,
                                distanceMetres: distance,
                                secondsPerKilometre: timeline.valid ? RunPerformance.pace(distance: distance, seconds: timeline.activeSeconds) : nil),
            routeSegments: path.segments,
            gpsCoveredActiveSeconds: timeline.valid ? min(path.coveredSeconds, timeline.activeSeconds ?? 0) : 0,
            clockAmbiguousActiveSeconds: timeline.ambiguousSeconds,
            splits: splits,
            splitHeartRates: complete ? RunPerformance.splitHeartRates(splits, spans: heartRate.spans) : [:],
            movement: complete && timeline.valid ? RunPerformance.movement(path.edges) : nil,
            bestEfforts: complete && timeline.valid ? RunPerformance.bestEfforts(path.edges) : [],
            heartRate: heartRate, track: complete && timeline.valid ? track(inspection, fixes: path.fixes, heartRate: heartRate.spans) : nil,
            elevation: RunElevation.calculate(edges: path.elevationEdges, splits: splits),
            paceChart: timeline.valid ? .pace(path.edges) : nil,
            distanceMeasuredAt: path.edges.map(\.observedEnd).max().map(Date.init(timeIntervalSinceReferenceDate:)),
            paceWhenMeasured: timeline.valid ? RunPerformance.pace(distance: distance, seconds: path.edges.last?.end) : nil,
            issues: issues)
    }

    /// The recording as any app would share it: positions the distance came from, and heart rate where it is known.
    private static func track(_ inspection: RecordingInspection, fixes: [AcceptedFix], heartRate: [HeartRateSpan]) -> Track {
        let start = inspection.run.startedAt
        var periods: [Track.Period] = [], active = 0.0, samples: [Track.Sample] = []
        var span = heartRate.startIndex
        for interval in inspection.run.intervals {
            let from = interval.start.timeIntervalSince(start)
            let to = max(from, (interval.end ?? inspection.run.checkpoint.utc).timeIntervalSince(start))
            periods.append(.init(start: from, end: to))
            defer { active += interval.seconds }
            guard to > from, interval.seconds > 0, to - from < 7 * 86_400 else { continue }
            for second in stride(from: from.rounded(.up), through: to, by: 1) {
                let time = active + (second - from) / (to - from) * interval.seconds
                while span < heartRate.endIndex, heartRate[span].endActiveSeconds <= time { span += 1 }
                guard span < heartRate.endIndex, heartRate[span].startActiveSeconds <= time else { continue }
                samples.append(.init(seconds: second, heartRate: heartRate[span].bpm))
            }
        }
        samples += fixes.map { accepted in
            .init(seconds: accepted.fix.observedAt.timeIntervalSince(start),
                  position: RoutePoint(latitude: accepted.fix.latitude, longitude: accepted.fix.longitude),
                  altitudeMetres: accepted.altitude, distanceMetres: accepted.metres, accuracyMetres: accepted.fix.horizontalAccuracy)
        }
        return Track(startedAt: start, periods: periods, samples: samples)
    }

    private enum Policy {
        static let maximumAccuracy = 30.0
        static let maximumGPSGap = 15.0
        static let maximumSpeed = 12.0
        static let pointHRSupport = 5.0
        static let earthRadius = 6_371_008.8
        static let clockTolerance = 2.0
    }

    private struct ActiveWindow {
        let id: Int
        let start: Double
        let end: Double
        let offset: Double
        let seconds: Double
        let ambiguous: Bool

        func activeTime(_ utc: Double) -> Double {
            offset + (utc - start) / (end - start) * seconds
        }
    }

    private struct ActivePiece {
        let id: Int
        let window: ActiveWindow
        let start: Double
        let end: Double
    }

    private struct ActiveTimeline {
        let activeSeconds: Double?
        let valid: Bool
        let ambiguousSeconds: Double
        let windows: [ActiveWindow]
        let pieces: [ActivePiece]

        init(_ run: RunRecord, issues: inout Set<RunMetricsIssue>) {
            activeSeconds = run.activeSeconds.isFinite && run.activeSeconds >= 0 ? run.activeSeconds : nil
            var timingValid = activeSeconds != nil
            var offset = 0.0
            var ambiguous = 0.0
            var membershipKnown = true
            var windows: [ActiveWindow] = []
            for (id, interval) in run.intervals.enumerated() {
                let start = interval.start.timeIntervalSinceReferenceDate
                let end = (interval.end ?? run.checkpoint.utc).timeIntervalSinceReferenceDate
                let validSeconds = interval.seconds.isFinite && interval.seconds >= 0
                if !validSeconds { timingValid = false }
                let seconds = validSeconds ? interval.seconds : 0
                if interval.clockAmbiguous {
                    ambiguous += seconds
                    issues.insert(.ambiguousClock)
                }
                if !start.isFinite || !end.isFinite {
                    membershipKnown = false
                    timingValid = false
                } else {
                    let invalidWindow = !interval.clockAmbiguous && (end < start || (end == start && seconds > 0))
                    if invalidWindow { timingValid = false }
                    windows.append(ActiveWindow(id: id, start: start, end: end, offset: offset,
                                                seconds: seconds, ambiguous: interval.clockAmbiguous || !validSeconds || invalidWindow))
                }
                offset += seconds
            }
            if !offset.isFinite || abs(offset - (activeSeconds ?? 0)) > RunPerformance.roundingTolerance {
                timingValid = false
            }
            if !timingValid { issues.insert(.invalidTiming) }
            valid = timingValid
            self.windows = windows
            var pieces: [ActivePiece] = []
            for window in windows where membershipKnown && !window.ambiguous && window.seconds > 0 && window.end > window.start {
                var ranges = [(window.start, window.end)]
                for other in windows where other.id != window.id {
                    let lower = min(other.start, other.end)
                    let upper = max(other.start, other.end)
                    if lower < window.end && upper > window.start {
                        issues.insert(.ambiguousClock)
                    }
                    ranges = ranges.flatMap { start, end -> [(Double, Double)] in
                        guard lower < end, upper > start else { return [(start, end)] }
                        var remaining: [(Double, Double)] = []
                        if start < lower { remaining.append((start, lower)) }
                        if upper < end { remaining.append((upper, end)) }
                        return remaining
                    }
                }
                for (start, end) in ranges where end > start {
                    pieces.append(ActivePiece(id: pieces.count, window: window, start: start, end: end))
                }
            }
            self.pieces = pieces
            let located = pieces.reduce(0) { $0 + $1.window.activeTime($1.end) - $1.window.activeTime($1.start) }
            ambiguousSeconds = timingValid ? min(activeSeconds ?? 0, max(0, offset - located)) : (ambiguous.isFinite ? ambiguous : 0)
        }

        func piece(at utc: Double) -> ActivePiece? {
            let members = windows.filter { utc >= min($0.start, $0.end) && utc <= max($0.start, $0.end) }
            guard members.count == 1, !members[0].ambiguous else { return nil }
            return pieces.first { $0.window.id == members[0].id && utc >= $0.start && utc <= $0.end }
        }
    }

    private struct ReceiptTimeline {
        private struct Period {
            let start: Double
            var end: Double
            let epoch: UUID?
        }
        let invalidEpochs: Set<UUID>
        private let periods: [Period]

        init(_ inspection: RecordingInspection, issues: inout Set<RunMetricsIssue>) {
            let marks = [inspection.run.checkpoint] + inspection.checkpoints.map(\.at)
                + inspection.events.map(\.at) + inspection.locations.map(\.delivered)
                + inspection.heartRates.filter { $0.source.id == inspection.run.heartRate.source?.id }.map(\.delivered)
            let validMarks = marks.filter { $0.utc.timeIntervalSinceReferenceDate.isFinite && $0.uptime.isFinite && $0.uptime >= 0 }
            if validMarks.count != marks.count { issues.insert(.invalidEvidence) }
            var invalid: Set<UUID> = []
            for (epoch, values) in Dictionary(grouping: validMarks, by: \.epoch) {
                let offsets = values.map { $0.utc.timeIntervalSinceReferenceDate - $0.uptime }
                if let low = offsets.min(), let high = offsets.max(), high - low > Policy.clockTolerance {
                    invalid.insert(epoch)
                    issues.formUnion([.invalidEvidence, .ambiguousClock])
                }
            }
            invalidEpochs = invalid
            let groups = Dictionary(grouping: validMarks, by: { $0.utc.timeIntervalSinceReferenceDate })
            var periods: [Period] = []
            for time in groups.keys.sorted() {
                let epochs = Set(groups[time]!.map(\.epoch))
                let epoch = epochs.count == 1 ? epochs.first : nil
                if let last = periods.last, last.epoch == epoch { continue }
                if !periods.isEmpty { periods[periods.count - 1].end = time }
                periods.append(Period(start: time, end: .infinity, epoch: epoch))
            }
            self.periods = periods
        }

        func end(of mark: TimeMark) -> Double? {
            let time = mark.utc.timeIntervalSinceReferenceDate
            guard time.isFinite, mark.uptime.isFinite, mark.uptime >= 0, !invalidEpochs.contains(mark.epoch) else { return nil }
            var lower = 0
            var upper = periods.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if periods[middle].start <= time { lower = middle + 1 } else { upper = middle }
            }
            guard lower > 0, periods[lower - 1].epoch == mark.epoch else { return nil }
            return periods[lower - 1].end
        }
    }

    private struct AcceptedFix {
        let fix: GPSObservation
        let metres: Double
        let altitude: Double?
    }

    private struct DistancePath {
        let edges: [RunDistanceEdge]
        let segments: [RouteSegment]
        let elevationEdges: [ElevationEdge]
        /// The fixes the distance came from, in time order.
        let fixes: [AcceptedFix]
        var distance: Double { edges.reduce(0) { $0 + $1.distance } }
        var coveredSeconds: Double { edges.reduce(0) { $0 + $1.end - $1.start } }

        init(_ inspection: RecordingInspection, timeline: ActiveTimeline, receipts: ReceiptTimeline,
             includeElevation: Bool, issues: inout Set<RunMetricsIssue>) {
            let byID = Dictionary(grouping: inspection.locations, by: \.id)
            let conflictingIDs = Set(byID.compactMap { id, values in
                values.dropFirst().contains { !Self.sameFix(values[0], $0) } ? id : nil
            })
            if !conflictingIDs.isEmpty { issues.insert(.invalidEvidence) }
            let dated = inspection.locations.filter { $0.observedAt.timeIntervalSinceReferenceDate.isFinite }
            guard dated.count == inspection.locations.count else {
                issues.formUnion([.invalidEvidence, .rejectedGPS])
                edges = []; segments = []; elevationEdges = []; fixes = []
                return
            }
            let groups = Dictionary(grouping: dated, by: { $0.observedAt.timeIntervalSinceReferenceDate })
            let errors = inspection.events.filter { $0.kind == .gpsError }
            var previous: (fix: GPSObservation, piece: ActivePiece, elevation: ElevationFix?)?
            var route = RouteSegment()
            var segments: [RouteSegment] = []
            var edges: [RunDistanceEdge] = []
            var elevationEdges: [ElevationEdge] = []
            var travelled = 0.0
            var fixes: [AcceptedFix] = []
            for time in groups.keys.sorted() {
                let group = groups[time]!.sorted { lhs, rhs in
                    if lhs.delivered.uptime != rhs.delivered.uptime { return lhs.delivered.uptime < rhs.delivered.uptime }
                    return lhs.id < rhs.id
                }
                let fix = group[0]
                let usable = group.allSatisfy {
                    !conflictingIDs.contains($0.id) && Self.validFix($0) && receipts.end(of: $0.delivered) != nil
                        && $0.latitude == fix.latitude && $0.longitude == fix.longitude && $0.delivered.epoch == fix.delivered.epoch
                }
                let piece = timeline.piece(at: time)
                guard usable, let piece else {
                    if !usable { issues.insert(.rejectedGPS) }
                    if route.points.count > 1 { segments.append(route) }
                    route = RouteSegment(); previous = nil
                    continue
                }
                let elevation = includeElevation ? ElevationFix(fix, agreeingWith: group) : nil
                if let prior = previous {
                    let gap = fix.observedAt.timeIntervalSince(prior.fix.observedAt)
                    let metres = Self.metres(prior.fix, fix)
                    let outage = errors.contains { event in
                        let utc = event.at.utc
                        let betweenSensorTimes = utc > prior.fix.observedAt && utc <= fix.observedAt
                        let betweenReceipts = event.at.epoch == fix.delivered.epoch
                            && event.at.uptime > min(prior.fix.delivered.uptime, fix.delivered.uptime)
                            && event.at.uptime <= max(prior.fix.delivered.uptime, fix.delivered.uptime)
                        return betweenSensorTimes || betweenReceipts
                    }
                    let continuous = prior.piece.id == piece.id && prior.fix.delivered.epoch == fix.delivered.epoch
                        && gap <= Policy.maximumGPSGap && !outage
                        && (receipts.end(of: prior.fix.delivered) ?? -.infinity) > fix.delivered.utc.timeIntervalSinceReferenceDate
                        && (receipts.end(of: fix.delivered) ?? -.infinity) > prior.fix.delivered.utc.timeIntervalSinceReferenceDate
                    if continuous && metres <= Policy.maximumSpeed * gap + RunPerformance.roundingTolerance {
                        if route.points.isEmpty {
                            route.append(RoutePoint(latitude: prior.fix.latitude, longitude: prior.fix.longitude), metresAlong: travelled)
                        }
                        route.append(RoutePoint(latitude: fix.latitude, longitude: fix.longitude), metresAlong: travelled + metres)
                        let observedStart = prior.fix.observedAt.timeIntervalSinceReferenceDate
                        let speed: Double? = if let left = prior.fix.speed, let right = fix.speed,
                                                (0...Policy.maximumSpeed).contains(left), (0...Policy.maximumSpeed).contains(right) {
                            (left + right) / 2
                        } else { nil }
                        let edge = RunDistanceEdge(start: piece.window.activeTime(observedStart),
                                                   end: piece.window.activeTime(time), distance: metres, segment: segments.count,
                                                   observedStart: observedStart, observedEnd: time, speed: speed)
                        edges.append(edge)
                        if fixes.last?.fix.id != prior.fix.id {
                            fixes.append(AcceptedFix(fix: prior.fix, metres: travelled, altitude: prior.elevation?.altitude))
                        }
                        fixes.append(AcceptedFix(fix: fix, metres: travelled + metres, altitude: elevation?.altitude))
                        if let lower = prior.elevation, let upper = elevation {
                            elevationEdges.append(ElevationEdge(segment: segments.count, startSeconds: edge.start,
                                                                endSeconds: edge.end, startMetres: travelled, distanceMetres: metres,
                                                                start: lower, end: upper))
                        }
                        travelled += metres
                    } else {
                        if route.points.count > 1 { segments.append(route) }
                        route = RouteSegment()
                        if continuous {
                            issues.insert(.rejectedGPS)
                            previous = nil
                            continue
                        }
                    }
                }
                previous = (fix, piece, elevation)
            }
            if route.points.count > 1 { segments.append(route) }
            self.edges = edges.sorted { $0.start < $1.start }
            self.segments = segments
            self.elevationEdges = elevationEdges
            self.fixes = fixes
        }

        private static func sameFix(_ lhs: GPSObservation, _ rhs: GPSObservation) -> Bool {
            lhs.observedAt == rhs.observedAt && lhs.delivered == rhs.delivered && lhs.latitude == rhs.latitude
                && lhs.longitude == rhs.longitude && lhs.horizontalAccuracy == rhs.horizontalAccuracy
        }

        private static func validFix(_ fix: GPSObservation) -> Bool {
            fix.latitude.isFinite && (-90...90).contains(fix.latitude)
                && fix.longitude.isFinite && (-180...180).contains(fix.longitude)
                && fix.horizontalAccuracy.isFinite && (0...Policy.maximumAccuracy).contains(fix.horizontalAccuracy)
        }

        private static func metres(_ lhs: GPSObservation, _ rhs: GPSObservation) -> Double {
            let radians = Double.pi / 180
            let latitude = (rhs.latitude - lhs.latitude) * radians
            let longitude = (rhs.longitude - lhs.longitude) * radians
            let a = pow(sin(latitude / 2), 2) + cos(lhs.latitude * radians) * cos(rhs.latitude * radians) * pow(sin(longitude / 2), 2)
            return Policy.earthRadius * 2 * atan2(sqrt(min(1, max(0, a))), sqrt(max(0, 1 - a)))
        }
    }

    private struct HRSupport {
        let start: Double
        let end: Double
        let bpm: Double
        let provenance: HeartRateProvenance
        let piece: Int
        let epoch: UUID?
    }

    private static func heartRate(_ inspection: RecordingInspection, timeline: ActiveTimeline, receipts: ReceiptTimeline,
                                  issues: inout Set<RunMetricsIssue>) -> HeartRateMetrics {
        let duration = timeline.activeSeconds ?? 0
        guard timeline.valid, let source = inspection.run.heartRate.source else {
            issues.insert(.noHeartRate)
            return HeartRateMetrics(averageBPM: nil, maximumBPM: nil, coveredActiveSeconds: 0, activeSeconds: duration, spans: [])
        }
        let selected = inspection.heartRates.filter { $0.source.id == source.id }
        let groups = Dictionary(grouping: selected, by: \.id)
        let conflictingIDs = Set(groups.compactMap { id, values in
            values.dropFirst().contains { !sameHR(values[0], $0) } ? id : nil
        })
        if !conflictingIDs.isEmpty { issues.insert(.invalidEvidence) }
        let unique = groups.values.flatMap { values in
            conflictingIDs.contains(values[0].id) ? values : [values[0]]
        }
        var support: [HRSupport] = []
        func add(start: Double, end: Double, bpm: Double, provenance: HeartRateProvenance, epoch: UUID?, maximumSeconds: Double) {
            for piece in timeline.pieces {
                let lower = max(start, piece.start)
                let upper = min(end, piece.end)
                guard upper > lower else { continue }
                let activeStart = min(duration, piece.window.activeTime(lower))
                let mappedEnd = min(duration, piece.window.activeTime(upper))
                let activeEnd = min(mappedEnd, activeStart + maximumSeconds)
                guard activeEnd > activeStart else { continue }
                support.append(HRSupport(start: activeStart, end: activeEnd, bpm: bpm, provenance: provenance,
                                         piece: piece.id, epoch: epoch))
            }
        }
        let bluetooth = unique.filter { $0.timeBasis == .bluetoothReceipt }
        let dated = bluetooth.filter { $0.start.timeIntervalSinceReferenceDate.isFinite }
        if dated.count != bluetooth.count { issues.insert(.invalidEvidence) }
        let packets = Dictionary(grouping: dated, by: { $0.start.timeIntervalSinceReferenceDate })
        let packetTimes = dated.count == bluetooth.count ? packets.keys.sorted() : []
        let unavailable = inspection.events.filter { $0.kind == .bluetoothUnavailable }.map(\.at)
        let unavailableTimes = unavailable.map { $0.utc.timeIntervalSinceReferenceDate }.filter(\.isFinite).sorted()
        let receiptCutoffs = Dictionary(grouping: (bluetooth.map(\.delivered) + unavailable).filter {
            $0.utc.timeIntervalSinceReferenceDate.isFinite && $0.uptime.isFinite && $0.uptime >= 0
        }, by: \.epoch).mapValues { marks in
            let ordered = marks.sorted {
                if $0.uptime != $1.uptime { return $0.uptime < $1.uptime }
                return $0.utc < $1.utc
            }
            var latestUTC = -Double.infinity
            return ordered.map { mark in
                let utc = mark.utc.timeIntervalSinceReferenceDate
                if utc < latestUTC { issues.formUnion([.invalidEvidence, .ambiguousClock]) }
                latestUTC = max(latestUTC, utc)
                return (mark: mark, latestUTC: latestUTC)
            }
        }
        for (index, start) in packetTimes.enumerated() {
            let group = packets[start]!
            let first = group[0]
            guard let bpm = first.bpm, bpm.isFinite, bpm > 0,
                  group.allSatisfy({ !conflictingIDs.contains($0.id) && $0.bpm == bpm && $0.delivered.epoch == first.delivered.epoch }) else {
                issues.insert(.invalidEvidence)
                continue
            }
            guard group.allSatisfy({ receipts.end(of: $0.delivered) != nil }),
                  let epochEnd = receipts.end(of: first.delivered), let piece = timeline.piece(at: start) else { continue }
            var end = min(start + Policy.pointHRSupport, epochEnd, piece.end)
            if index + 1 < packetTimes.count { end = min(end, packetTimes[index + 1]) }
            if let interruption = unavailableTimes.first(where: { $0 >= start }) { end = min(end, interruption) }
            let cutoffs = receiptCutoffs[first.delivered.epoch]!
            let uptime = group.map { $0.delivered.uptime }.max()!
            var lower = 0
            var upper = cutoffs.count
            while lower < upper {
                let middle = (lower + upper) / 2
                let mark = cutoffs[middle].mark
                if mark.uptime < uptime || (mark.uptime == uptime && mark.utc <= first.delivered.utc) {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            let next = lower < cutoffs.count ? cutoffs[lower].mark : nil
            guard cutoffs[lower - 1].latestUTC <= start,
                  (next?.utc.timeIntervalSinceReferenceDate ?? .infinity) >= start else { continue }
            let maximumSeconds = min(Policy.pointHRSupport, (next?.uptime ?? .infinity) - uptime)
            add(start: start, end: end, bpm: bpm, provenance: .bluetoothPhoneReceipt,
                epoch: first.delivered.epoch, maximumSeconds: maximumSeconds)
        }
        for value in unique where value.timeBasis == .healthKitInterval {
            let start = value.start.timeIntervalSinceReferenceDate
            let end = value.end.timeIntervalSinceReferenceDate
            guard !conflictingIDs.contains(value.id), start.isFinite, end.isFinite, end >= start,
                  let bpm = value.bpm, bpm.isFinite, bpm > 0 else {
                issues.insert(.invalidEvidence)
                continue
            }
            if end == start {
                guard let piece = timeline.piece(at: start) else { continue }
                add(start: start, end: min(start + Policy.pointHRSupport, piece.end), bpm: bpm,
                    provenance: .healthKitInterval, epoch: nil, maximumSeconds: Policy.pointHRSupport)
            } else {
                add(start: start, end: end, bpm: bpm, provenance: .healthKitInterval, epoch: nil, maximumSeconds: .infinity)
            }
        }
        let spans = resolvedSpans(support, issues: &issues)
        let covered = min(duration, spans.reduce(0) { $0 + $1.endActiveSeconds - $1.startActiveSeconds })
        let average = covered > 0 ? spans.reduce(0) { $0 + (($1.endActiveSeconds - $1.startActiveSeconds) / covered) * $1.bpm } : nil
        if covered == 0 { issues.insert(.noHeartRate) }
        if covered < duration { issues.insert(.heartRateGap) }
        return HeartRateMetrics(averageBPM: average,
                                maximumBPM: spans.map(\.bpm).max(), coveredActiveSeconds: covered,
                                activeSeconds: duration, spans: spans)
    }

    private static func sameHR(_ lhs: HRObservation, _ rhs: HRObservation) -> Bool {
        lhs.delivered == rhs.delivered && lhs.timeBasis == rhs.timeBasis && lhs.start == rhs.start && lhs.end == rhs.end
            && lhs.bpm == rhs.bpm && lhs.packet == rhs.packet && lhs.sampleID == rhs.sampleID && lhs.seriesIndex == rhs.seriesIndex
    }

    private static func resolvedSpans(_ support: [HRSupport], issues: inout Set<RunMetricsIssue>) -> [HeartRateSpan] {
        let starts = Dictionary(grouping: support.indices, by: { support[$0].start })
        let ends = Dictionary(grouping: support.indices, by: { support[$0].end })
        let boundaries = Set(starts.keys).union(ends.keys).sorted()
        var active: Set<Int> = []
        var spans: [HeartRateSpan] = []
        var previous: HRSupport?
        var segment = -1
        for (index, start) in boundaries.dropLast().enumerated() {
            for id in ends[start] ?? [] { active.remove(id) }
            for id in starts[start] ?? [] { active.insert(id) }
            guard let id = active.min() else { previous = nil; continue }
            let value = support[id]
            guard active.allSatisfy({ support[$0].bpm == value.bpm && support[$0].provenance == value.provenance
                && support[$0].epoch == value.epoch && support[$0].piece == value.piece }) else {
                issues.insert(.invalidEvidence)
                previous = nil
                continue
            }
            let end = boundaries[index + 1]
            let connected = previous.map { $0.piece == value.piece && $0.epoch == value.epoch
                && $0.provenance == value.provenance } ?? false
            if !connected { segment += 1 }
            if let last = spans.last, connected && last.bpm == value.bpm && last.endActiveSeconds == start {
                spans[spans.count - 1] = HeartRateSpan(startActiveSeconds: last.startActiveSeconds, endActiveSeconds: end,
                                                     bpm: value.bpm, provenance: value.provenance, segment: segment)
            } else {
                spans.append(HeartRateSpan(startActiveSeconds: start, endActiveSeconds: end,
                                          bpm: value.bpm, provenance: value.provenance, segment: segment))
            }
            previous = value
        }
        return spans
    }
}
