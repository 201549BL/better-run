import Atproto
import Foundation
import RecorderCore
import RunSpace

// Proves the whole path on a real account: sign in, refresh, save one run, read it back, delete it.
// swift run run-space-probe https://BETTER-RUN-SERVER handle.example recording.json
//
// Or adds exported recordings to the account and keeps them. Recordings already there are skipped.
// swift run run-space-probe import https://BETTER-RUN-SERVER handle.example recording.json...

/// Keeps the session in memory, so nothing is left on this Mac.
private final class MemoryStore: AtprotoSessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func read() -> Data? { lock.withLock { data } }
    func write(_ data: Data?) { lock.withLock { self.data = data } }
}

var arguments = Array(CommandLine.arguments.dropFirst())
let importing = arguments.first == "import"
if importing { arguments.removeFirst() }
guard arguments.count == 3 || (importing && arguments.count > 3), let origin = URL(string: arguments[0]) else {
    print("Usage: run-space-probe https://SERVER HANDLE RECORDING.json")
    print("       run-space-probe import https://SERVER HANDLE RECORDING.json...")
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

func prepare(_ path: String, key: (RecordingInspection) -> String) async throws -> (RecordingInspection, PreparedRun) {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    let inspection = try decoder.decode(RecordingInspection.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    return (inspection, try PreparedRun(inspection: inspection, key: key(inspection), clientID: await session.clientID(),
                                        device: .init(manufacturer: "Apple", model: importing ? "iPhone" : "Mac"), file: file))
}

if importing {
    try await space.prepare()
    var saved: Set<String> = []
    var cursor: String?
    repeat {
        let page = try await space.list(after: cursor)
        saved.formUnion(page.runs.flatMap { $0.activity.sources ?? [] }.compactMap(\.originalFileSha256))
        cursor = page.cursor
    } while cursor != nil
    var failed = false
    for path in arguments.dropFirst(2) {
        do {
            let (_, run) = try await prepare(path) { RecordKey.make(now: $0.run.startedAt) }
            if saved.contains(run.recordingSHA256) { print("– Already saved: \(path)"); continue }
            try await space.save(run, file: file, for: account)
            saved.insert(run.recordingSHA256)
            print("✓ Saved and verified \(path)")
        } catch { failed = true; print("✗ \(path): \(error)") }
    }
    try await session.signOut()
    exit(failed ? 1 : 0)
}

try await session.refresh()
print("✓ Refreshed the session")
let (inspection, run) = try await prepare(arguments[2]) { _ in RecordKey.make() }

try await space.prepare()
print("✓ The private ring is ready")
do {
    try await space.save(run, file: file, for: account)
    print("✓ Saved and verified the run (\(run.recordingBytes) bytes)")
    try await space.save(run, file: file, for: account)
    let copies = try await space.list().runs.filter { $0.key == run.key }.count
    print(copies == 1 ? "✓ A retry left one copy" : "✗ Found \(copies) copies")
    let same = try await space.recording(run.key) == inspection.json()
    print(same ? "✓ Read back the identical recording" : "✗ The recording differs")
} catch { print("✗ \(error)") }
try await space.delete(run.key)
let remaining = try await space.recording(run.key)
print(remaining == nil ? "✓ Deleted the test run" : "✗ The test run is still there")
try await session.signOut()
print("✓ Signed out")
