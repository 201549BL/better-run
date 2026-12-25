import CoreLocation
import os
import RecorderCore
import TrackFiles

/// What the runner reads when recording on this iPhone fails. `AccountMessage` does the same for their account.
enum RecordingMessage {
    // ── What the runner was doing ──

    /// There is no button for this. Opening the app again always tries again.
    static func open(_ error: any Error) -> String {
        let problem = "Better Run couldn’t open the recordings on this iPhone. "
        return switch error as? StoreError {
        case .full: problem + "The iPhone’s storage is full. Free some space, then open Better Run again."
        case .failed, .missing: problem + "Close Better Run, then open it again."
        case .damaged, .incompatibleEvidence, nil: problem + reason(error)
        }
    }
    static func start(_ error: any Error) -> String { "The run didn’t start. " + reason(error) }
    static func pause(_ error: any Error) -> String { "The run isn’t paused. " + reason(error) }
    static func resume(_ error: any Error) -> String { "The run didn’t continue. " + reason(error) }
    static func finish(_ error: any Error) -> String { "The run isn’t finished yet. " + reason(error) }
    static func save(_ error: any Error) -> String { "The run isn’t saved yet. " + reason(error) }
    static func discard(_ error: any Error) -> String { "The run isn’t discarded. " + reason(error) }
    static func retry(_ error: any Error) -> String { "The latest part of your run still isn’t saved. " + reason(error) }
    static func belt(_ error: any Error) -> String { "Your heart-rate belt didn’t change. " + reason(error) }
    static func details(_ error: any Error) -> String { "Better Run couldn’t load this run’s details. " + reason(error) }
    static func results(_ error: any Error) -> String { "Better Run couldn’t work out distance and pace. " + reason(error) }

    // ── What is wrong right now ──

    /// Shown until the recorder has saved what it holds.
    static func unsaved(_ issue: RecordingIssue) -> String {
        switch issue {
        case .notSaved(.full):
            "The latest part of your run isn’t saved, because this iPhone’s storage is full. Free some space, and keep Better Run open. It tries again every few seconds."
        case .notSaved(.damaged), .notSaved(.missing), .notSaved(.incompatibleEvidence), .notSaved(.failed):
            "The latest part of your run isn’t saved yet. Keep Better Run open. It tries again every few seconds."
        case .captureStopped: "The last readings before GPS and heart rate stopped aren’t saved yet. Keep Better Run open."
        case .notCollected(let error): "Better Run couldn’t collect the last readings of your run. " + reason(error)
        }
    }

    static func location(_ error: any Error) -> String {
        if (error as? CLError)?.code == .denied { return "Better Run can’t use your location. Allow it in Settings." }
        return "This iPhone can’t find its position right now. Better Run keeps trying."
    }

    static func heartRate(_ problem: HeartRateProblem) -> String {
        switch problem {
        case .noPermission: "Better Run can’t use Bluetooth. Allow it in Settings to connect your belt."
        case .bluetoothOff: "Bluetooth is off. Your belt connects when you turn it on. GPS isn’t affected."
        case .unsupported: "This device can’t connect to a heart-rate belt."
        case .notReady: "Bluetooth isn’t ready yet. GPS isn’t affected."
        case .noHeartRate: "This belt doesn’t send heart rate over Bluetooth. Better Run keeps trying. You can also choose a different belt."
        case .notConnected: "Your belt isn’t connected. Better Run keeps trying. GPS isn’t affected."
        }
    }

    // ── Why, and what to do ──

    static func reason(_ error: StoreError) -> String {
        switch error {
        case .full: "This iPhone’s storage is full. Free some space, then try again."
        case .damaged: "The recordings on this iPhone can’t be read. Don’t delete the app, because that deletes them too."
        case .missing: "This recording is no longer on this iPhone."
        case .incompatibleEvidence: "This recording is too old to add readings to. Save it, then start a new run."
        case .failed: "This iPhone couldn’t read or write Better Run’s recordings. Try again."
        }
    }

    private static func reason(_ error: any Error) -> String {
        switch error {
        case let error as StoreError: reason(error)
        case let error as RecorderError: reason(error)
        case let error as CaptureError: reason(error)
        case is TrackFileError: "It has no readings that Better Run can use."
        default:
            // Nothing is known to fail this way, so it is a bug.
            unexpected(error)
        }
    }

    private static func reason(_ error: RecorderError) -> String {
        switch error {
        case .invalidState, .staleCallback: "The recording changed in the meantime. Try again."
        case .backlogFull, .unsaved: "Better Run has to save what it recorded first. Tap Retry."
        }
    }

    private static func reason(_ error: CaptureError) -> String {
        switch error {
        case .beltNotReady: "Your heart-rate belt isn’t sending readings yet. Wear it, wait for a reading, then try again."
        case .oldHeartRate: "It used heart rate from the Health app, which Better Run no longer records. Save what you have, then start a new run."
        case .noPosition: "Better Run needs your precise location. Go outside, wait for GPS, then try again."
        }
    }

    private static func unexpected(_ error: any Error) -> String {
        Logger(subsystem: "no.eirikbjorndal.BetterRun", category: "recording")
            .fault("Unexpected failure: \(String(reflecting: error), privacy: .private)")
        return "It’s a problem in Better Run."
    }
}
