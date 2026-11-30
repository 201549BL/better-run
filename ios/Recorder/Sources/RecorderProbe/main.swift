import Foundation
import RecorderCore
import SQLiteRecordingStore

@main struct Probe {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3, ["start", "inspect", "save"].contains(args[1]) else {
            print("Usage: recorder-probe start|inspect|save /absolute/path/trial.sqlite"); return
        }
        let store = try SQLiteStore(url: URL(fileURLWithPath: args[2]))
        let recorder = Recorder(store: store)
        try await recorder.open()
        if args[1] == "start" {
            try await recorder.start(heartRate: .gpsOnly, appVersion: "host-probe")
            try await recorder.checkpoint()
        } else if args[1] == "save" { try await recorder.finish() }
        if let inspection = try await recorder.inspect() {
            print(String(decoding: try inspection.json(), as: UTF8.self))
        }
    }
}
