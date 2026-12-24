import FITSwiftSDK
import Foundation
import RecorderCore

/// The totals a FIT file states beside its samples.
public struct TrackSummary: Sendable {
    public struct Lap: Sendable {
        public var start: Double
        public var elapsed: Double
        public var active: Double
        public var distanceMetres: Double?
        public var averageBPM: Double?
        public init(start: Double, elapsed: Double, active: Double, distanceMetres: Double?, averageBPM: Double?) {
            self.start = start; self.elapsed = elapsed; self.active = active
            self.distanceMetres = distanceMetres; self.averageBPM = averageBPM
        }
    }
    public var elapsed: Double
    public var movingSeconds: Double?
    public var distanceMetres: Double?
    public var gainMetres: Double?
    public var lossMetres: Double?
    public var averageBPM: Double?
    public var maximumBPM: Double?
    public var utcOffsetSeconds: Int
    public var laps: [Lap]

    public init(elapsed: Double, movingSeconds: Double?, distanceMetres: Double?, gainMetres: Double?, lossMetres: Double?,
                averageBPM: Double?, maximumBPM: Double?, utcOffsetSeconds: Int, laps: [Lap]) {
        self.elapsed = elapsed; self.movingSeconds = movingSeconds; self.distanceMetres = distanceMetres
        self.gainMetres = gainMetres; self.lossMetres = lossMetres; self.averageBPM = averageBPM; self.maximumBPM = maximumBPM
        self.utcOffsetSeconds = utcOffsetSeconds; self.laps = laps
    }
}

/// FIT activity files, through Garmin's SDK. https://developer.garmin.com/fit/file-types/activity/
public enum FITFile {
    private static let semicircles = 2_147_483_648.0 / 180

    // ── Write ──

    /// The same run always gives the same bytes.
    public static func write(_ track: Track, summary: TrackSummary) throws -> Data {
        let encoder = Encoder()
        func date(_ seconds: Double) -> DateTime {
            // FIT counts whole seconds, so round instead of cutting off.
            DateTime(date: Date(timeIntervalSince1970: (track.startedAt.timeIntervalSince1970 + seconds).rounded()))
        }
        let file = FileIdMesg()
        try file.setType(.activity)
        try file.setManufacturer(.development)
        try file.setProduct(0)
        try file.setTimeCreated(date(0))
        encoder.write(mesg: file)

        // Samples and timer events go in time order.
        enum Entry { case samples([Track.Sample]), timer(EventType) }
        var entries: [(second: UInt32, order: Int, entry: Entry)] = []
        for period in track.periods {
            entries.append((date(period.start).timestamp, 0, .timer(.start)))
            entries.append((date(period.end).timestamp, 2, .timer(.stopAll)))
        }
        for (second, samples) in Dictionary(grouping: track.samples, by: { date($0.seconds).timestamp }) {
            entries.append((second, 1, .samples(samples)))
        }
        entries.sort { ($0.second, $0.order) < ($1.second, $1.order) }
        for entry in entries {
            switch entry.entry {
            case .timer(let type):
                let event = EventMesg()
                try event.setTimestamp(DateTime(timestamp: entry.second))
                try event.setEvent(.timer)
                try event.setEventType(type)
                encoder.write(mesg: event)
            case .samples(let samples):
                let record = RecordMesg()
                try record.setTimestamp(DateTime(timestamp: entry.second))
                for sample in samples {
                    if let position = sample.position {
                        try record.setPositionLat(Int32(clamping: Int((position.latitude * semicircles).rounded())))
                        try record.setPositionLong(Int32(clamping: Int((position.longitude * semicircles).rounded())))
                    }
                    if let altitude = sample.altitudeMetres, (-500...12_000).contains(altitude) { try record.setEnhancedAltitude(altitude) }
                    if let distance = sample.distanceMetres, (0...40_000_000).contains(distance) { try record.setDistance(distance) }
                    if let accuracy = sample.accuracyMetres, (0...254).contains(accuracy) { try record.setGpsAccuracy(UInt8(accuracy.rounded())) }
                    if let bpm = byte(sample.heartRate) { try record.setHeartRate(bpm) }
                }
                encoder.write(mesg: record)
            }
        }

        for (index, value) in summary.laps.enumerated() {
            let lap = LapMesg()
            try lap.setMessageIndex(MessageIndex(UInt16(clamping: index)))
            try lap.setTimestamp(date(value.start + value.elapsed))
            try lap.setStartTime(date(value.start))
            try lap.setEvent(.lap)
            try lap.setEventType(.stop)
            try lap.setTotalElapsedTime(value.elapsed)
            try lap.setTotalTimerTime(value.active)
            if let distance = value.distanceMetres { try lap.setTotalDistance(distance) }
            if let bpm = byte(value.averageBPM) { try lap.setAvgHeartRate(bpm) }
            encoder.write(mesg: lap)
        }
        let session = SessionMesg()
        try session.setMessageIndex(MessageIndex(0))
        try session.setTimestamp(date(summary.elapsed))
        try session.setStartTime(date(0))
        try session.setEvent(.lap)
        try session.setEventType(.stop)
        try session.setSport(.running)
        try session.setTotalElapsedTime(summary.elapsed)
        try session.setTotalTimerTime(track.activeSeconds)
        if let moving = summary.movingSeconds { try session.setTotalMovingTime(moving) }
        if let distance = summary.distanceMetres { try session.setTotalDistance(distance) }
        if let gain = summary.gainMetres { try session.setTotalAscent(UInt16(clamping: Int(gain.rounded()))) }
        if let loss = summary.lossMetres { try session.setTotalDescent(UInt16(clamping: Int(loss.rounded()))) }
        if let bpm = byte(summary.averageBPM) { try session.setAvgHeartRate(bpm) }
        if let bpm = byte(summary.maximumBPM) { try session.setMaxHeartRate(bpm) }
        try session.setFirstLapIndex(0)
        try session.setNumLaps(UInt16(clamping: summary.laps.count))
        encoder.write(mesg: session)

        let activity = ActivityMesg()
        let end = date(summary.elapsed)
        try activity.setTimestamp(end)
        try activity.setLocalTimestamp(LocalDateTime(clamping: Int(end.timestamp) + summary.utcOffsetSeconds))
        try activity.setTotalTimerTime(track.activeSeconds)
        try activity.setNumSessions(1)
        try activity.setType(.manual)
        try activity.setEvent(.activity)
        try activity.setEventType(.stop)
        encoder.write(mesg: activity)
        return encoder.close()
    }

