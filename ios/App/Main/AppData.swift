import Atproto
import Foundation

/// Where this app keeps what it stores.
struct AppData {
    let directory: URL
    let preferences: UserDefaults
    let session: any AtprotoSessionStore

    init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        #if DEBUG
        // A UI test names a place of its own, so it can't see the runs of an earlier test.
        if let test = ProcessInfo.processInfo.environment["BETTER_RUN_TEST_DATA"], let preferences = UserDefaults(suiteName: "test.\(test)") {
            let tests = support.appendingPathComponent("UITests", isDirectory: true)
            // Earlier tests' leftovers only take space.
            for old in (try? FileManager.default.contentsOfDirectory(atPath: tests.path)) ?? [] where old != test {
                try? FileManager.default.removeItem(at: tests.appendingPathComponent(old))
            }
            directory = tests.appendingPathComponent(test, isDirectory: true)
            self.preferences = preferences
            session = KeychainSessionStore(service: "no.eirikbjorndal.BetterRun.test.\(test)")
            return
        }
        #endif
        directory = support
        preferences = .standard
        session = KeychainSessionStore()
    }
}
