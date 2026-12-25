import SwiftUI
import UIKit
import RecorderCore

struct DiagnosticsLink: View {
    let model: RunModel

    var body: some View {
        NavigationLink {
            DiagnosticsView(model: model).toolbarVisibility(.visible, for: .navigationBar)
        } label: {
            Label("Recording diagnostics", systemImage: "info.circle")
        }
        .accessibilityIdentifier("diagnostics.open")
    }
}

struct DiagnosticsView: View {
    let model: RunModel

    var body: some View {
        Form {
            if let snapshot = model.snapshot, let run = snapshot.run {
                Section("Current recording") {
                    LabeledContent("State", value: run.state.rawValue)
                    Text(run.id.description).font(.caption.monospaced()).textSelection(.enabled)
                    LabeledContent("Active seconds", value: String(format: "%.1f", snapshot.liveActiveSeconds))
                    LabeledContent("Selected heart rate", value: run.heartRate.source?.name ?? "Explicit GPS only")
                    LabeledContent("Committed GPS observations", value: "\(snapshot.gpsCount)")
                    LabeledContent("Committed HR observations", value: "\(snapshot.hrCount)")
                    LabeledContent("Pending raw observations", value: "\(snapshot.pendingCount)")
                    if let stop = snapshot.captureStop {
                        Text(run.state.unfinished ? "Capture stopped. Retained data can be retried from Record." : "Capture was previously stopped to protect retained data.")
                            .foregroundStyle(.orange)
                        Text(String(describing: stop)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    NavigationLink("Read committed raw recording") { CurrentRawRecordingView(model: model) }
                }
                Section("Independent feeds") {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        LabeledContent("GPS", value: RunFormatting.gpsStatus(snapshot.lastGPS, at: context.date))
                        if let gps = snapshot.lastGPS {
                            Text("Observed \(gps.observedAt.ISO8601Format())\nDelivered \(gps.delivered.utc.ISO8601Format())")
                                .font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    if let heart = snapshot.lastHR {
                        Text(RawRecordingText.heartRate(heart)).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Section("Local durability") {
                    LabeledContent("Last checkpoint", value: run.checkpoint.utc.ISO8601Format())
                    LabeledContent("Last durable receipt", value: snapshot.lastCommit?.ISO8601Format() ?? "Reopened committed data")
                    LabeledContent("Last / worst receipt-to-commit", value: String(format: "%.3f / %.3f s", snapshot.lastPersistenceDelay, snapshot.worstPersistenceDelay))
                    LabeledContent("Largest checkpoint spacing", value: String(format: "%.3f s", snapshot.largestCheckpointSpacing))
                    Text("Target commits are every 2 seconds, with delivered data durable within 5 seconds. These measurements describe local persistence.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let issue = snapshot.issue { Text(String(describing: issue)).foregroundStyle(.red) }
                }
            }
            Section("Bluetooth") {
                let link = model.capture.heartRateSnapshot
                Text(link.phase.rawValue)
                if let source = link.source { Text("Selected belt \(source.name)\n\(source.id)").font(.caption).textSelection(.enabled) }
                if let problem = link.problem { Text(String(describing: problem)).foregroundStyle(.orange) }
                LabeledContent("Packets / usable readings", value: "\(link.packetCount) / \(link.usableReadingCount)")
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let reading = link.latest
                    LabeledContent("Fresh usable BPM", value: RunFormatting.bpm(reading?.isFresh(at: model.capture.clock.now()) == true ? reading?.bpm : nil))
                    if let reading { Text(RawRecordingText.heartRate(reading)).font(.caption.monospaced()).textSelection(.enabled) }
                }
                Text("Bluetooth freshness lasts 10 seconds on the same monotonic clock. Packet counters include unusable readings and restart after explicit recovery. Preview counters do not mean a run is recording.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Device and storage") {
                LabeledContent("Battery", value: UIDevice.current.batteryLevel < 0 ? "Unavailable" : String(format: "%.0f%%", UIDevice.current.batteryLevel * 100))
                Button("Record battery observation") { model.batteryObservation() }
                Text(model.protection).font(.caption.monospaced()).textSelection(.enabled)
                if let issue = model.issue { Text(issue).foregroundStyle(.red) }
                if let failure = model.capture.locationFailure { Text("GPS \(String(describing: failure))").foregroundStyle(.orange) }
            }
            Section("Optional HealthKit workout") {
                Text(model.capture.workoutStatus)
                if let issue = model.capture.workoutIssue { Text(issue).foregroundStyle(.orange) }
                Text("Local recording and saving continue if HealthKit is unavailable. New heart-rate recordings use only the selected Bluetooth belt.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
    }
}
