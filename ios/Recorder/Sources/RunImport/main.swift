import Foundation
import RunSync

@main struct RunImport {
    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("Run import failed. Check the archive, expected checksum, session, and destination.\n".utf8))
            exit(1)
        }
    }

    private static func run(_ arguments: [String]) async throws {
        guard let mode = arguments.first, (mode == "inspect" && arguments.count == 2) ||
              (mode == "upload" && arguments.count == 5) else {
            FileHandle.standardError.write(Data("""
                Usage:
                  run-import inspect recording.json
                  run-import upload recording.json expected-sha256 https://backend session.json

                """.utf8))
            exit(2)
        }

        let archive = try BackendArchive(file: URL(fileURLWithPath: arguments[1]))
        if mode == "upload" {
            guard let origin = URL(string: arguments[3]) else { throw BackendIssue.configuration }
            let sessionFile = URL(fileURLWithPath: arguments[4])
            let attributes = try FileManager.default.attributesOfItem(atPath: sessionFile.path)
            guard let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0 else {
                throw BackendIssue.configuration
            }
            let session = try JSONDecoder().decode(BackendSession.self, from: Data(contentsOf: sessionFile))
            #if DEBUG
            let client = try BackendClient(origin: origin, allowLoopbackHTTP: true)
            #else
            let client = try BackendClient(origin: origin)
            #endif
            try await archive.upload(to: client, session: session, expectedSHA256: arguments[2])
        }
        print("\(archive.runID) \(archive.recordingSHA256) \(archive.recordingBytes) bytes")
    }
}
