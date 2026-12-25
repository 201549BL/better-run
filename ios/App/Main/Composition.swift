import Atproto
import Foundation
import RecorderCore
import RunSpace
import SQLiteRecordingStore
import UIKit

/// Puts the app together once, at launch. Nothing else decides which store, session or clock is used.
@MainActor
enum Composition {
    static func makeModel() -> RunModel {
        let clock = SystemRecordingClock()
        do {
            let data = try AppData()
            let capture = AppleCapture(clock: clock, preferences: data.preferences)
            let session = signInServer.map { AtprotoSession(origin: $0, store: data.session) }
            do {
                let store = try SQLiteStore(url: folder("Recordings", in: data).appendingPathComponent("recordings.sqlite"))
                let protection = Self.protection(of: store)
                let recorder = Recorder(store: store, driver: capture, clock: clock)
                capture.recorder = recorder
                let account = account(data, session: session, recorder: recorder)
                return RunModel(capture: capture, account: account, recorder: recorder, protection: protection)
            } catch {
                let account = AccountModel(session: session, preferences: data.preferences)
                return RunModel(capture: capture, account: account, storageError: error)
            }
        } catch {
            // Without a folder there is nothing to record into or to upload.
            return RunModel(capture: AppleCapture(clock: clock, preferences: .standard),
                            account: AccountModel(session: nil, preferences: .standard), storageError: error)
        }
    }

    /// Recording works without the queue, so its problems are shown beside the account.
    private static func account(_ data: AppData, session: AtprotoSession?, recorder: Recorder) -> AccountModel {
        do {
            let queue = try RunQueue(directory: data.directory.appendingPathComponent("PendingRuns", isDirectory: true), recorder: recorder)
            let sync = RunSync(queue: queue, recorder: recorder, session: session,
                               device: .init(manufacturer: "Apple", model: UIDevice.current.model))
            return AccountModel(session: session, preferences: data.preferences, queue: queue, sync: sync)
        } catch {
            return AccountModel(session: session, preferences: data.preferences, storageIssue: AccountMessage.phoneStorage(error))
        }
    }

    private static var signInServer: URL? {
        var address = Bundle.main.object(forInfoDictionaryKey: "BetterRunSignInURL") as? String
        #if DEBUG
        address = ProcessInfo.processInfo.environment["BETTER_RUN_SIGN_IN_URL"] ?? address
        #endif
        return address.flatMap(AtprotoSession.origin)
    }

    /// A folder that iPhone backups leave out.
    private static func folder(_ name: String, in data: AppData) throws -> URL {
        var directory = data.directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory
    }

    /// For the recording details only, so a failure to read it is no reason to stop.
    private nonisolated static func protection(of store: SQLiteStore) -> String {
        guard let files = try? store.protectionDescription() else { return "File protection can’t be read." }
        return files.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
    }
}
