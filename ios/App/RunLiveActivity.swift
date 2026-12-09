import ActivityKit
import Foundation
import OSLog
import RecorderCore
import UIKit

@MainActor
final class RunLiveActivity {
    private typealias LiveActivity = Activity<RunActivityAttributes>

    private struct Presentation {
        let runID: UUID
        let intervalStart: Date?
        let state: RunActivityAttributes.ContentState

        var content: ActivityContent<RunActivityAttributes.ContentState> {
            ActivityContent(state: state, staleDate: intervalStart.map { _ in Date.now.addingTimeInterval(75) })
        }
    }

    private enum Work {
        case clearPreviousActivities
        case start(Presentation)
        case update(activityID: String, Presentation)
        case end(activityID: String)
    }

    private let clock = ContinuousClock()
    private let logger = Logger(subsystem: "no.eirikbjorndal.BetterRun", category: "RunLiveActivity")
    private var desired: Presentation?
    private var activityID: String?
    private var sent: (presentation: Presentation, at: ContinuousClock.Instant)?
    private var startFailedAt: ContinuousClock.Instant?
    private var clearedPreviousActivities = false
    private var updating = false

    func refresh(snapshot: RecorderSnapshot?, summary: LiveRunSummary?) {
        guard let snapshot, let run = snapshot.run, [.recording, .paused].contains(run.state),
              !snapshot.captureStoppedForBacklog else {
            desired = nil
            startFailedAt = nil
            schedule()
            return
        }

        let previous = desired?.runID == run.id.value ? desired?.state : nil
        if previous == nil { startFailedAt = nil }
        let running = run.state == .recording
        desired = Presentation(
            runID: run.id.value,
            intervalStart: running ? run.intervals.last?.start : nil,
            state: .init(
                activeSeconds: snapshot.liveActiveSeconds,
                runningSince: running ? .now : nil,
                distanceMetres: summary.map(\.distanceMetres) ?? previous?.distanceMetres,
                secondsPerKilometre: summary.map(\.secondsPerKilometre) ?? previous?.secondsPerKilometre
            )
        )
        schedule()
    }

    private func schedule() {
        guard !updating, nextWork() != nil else { return }
        updating = true
        Task {
            while let work = nextWork() { await perform(work) }
            updating = false
        }
    }

    private func nextWork() -> Work? {
        if !clearedPreviousActivities { return .clearPreviousActivities }
        if let activityID, let sent {
            guard let desired, desired.runID == sent.presentation.runID else { return .end(activityID: activityID) }
            let elapsed = sent.at.duration(to: clock.now)
            let before = sent.presentation
            let state = desired.state
            let changed = before.state.distanceMetres != state.distanceMetres
                || before.state.secondsPerKilometre != state.secondsPerKilometre
            let heartbeat = state.runningSince != nil && elapsed >= .seconds(30)
            if before.intervalStart != desired.intervalStart || heartbeat || (changed && elapsed >= .seconds(5)) {
                return .update(activityID: activityID, desired)
            }
            return nil
        }
        guard let desired, UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        if let startFailedAt, startFailedAt.duration(to: clock.now) < .seconds(30) { return nil }
        return .start(desired)
    }

    private func perform(_ work: Work) async {
        switch work {
        case .clearPreviousActivities:
            // Relaunch recovers a recording as interrupted. End any display left by the old process.
            await Self.endActivities()
            clearedPreviousActivities = true
        case .start(let presentation):
            do {
                activityID = try LiveActivity.request(
                    attributes: RunActivityAttributes(runID: presentation.runID),
                    content: presentation.content,
                    pushType: nil
                ).id
                sent = (presentation, clock.now)
            } catch {
                startFailedAt = clock.now
                logger.debug("Could not start run Live Activity: \(error.localizedDescription, privacy: .private)")
            }
        case .update(let id, let presentation):
            sent = (presentation, clock.now)
            await Self.updateActivity(id, content: presentation.content)
        case .end(let id):
            activityID = nil
            sent = nil
            await Self.endActivities(matching: id)
        }
    }

    @concurrent
    private static func updateActivity(_ id: String, content: ActivityContent<RunActivityAttributes.ContentState>) async {
        if let activity = LiveActivity.activities.first(where: { $0.id == id }) {
            await activity.update(content)
        }
    }

    @concurrent
    private static func endActivities(matching id: String? = nil) async {
        for activity in LiveActivity.activities where id == nil || activity.id == id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
