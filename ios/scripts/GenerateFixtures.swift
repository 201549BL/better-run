import Foundation
import CryptoKit

@main struct GenerateFixtures {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw NSError(domain: "Usage: generate-fixtures NEW_OUTPUT_DIRECTORY", code: 1)
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            throw NSError(domain: "Fixture destination already exists", code: 2)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let start = Date(timeIntervalSince1970: 1_700_000_000.25)
        func uuid(_ number: Int) -> UUID {
            UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!
        }
        func mark(_ offset: Double) -> TimeMark {
            TimeMark(utc: start.addingTimeInterval(offset), uptime: 1_000 + offset, epoch: uuid(200))
        }
        func location(_ id: String, _ offset: Double, _ latitude: Double, _ accuracy: Double = 5) -> GPSObservation {
            GPSObservation(id: id, observedAt: start.addingTimeInterval(offset), delivered: mark(offset + 0.125),
                           latitude: latitude, longitude: 0, horizontalAccuracy: accuracy,
                           altitude: -2.5, source: "synthetic")
        }
        func recording(_ index: Int, format: Int, heartRate: HeartRateChoice) -> RecordingInspection {
            let run = RunRecord(id: RunID(uuid(index)), generation: uuid(100 + index), state: .saved,
                                startedAt: start, endedAt: start.addingTimeInterval(20), localOffsetSeconds: 3_600,
                                appVersion: "sync-fixture", formatVersion: format, heartRate: heartRate,
                                activeSeconds: 20,
                                intervals: [ActiveInterval(start: start, end: start.addingTimeInterval(20), seconds: 20, clockAmbiguous: false)],
                                checkpoint: mark(20), revision: 10)
            return RecordingInspection(run: run,
                                       locations: [location("fix/first", 0.5, 0), location("fix/middle", 10.5, 0), location("fix/last", 19.5, 0)],
                                       heartRates: [], events: [],
                                       checkpoints: [TimingCheckpoint(at: mark(20), state: .saved, activeSeconds: 20)], cursor: nil)
        }
        let gps = recording(1, format: 1, heartRate: .gpsOnly)
        let legacySource = CaptureSource(id: "fixture-healthkit", name: "Fixture \"belt\" · ø", bundleIdentifier: "test.fixture")
        var legacy = recording(2, format: 1, heartRate: .source(legacySource))
        legacy.heartRates = [HRObservation(id: "legacy/series/0", sampleID: uuid(300), seriesIndex: 0,
                                         start: start.addingTimeInterval(0.5), end: start.addingTimeInterval(5.5),
                                         bpm: 100, delivered: mark(6), source: legacySource)]
        legacy.cursor = Data([0, 255, 127])
        let belt = CaptureSource.bluetooth(peripheral: uuid(400), name: "Synthetic HRM")
        var bluetooth = recording(3, format: 2, heartRate: .source(belt))
        bluetooth.run.activeSeconds = 15
        bluetooth.run.intervals = [
            ActiveInterval(start: start, end: start.addingTimeInterval(10), seconds: 10, clockAmbiguous: false),
            ActiveInterval(start: start.addingTimeInterval(15), end: start.addingTimeInterval(20), seconds: 5, clockAmbiguous: false)
        ]
        bluetooth.locations = [location("gps/a", 0.5, 0), location("gps/b", 5.5, 0.0001),
                               location("gps/poor", 7.5, 0.00015, 80), location("gps/paused", 11, 0.5),
                               location("gps/c", 15.5, 0.0002), location("gps/d", 19.5, 0.0003)]
        let packets: [(String, Double, [UInt8])] = [
            ("hr/a", 1, [16, 100, 0, 4]), ("hr/repeated", 5.5, [16, 100, 0, 4]),
            ("hr/zero", 7, [0, 0]), ("hr/empty", 8, []), ("hr/truncated", 9, [1, 52]),
            ("hr/paused", 11, [1, 44, 1]), ("hr/contact", 13, [4, 100]),
            ("hr/resumed", 15.5, [24, 120, 3, 0, 0, 4])
        ]
        bluetooth.heartRates = packets.map { HRObservation(id: $0.0, packet: Data($0.2), delivered: mark($0.1), source: belt) }
        var pause = RecordingEvent(at: mark(10), kind: .pause, detail: "Synthetic pause\nRaw evidence stays intact.")
        pause.id = uuid(500)
        var resume = RecordingEvent(at: mark(15), kind: .resume, detail: "")
        resume.id = uuid(501)
        bluetooth.events = [pause, resume]
        bluetooth.checkpoints = [TimingCheckpoint(at: mark(10), state: .paused, activeSeconds: 10),
                                 TimingCheckpoint(at: mark(15), state: .recording, activeSeconds: 10),
                                 TimingCheckpoint(at: mark(20), state: .saved, activeSeconds: 15)]
        var late = bluetooth
        late.run.revision = 11
        late.locations.append(GPSObservation(id: "gps/late", observedAt: start.addingTimeInterval(9.75),
                                            delivered: mark(21), latitude: 0.00019, longitude: 0, horizontalAccuracy: 5))
        var lateEvent = RecordingEvent(at: mark(21), kind: .lateArrival, detail: "Synthetic late GPS before the frozen finish.")
        lateEvent.id = uuid(502)
        late.events.append(lateEvent)
        var empty = recording(4, format: 2, heartRate: .gpsOnly)
        empty.locations = []
        // 1.4 km at 3 m/s, standing still for a minute and paused for half of one. Heart rate comes five times as often
        // at the higher rate, so an average of the readings isn't the average over time.
        var splits = recording(5, format: 2, heartRate: .source(belt))
        let pauseStart = 300.0, pauseEnd = 330.0, finish = 560.0
        splits.run.endedAt = start.addingTimeInterval(finish)
        splits.run.activeSeconds = finish - (pauseEnd - pauseStart)
        splits.run.checkpoint = mark(finish)
        splits.run.intervals = [
            ActiveInterval(start: start, end: start.addingTimeInterval(pauseStart), seconds: pauseStart, clockAmbiguous: false),
            ActiveInterval(start: start.addingTimeInterval(pauseEnd), end: start.addingTimeInterval(finish), seconds: finish - pauseEnd, clockAmbiguous: false)
        ]
        var metres = 0.0
        splits.locations = stride(from: 0.0, through: finish, by: 5).map { time in
            let isStill = (201...260).contains(time) || (pauseStart + 1...pauseEnd).contains(time)
            if time > 0, !isStill { metres += 15 }
            return location("gps/\(Int(time))", time, metres / 111_194.93)
        }
        let readings = stride(from: 0.0, to: 100, by: 5).map { ($0, UInt8(120)) } + stride(from: 100.0, through: 160, by: 1).map { ($0, UInt8(160)) }
        splits.heartRates = readings.map { time, bpm in
            HRObservation(id: "hr/\(Int(time))", packet: Data([0, bpm]), delivered: mark(time), source: belt)
        }
        splits.checkpoints = [TimingCheckpoint(at: mark(finish), state: .saved, activeSeconds: splits.run.activeSeconds)]
        let fixtures = [("legacy-gps.json", gps), ("legacy-healthkit.json", legacy),
                        ("bluetooth-r10.json", bluetooth), ("bluetooth-r11.json", late), ("empty.json", empty),
                        ("splits.json", splits)]
        func value(_ number: Double?) -> Any { number.map { $0 as Any } ?? NSNull() }
        var index: [[String: Any]] = []
        for (name, inspection) in fixtures {
            let raw = try inspection.json()
            try raw.write(to: directory.appendingPathComponent(name), options: .atomic)
            let metrics = RunMetricsCalculator.calculate(inspection)
            index.append([
                "file": name, "runID": inspection.run.id.description, "generation": inspection.run.generation.uuidString,
                "revision": inspection.run.revision, "formatVersion": inspection.run.formatVersion,
                "byteCount": raw.count, "sha256": SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(),
                "calculationVersion": metrics.source.calculationVersion,
                "summary": ["activeSeconds": value(metrics.summary.activeSeconds), "elapsedSeconds": value(metrics.summary.elapsedSeconds),
                            "distanceMetres": value(metrics.summary.distanceMetres), "secondsPerKilometre": value(metrics.summary.secondsPerKilometre)],
                "heartRate": ["averageBPM": value(metrics.heartRate.averageBPM), "maximumBPM": value(metrics.heartRate.maximumBPM),
                              "coveredActiveSeconds": metrics.heartRate.coveredActiveSeconds],
                "stoppedSeconds": value(metrics.movement?.stoppedSeconds),
                "splits": metrics.splits.map { split in
                    ["kind": String(describing: split.kind), "distanceMetres": split.distanceMetres, "activeSeconds": split.activeSeconds,
                     "secondsPerKilometre": value(split.secondsPerKilometre),
                     "averageBPM": value(metrics.splitHeartRates[split.ordinal]?.averageBPM)] as [String: Any]
                },
                "issues": metrics.issues.map(\.rawValue).sorted()
            ])
        }
        try JSONSerialization.data(withJSONObject: index, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("index.json"), options: .atomic)
        print("Generated \(fixtures.count) synthetic fixtures through production Swift export and metrics.")
    }
}
