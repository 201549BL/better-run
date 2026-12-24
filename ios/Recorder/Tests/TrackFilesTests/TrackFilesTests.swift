import Foundation
import RecorderCore
import Testing
@testable import TrackFiles

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func madeUpRun() -> (Track, TrackSummary) {
    var samples: [Track.Sample] = []
    for second in 0...600 where !(301..<400).contains(second) {
        let seconds = Double(second)
        samples.append(Track.Sample(seconds: seconds, position: RoutePoint(latitude: 59.9 + seconds * 0.00003, longitude: -10.7),
                                    altitudeMetres: 20 + seconds / 10, distanceMetres: seconds * 3,
                                    heartRate: Double(140 + second / 60), accuracyMetres: 5))
    }
    let track = Track(startedAt: start, periods: [.init(start: 0, end: 300), .init(start: 400, end: 600)], samples: samples)
    let summary = TrackSummary(elapsed: 600, movingSeconds: 480, distanceMetres: 1800, gainMetres: 60, lossMetres: 0, averageBPM: 145,
                               maximumBPM: 150, utcOffsetSeconds: 3600,
                               laps: [.init(start: 0, elapsed: 433, active: 333, distanceMetres: 1000, averageBPM: 143),
                                      .init(start: 433, elapsed: 167, active: 167, distanceMetres: 800, averageBPM: 148)])
    return (track, summary)
}

@Test func aRunSurvivesFIT() throws {
    let (track, summary) = madeUpRun()
    let file = try FITFile.write(track, summary: summary)
    #expect(TrackFile(file) == .fit)
    #expect(try FITFile.write(track, summary: summary) == file)
    let read = try TrackFile.read(file)
    #expect(read.startedAt == start)
    #expect(read.periods == track.periods)
    #expect(read.samples.count == track.samples.count)
    for (read, written) in zip(read.samples, track.samples) {
        #expect(read.seconds == written.seconds && read.heartRate == written.heartRate)
        let position = try #require(read.position), original = try #require(written.position)
        #expect(abs(position.latitude - original.latitude) < 1e-6 && abs(position.longitude - original.longitude) < 1e-6)
        #expect(abs((read.altitudeMetres ?? 0) - written.altitudeMetres!) <= 0.2)
        #expect(abs((read.distanceMetres ?? 0) - written.distanceMetres!) <= 0.01)
    }
    let before = TrackMetrics(track), after = TrackMetrics(read)
    #expect(after.activeSeconds == before.activeSeconds && after.splits.count == before.splits.count)
    #expect(after.routeSegments.count == before.routeSegments.count)
}

@Test func damagedFITNeverCrashes() throws {
    let (track, summary) = madeUpRun()
    let file = try FITFile.write(track, summary: summary)
    #expect(throws: TrackFileError.self) { try TrackFile.read(file.prefix(file.count / 2)) }
    #expect(throws: TrackFileError.self) { try TrackFile.read(Data()) }
    #expect(throws: TrackFileError.self) { try TrackFile.read(Data("not a track".utf8)) }
    var random = SystemRandomNumberGenerator()
    for _ in 0..<60 {
        var damaged = file
        damaged[Int.random(in: 0..<min(400, file.count), using: &random)] ^= UInt8.random(in: 1...255, using: &random)
        _ = try? TrackFile.read(damaged)
    }
}

@Test func readsGPXWithSegmentsAndHeartRate() throws {
    let file = Data("""
    <?xml version="1.0"?>
    <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
    <metadata><time>2027-01-15T07:00:00Z</time></metadata><trk><name>Run</name>
    <trkseg>
    <trkpt lat="59.9" lon="10.7"><ele>12.5</ele><time>2027-01-15T08:00:00Z</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>140</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>
    <trkpt lat="59.9001" lon="10.7"><ele>13</ele><time>2027-01-15T08:00:04.500Z</time></trkpt>
    </trkseg><trkseg>
    <trkpt lat="59.9002" lon="10.7"><time>2027-01-15T10:01:00+02:00</time></trkpt>
    <trkpt lat="95" lon="10.7"><time>2027-01-15T08:01:05Z</time></trkpt>
    </trkseg></trk></gpx>
    """.utf8)
    let track = try TrackFile.read(file)
    #expect(track.periods == [.init(start: 0, end: 4.5), .init(start: 60, end: 65)])
    #expect(track.samples.map(\.seconds) == [0, 4.5, 60, 65])
    #expect(track.samples[0].heartRate == 140 && track.samples[0].altitudeMetres == 12.5)
    #expect(track.samples[3].position == nil)
}

@Test func readsTCXDistanceWithoutPositions() throws {
    let file = Data("""
    <?xml version="1.0"?><TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2"><Activities>
    <Activity Sport="Running"><Lap StartTime="2027-01-15T08:00:00Z"><DistanceMeters>99</DistanceMeters>
    <AverageHeartRateBpm><Value>99</Value></AverageHeartRateBpm><Track>
    <Trackpoint><Time>2027-01-15T08:00:00Z</Time><DistanceMeters>0</DistanceMeters><HeartRateBpm><Value>120</Value></HeartRateBpm></Trackpoint>
    <Trackpoint><Time>2027-01-15T08:00:05Z</Time><DistanceMeters>15.5</DistanceMeters><HeartRateBpm><Value>125</Value></HeartRateBpm></Trackpoint>
    </Track></Lap></Activity></Activities></TrainingCenterDatabase>
    """.utf8)
    let track = try TrackFile.read(file)
    #expect(track.samples.map(\.distanceMetres) == [0, 15.5])
    #expect(track.samples.map(\.heartRate) == [120, 125])
    #expect(TrackMetrics(track).splits.first?.distanceMetres == 15.5)
}

/// TCX starts a new list of points for every lap, so the time between two lists isn't always a pause.
@Test func backToBackLapsAreNotPauses() throws {
    func point(_ second: Int) -> String {
        "<Trackpoint><Time>2027-01-15T08:00:\(second < 10 ? "0" : "")\(second)Z</Time><DistanceMeters>\(second * 3)</DistanceMeters></Trackpoint>"
    }
    let file = Data(("<TrainingCenterDatabase><Lap><Track>" + (0...9).map(point).joined() + "</Track></Lap><Lap><Track>"
        + (10...19).map(point).joined() + "</Track></Lap></TrainingCenterDatabase>").utf8)
    let track = try TrackFile.read(file)
    #expect(track.periods == [.init(start: 0, end: 19)])
    #expect(TrackMetrics(track).splits.reduce(0) { $0 + $1.distanceMetres } == 57)
}

@Test func refusesXMLThatCanExpandOrHasNoTimes() {
    #expect(throws: TrackFileError.unreadable) {
        try TrackFile.read(Data("<!DOCTYPE gpx [<!ENTITY a \"aaaa\"><!ENTITY b \"&a;&a;\">]><gpx><trk><trkseg><trkpt lat=\"1\" lon=\"1\"><time>&b;</time></trkpt></trkseg></trk></gpx>".utf8))
    }
    #expect(throws: TrackFileError.noTimes) {
        try TrackFile.read(Data("<gpx><trk><trkseg><trkpt lat=\"1\" lon=\"1\"/><trkpt lat=\"1\" lon=\"2\"/></trkseg></trk></gpx>".utf8))
    }
}
