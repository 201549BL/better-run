import Atproto
import Foundation
import RecorderCore
import RunSpace

// Proves the whole path on a real account: sign in, refresh, save one run, read it back, delete it.
// swift run run-space-probe https://BETTER-RUN-SERVER handle.example recording.json
//
// Or adds exported recordings to the account and keeps them. Recordings already there are skipped.
// swift run run-space-probe import https://BETTER-RUN-SERVER handle.example recording.json...
//
// Or converts the runs that the first builds saved. Their original recordings go to FOLDER first.
// swift run run-space-probe convert https://BETTER-RUN-SERVER handle.example FOLDER

/// Keeps the session in memory, so nothing is left on this Mac.
private final class MemoryStore: AtprotoSessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() -> Data? { lock.withLock { data } }
    func write(_ data: Data?) { lock.withLock { self.data = data } }
}

var arguments = Array(CommandLine.arguments.dropFirst())
let importing = arguments.first == "import"
let converting = arguments.first == "convert"
if importing || converting { arguments.removeFirst() }
guard arguments.count == 3 || (importing && arguments.count > 3), let origin = URL(string: arguments[0]) else {
    print("Usage: run-space-probe https://SERVER HANDLE RECORDING.json")
    print("       run-space-probe import https://SERVER HANDLE RECORDING.json...")
    print("       run-space-probe convert https://SERVER HANDLE FOLDER")
    exit(2)
}

let session = AtprotoSession(origin: origin, store: MemoryStore())
let account = try await session.signIn(handle: arguments[1]) { page, _ in
    print("Approve Better Run in your browser. Then paste the address of the page you land on:")
    try Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: [page.absoluteString])
    guard let line = readLine(), let url = URL(string: line) else { throw CancellationError() }
    return url
}
print("✓ Signed in as \(account)")

let space = RunSpace(session: session)
let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: file) }

func prepare(_ path: String) async throws -> (RecordingInspection, PreparedRun) {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    let inspection = try decoder.decode(RecordingInspection.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    return (inspection, try PreparedRun(inspection: inspection, key: RecordKey.make(), clientID: await session.clientID(),
                                        device: .init(manufacturer: "Apple", model: importing ? "iPhone" : "Mac"), file: file))
}

if importing {
    try await space.prepare()
    var failed = false
    for path in arguments.dropFirst(2) {
        do {
            let (_, run) = try await prepare(path)
            let key = try await space.save(run, file: file, for: account)
            print(key == run.key ? "✓ Saved and verified \(path)" : "– Already saved: \(path)")
        } catch { failed = true; print("✗ \(path): \(error)") }
    }
    try await session.signOut()
    exit(failed ? 1 : 0)
}

if converting {
    let folder = URL(fileURLWithPath: arguments[2], isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var failed = false
    let keys = try await space.earlyRuns()
    if keys.isEmpty { print("✓ No runs need converting") }
    for key in keys {
        do {
            try await space.convert(key) { try $0.write(to: folder.appendingPathComponent("\(key).json"), options: .atomic) }
            print("✓ Converted \(key)")
        } catch { failed = true; print("✗ \(key): \(error)") }
    }
    try await session.signOut()
    exit(failed ? 1 : 0)
}

try await session.refresh()
print("✓ Refreshed the session")
let (inspection, run) = try await prepare(arguments[2])

try await space.prepare()
print("✓ The private ring is ready")
var failed = false
@MainActor func check(_ passed: Bool, _ success: String, _ failure: String) {
    if !passed { failed = true }
    print(passed ? "✓ \(success)" : "✗ \(failure)")
}
do {
    let key = try await space.save(run, file: file, for: account)
    guard key == run.key else {
        print("✗ This workout is already in the account, so nothing was tested")
        try await session.signOut()
        exit(1)
    }
    print("✓ Saved and verified the run")
    _ = try await space.save(run, file: file, for: account)
    let copies = try await space.list().runs.filter { $0.key == run.key && !$0.isPublic }
    check(copies.count == 1, "A retry left one copy", "Found \(copies.count) copies")
    var track: RunFile?
    if let copy = copies.first { track = try await space.file(for: copy) }
    check(track?.data == (try RunDocument(inspection).file), "Read back the identical file", "The file differs")
} catch { check(false, "", "\(error)") }
try await space.delete(run.key)
let remaining = try await space.list().runs.contains { $0.key == run.key && !$0.isPublic }
check(!remaining, "Deleted the test run", "The test run is still there")
try await session.signOut()
print("✓ Signed out")
exit(failed ? 1 : 0)
