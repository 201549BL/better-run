import Foundation
import RecorderCore

public enum TrackFileError: Error, Equatable, Sendable {
    /// Not a complete FIT, GPX or TCX file.
    case unreadable
    /// It can be read, but nothing in it has a time.
    case noTimes
}

/// The track files the shared activity format allows. https://www.for-my.space/docs/conventions
public enum TrackFile: String, Sendable {
    case fit, gpx, tcx

    /// The format's own limit for an attached file.
    public static let maximumBytes = 50 * 1024 * 1024
    /// About eleven days at one sample a second.
    static let maximumSamples = 1_000_000

    /// Goes by what the file holds. Its declared type often says only "XML" or "binary".
    public init?(_ data: Data) {
        if data.count >= 12, data.dropFirst(8).prefix(4).elementsEqual(Data(".FIT".utf8)) {
            self = .fit
            return
        }
        let head = String(decoding: data.prefix(4_096), as: UTF8.self)
        if head.contains("<gpx") || head.contains(":gpx") { self = .gpx }
        else if head.contains("<TrainingCenterDatabase") || head.contains(":TrainingCenterDatabase") { self = .tcx }
        else { return nil }
    }

    public static func read(_ data: Data) throws -> Track {
        guard data.count <= maximumBytes, let format = TrackFile(data) else { throw TrackFileError.unreadable }
        let track = switch format {
        case .fit: try FITFile.read(data)
        case .gpx, .tcx: try XMLTrackReader.read(data)
        }
        guard track.samples.count > 1 || !track.periods.isEmpty else { throw TrackFileError.noTimes }
        return track
    }
}