    private static func byte(_ value: Double?) -> UInt8? {
        value.flatMap { $0.isFinite && (1...254).contains($0.rounded()) ? UInt8($0.rounded()) : nil }
    }

    // ── Read ──

    private final class Reader: MesgListener {
        struct Timer { let seconds: UInt32; let runs: Bool }
        var timers: [Timer] = []
        var samples: [(second: UInt32, sample: Track.Sample)] = []

        func onMesg(_ mesg: Mesg) throws {
            switch mesg.mesgNum {
            case MesgNum.record.rawValue:
                let record = RecordMesg(mesg: mesg)
                guard let time = record.getTimestamp()?.timestamp else { return }
                guard samples.count < TrackFile.maximumSamples else { throw TrackFileError.unreadable }
                var position: RoutePoint?
                if let latitude = record.getPositionLat(), let longitude = record.getPositionLong() {
                    position = XMLTrackReader.position(Double(latitude) / semicircles, Double(longitude) / semicircles)
                }
                samples.append((time, Track.Sample(
                    seconds: 0, position: position, altitudeMetres: record.getEnhancedAltitude() ?? record.getAltitude(),
                    distanceMetres: record.getDistance(), heartRate: record.getHeartRate().map(Double.init),
                    accuracyMetres: record.getGpsAccuracy().map(Double.init))))
            case MesgNum.event.rawValue:
                let event = EventMesg(mesg: mesg)
                guard event.getEvent() == .timer, let time = event.getTimestamp()?.timestamp else { return }
                switch event.getEventType() {
                case .start?: timers.append(Timer(seconds: time, runs: true))
                case .stop?, .stopAll?, .stopDisable?, .stopDisableAll?: timers.append(Timer(seconds: time, runs: false))
                default: break
                }
            default: break
            }
        }
    }

    static func read(_ data: Data) throws -> Track {
        let reader = Reader()
        do {
            let decoder = Decoder(stream: FITSwiftSDK.InputStream(data: data))
            decoder.addMesgListener(reader)
            try decoder.read()
        } catch { throw TrackFileError.unreadable }
        let timers = reader.timers.enumerated().sorted { ($0.element.seconds, $0.offset) < ($1.element.seconds, $1.offset) }.map(\.element)
        guard let first = (reader.samples.map(\.second) + timers.map(\.seconds)).min(),
              let last = (reader.samples.map(\.second) + timers.map(\.seconds)).max() else { throw TrackFileError.noTimes }
        var periods: [Track.Period] = [], open: UInt32? = timers.first?.runs == true ? nil : first
        for timer in timers {
            if timer.runs { open = open ?? timer.seconds }
            else if let start = open {
                periods.append(.init(start: Double(start - first), end: Double(timer.seconds - first)))
                open = nil
            }
        }
        if let start = open, last > start { periods.append(.init(start: Double(start - first), end: Double(last - first))) }
        return Track(startedAt: DateTime(timestamp: first).date, periods: periods, samples: reader.samples.map { second, sample in
            var sample = sample
            sample.seconds = Double(second - first)
            return sample
        })
    }
}
