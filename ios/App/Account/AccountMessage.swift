import Atproto
import Foundation
import os
import RecorderCore
import RunSpace
import TrackFiles

/// What the runner reads when something with their account fails. Each thing they can do has its own function,
/// because the same failure means something else for a sign-in than for an upload. Every case of every known error
/// is named here, so a new one doesn't build until someone has written its message.
enum AccountMessage {
    // ── What the runner was doing ──

    static func signIn(_ error: any Error) -> String {
        switch Failure(error) {
        case .account(.unknownHandle): "Better Run couldn’t find an account with that handle. Check the spelling, then try again."
        case .account(.unconfirmedHandle): "Better Run couldn’t look that handle up everywhere. Check the spelling and your connection, then try again."
        case .account(.unusableHost): "Your account’s server isn’t set up in a way Better Run can use, so you can’t sign in with this account."
        case .account(.denied), .account(.signedOut): "Your account’s server didn’t approve the sign-in. Try again."
        case .account(.unsupported): "Your account’s server doesn’t offer the access Better Run needs to save runs."
        case .account(.keychain): "This iPhone’s secure storage couldn’t keep the sign-in. Restart the iPhone, then try again."
        case .account(.unavailable): "Better Run couldn’t reach your account’s server. Check your connection, then try again."
        case .account(.signInServerUnavailable): "Better Run’s own server isn’t answering, so you can’t sign in right now. Try again later."
        case .account(.invalidResponse), .account(.rejected): "You aren’t signed in, because your account’s server gave an answer Better Run doesn’t understand. Try again later."
        case .run, .recording, .file, .unexpected: "You aren’t signed in, because of a problem in Better Run."
        }
    }

    static func signOut(_ error: any Error) -> String {
        switch Failure(error) {
        case .account(.keychain): "This iPhone’s secure storage couldn’t remove the sign-in, so it may come back when Better Run opens again. If it does, sign out again."
        case .account, .run, .recording, .file, .unexpected: "Better Run couldn’t confirm that you’re signed out. Open it again to check."
        }
    }

    /// The session kept on this iPhone couldn't be read.
    static func session(_ error: any Error) -> String {
        switch Failure(error) {
        case .account(.keychain): "Better Run couldn’t read your sign-in from this iPhone’s secure storage. New runs stay on this iPhone. Sign in again to upload them."
        case .account, .run, .recording, .file, .unexpected: "Better Run couldn’t read your sign-in. New runs stay on this iPhone. Sign in again to upload them."
        }
    }

    static func assign(_ error: any Error) -> String {
        if case .run(.conflict) = Failure(error) { return "This run already belongs to another account. It’s still on this iPhone." }
        return "This run wasn’t added to your account. " + reason(error)
    }

    /// The recorder's original goes only after the account has the run, so it is still here. The account may have
    /// the run too, when it's the reply that was lost.
    static func upload(_ error: any Error) -> String {
        switch Failure(error) {
        case .account(.unavailable): "Your account’s server can’t be reached. The run is on this iPhone, and uploads when the server answers."
        case .account(.signInServerUnavailable): "Better Run’s own server can’t renew your sign-in right now. The run is on this iPhone, and uploads later."
        case .account(.rejected(status: 413, _)): "This run is larger than your account’s server accepts. It’s still on this iPhone."
        case .run(.conflict): "Your account has a different run in this one’s place. This run is still on this iPhone."
        case .recording(.missing): "Better Run couldn’t confirm that this run is in your account, and its recording is no longer on this iPhone."
        case .account, .run, .recording, .file, .unexpected: "Better Run couldn’t confirm that this run is in your account. It’s still on this iPhone. " + reason(error)
        }
    }

    static func delete(_ error: any Error) -> String { "Better Run couldn’t confirm that the run was deleted. " + reason(error) }

    static func cleanup(_ error: any Error) -> String { "Your account is up to date, but this iPhone’s copy couldn’t be removed. " + reason(error) }

    static func history(_ error: any Error) -> String { "Better Run couldn’t load your runs. " + reason(error) }

    static func open(_ error: any Error) -> String {
        switch Failure(error) {
        case .file(.unreadable): "Better Run can’t read the track saved with this run. It may be damaged, or of a kind Better Run doesn’t know."
        case .file(.noTimes): "The track saved with this run has no times, so Better Run can’t draw it."
        case .run(.damaged): "The track saved with this run isn’t the one its record describes, so Better Run doesn’t show it."
        case .account, .run, .recording, .unexpected: "Better Run couldn’t load this run’s track. " + reason(error)
        }
    }

    static func uploadAgain(_ error: any Error) -> String {
        if case .run(.damaged) = Failure(error) { return "This iPhone’s copy of the run is damaged, so it can’t be uploaded again." }
        return "This run isn’t in your account yet. " + reason(error)
    }

    static func phoneStorage(_ error: any Error) -> String { "Better Run couldn’t read which runs to upload. " + reason(error) }

    // ── Why, and what to do ──

    /// The part that is the same whatever the runner was doing.
    private static func reason(_ error: any Error) -> String {
        switch Failure(error) {
        case .account(let error): reason(error)
        case .run(let error): reason(error)
        case .recording(let error): RecordingMessage.reason(error)
        case .file(.unreadable), .file(.noTimes): "Its track file can’t be read."
        case .unexpected: "It’s a problem in Better Run."
        }
    }

    private static func reason(_ error: AtprotoError) -> String {
        switch error {
        case .unavailable: "Check your connection, then try again."
        case .signedOut: "Sign in again to continue."
        case .unsupported: "Your account’s server doesn’t support private storage yet."
        case .signInServerUnavailable: "Better Run’s own server isn’t answering. Try again later."
        case .unknownHandle, .unconfirmedHandle, .unusableHost, .denied: "Sign out, then sign in again."
        case .invalidResponse: "Your account’s server gave an answer Better Run doesn’t understand. Try again later."
        case .rejected(status: 401, _), .rejected(status: 403, _): "Your account’s server doesn’t let Better Run do this. Sign out, then sign in again."
        case .rejected(let status, let name): "Your account’s server refused it (\(name ?? String(status)))."
        case .keychain: "This iPhone’s secure storage can’t be read. Restart the iPhone, then try again."
        }
    }

    private static func reason(_ error: RunSpaceError) -> String {
        switch error {
        case .unfinished: "The run isn’t finished."
        case .damaged: "The file your account has isn’t the one this iPhone sent. Try again."
        case .conflict: "It belongs to another run."
        case .phoneFull: "This iPhone’s storage is full. Free some space, then try again."
        case .phoneStorage: "This iPhone couldn’t read or write one of Better Run’s files. Restart the iPhone, then try again."
        }
    }

    /// A failure, by the part of the app that names it.
    private enum Failure {
        case account(AtprotoError)
        case run(RunSpaceError)
        case recording(StoreError)
        case file(TrackFileError)
        /// Nothing is known to fail this way, so it is a bug.
        case unexpected

        init(_ error: any Error) {
            switch error {
            case let error as AtprotoError: self = .account(error)
            case let error as RunSpaceError: self = .run(error)
            case let error as StoreError: self = .recording(error)
            case let error as TrackFileError: self = .file(error)
            default:
                Logger(subsystem: "no.eirikbjorndal.BetterRun", category: "account")
                    .fault("Unexpected failure: \(String(reflecting: error), privacy: .private)")
                self = .unexpected
            }
        }
    }
}
