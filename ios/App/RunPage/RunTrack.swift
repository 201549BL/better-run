import Foundation
import RecorderCore
import RunSpace
import TrackFiles

/// A run's track, ready to draw and to share. Every run opens through this, whichever app saved it.
nonisolated final class RunTrack: Sendable {
    let metrics: TrackMetrics
    /// The track as a file for other apps. It is removed when this is released.
    let exportURL: URL
    let formatName: String

    init(_ file: RunFile) throws {
        metrics = TrackMetrics(file.track)
        formatName = "." + file.format.rawValue
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = file.track.startedAt.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
                                                           locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        exportURL = folder.appendingPathComponent("Run \(name)\(formatName)")
        try file.data.write(to: exportURL, options: .completeFileProtectionUnlessOpen)
    }

    // iOS empties the temporary folder itself, so a leftover file does no harm.
    deinit { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent()) }
}
