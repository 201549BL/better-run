import ActivityKit
import Foundation

struct RunActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        let activeSeconds: TimeInterval
        /// The date when `activeSeconds` was measured, or nil while paused.
        let runningSince: Date?
        let distanceMetres: Double?
        let secondsPerKilometre: Double?
    }

    let runID: UUID
}
