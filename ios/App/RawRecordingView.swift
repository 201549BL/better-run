import SwiftUI
import RecorderCore

struct CurrentRawRecordingView: View {
    let model: RunModel
    @State private var inspection: RecordingInspection?
    @State private var issue: String?

    var body: some View {
        Group {
            if let inspection {
                RawRecordingView(inspection: inspection)
            } else if let issue {
                ContentUnavailableView("Raw recording unavailable", systemImage: "exclamationmark.circle", description: Text(issue))
            } else {
                ProgressView("Reading committed recording…")
            }
        }
        .navigationTitle("Committed raw data")
        .task {
            do {
                inspection = try await model.recorder?.inspect()
                if inspection == nil { issue = "No current recording exists." }
            } catch { issue = error.localizedDescription }
        }
    }
}

struct RawRecordingView: View {
    let inspection: RecordingInspection
    var savedRecording: SavedRunDetail?
    @State private var content = "Reading the recording…"
    @State private var exportURL: URL?
    @State private var issue: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let file = savedRecording?.exportURL ?? exportURL {
                    ShareLink("Export full raw JSON", item: file)
                }
                if let issue { Text(issue).foregroundStyle(.red) }
                Text(content).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("raw.content")
            }.padding()
        }
        .navigationTitle("Committed raw data")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: inspection.run.revision) {
            let text = await Task.detached(priority: .utility) { RawRecordingText.describe(inspection) }.value
            guard !Task.isCancelled else { return }
            content = text
            guard savedRecording == nil else { return }
            do {
                let url = try await Task.detached(priority: .utility) {
                    let path = FileManager.default.temporaryDirectory.appendingPathComponent("better-run-\(inspection.run.id)-r\(inspection.run.revision).json")
                    try inspection.json().write(to: path, options: .atomic)
                    return path
                }.value
                guard !Task.isCancelled else { return }
                exportURL = url
            } catch { issue = "JSON export failed. \(error.localizedDescription)" }
        }
    }
}

nonisolated enum RawRecordingText {
    static func heartRate(_ heart: HRObservation) -> String {
        let value = RunFormatting.bpm(heart.bpm)
        if let packet = heart.packet {
            let hex = packet.prefix(128).map { String(format: "%02X", $0) }.joined(separator: " ")
            let reason = HeartRateMeasurement.decode(packet).unavailableReason.map { "\nUnavailable reason \($0.rawValue)" } ?? ""
            return "\(value), phone receipt \(heart.delivered.utc.ISO8601Format())\nPacket \(hex)\(packet.count > 128 ? " …" : "")\(reason)\n\(heart.id)"
        }
        return "\(value), HealthKit interval \(heart.start.ISO8601Format()) to \(heart.end.ISO8601Format())\nSample \(heart.sampleID?.uuidString ?? "Unavailable")"
    }
    static func describe(_ inspection: RecordingInspection) -> String {
        var lines = ["Run \(inspection.run.id), revision \(inspection.run.revision)", "State \(inspection.run.state.rawValue), active \(inspection.run.activeSeconds) s", "All raw values are available in JSON export.", "", "Active intervals"]
        lines += inspection.run.intervals.map { "\($0.start.ISO8601Format()) to \($0.end?.ISO8601Format() ?? "open"), \($0.seconds)s, clock ambiguous=\($0.clockAmbiguous)" }
        lines += ["", "GPS \(inspection.locations.count), largest observation gap \(largestGap(inspection.locations.map(\.observedAt))) s"]
        lines += inspection.locations.suffix(30).map { "\($0.observedAt.ISO8601Format()) \($0.latitude),\($0.longitude) ±\($0.horizontalAccuracy)m received \($0.delivered.utc.ISO8601Format()) \(inspection.activity(at: $0.observedAt))" }
        lines += ["", "HR observations \(inspection.heartRates.count), usable readings \(inspection.heartRates.filter { $0.bpm != nil }.count)", "Largest HR gap by declared time basis \(largestGap(inspection.heartRates.map(\.start))) s"]
        lines += inspection.heartRates.suffix(30).map { "\(heartRate($0))\nsource=\($0.source.id), basis=\($0.timeBasis.rawValue), \(inspection.activity(at: $0.start))" }
        lines += ["", "Events"] + inspection.events.suffix(50).map { "\($0.at.utc.ISO8601Format()) \($0.kind) \($0.detail)" }
        return lines.joined(separator: "\n")
    }
    private static func largestGap(_ dates: [Date]) -> Double {
        let sorted = dates.sorted()
        return zip(sorted, sorted.dropFirst()).map { $1.timeIntervalSince($0) }.max() ?? 0
    }
}
