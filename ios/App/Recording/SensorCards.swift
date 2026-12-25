import RecorderCore
import SwiftUI
import UIKit

/// GPS and heart rate, before and during a run.
struct SensorCards: View {
    let model: RunModel
    /// The second being drawn. Readings get old without changing, so a new date is what redraws them.
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            gps
            if model.ready { belt } else { heartRate }
        }
    }

    private var gps: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("GPS", systemImage: "location").font(.headline)
            if model.ready {
                Text(model.gpsReadiness)
                if !model.capture.usableFix {
                    Text(model.capture.locationStatus).font(.subheadline).foregroundStyle(.secondary)
                    if !model.isFindingGPS(at: date) { FindGPSButton(model: model, date: date) }
                }
            } else {
                Text(RunFormatting.gpsStatus(model.snapshot?.lastGPS, at: date))
                if model.needsGPSToResume && !model.capture.usableFix { FindGPSButton(model: model, date: date) }
            }
            if let fix = model.capture.latestFix, fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSince(date)) <= 10 {
                LabeledContent("Horizontal accuracy", value: RunFormatting.elevation(fix.horizontalAccuracy))
                    .font(.subheadline)
            }
        }
        .runCard()
    }

    private var heartRate: some View {
        let source = model.snapshot?.run?.heartRate.source
        return VStack(alignment: .leading, spacing: 8) {
            Label("Heart rate", systemImage: "heart").font(.headline)
            Text(source?.name ?? "GPS only")
                .font(.subheadline).foregroundStyle(.secondary)
            if source != nil { RunMetric(title: "Current reading", value: model.liveHeartRate) }
        }
        .runCard()
    }

    private var belt: some View {
        let snapshot = model.capture.heartRateSnapshot
        return VStack(alignment: .leading, spacing: 16) {
            if let source = snapshot.source {
                selected(source, phase: snapshot.phase)
            } else if snapshot.phase == .browsing {
                nearby(snapshot.candidates)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Heart-rate belt", systemImage: "heart").font(.headline)
                    Text("Wear your belt in open connection mode.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if snapshot.phase == .waiting {
                        ProgressView("Waiting for Bluetooth…")
                    } else {
                        findBelts(title: "Find heart-rate belts")
                    }
                }
                .runCard()
            }
        }
    }

    @ViewBuilder private func selected(_ source: CaptureSource, phase: HeartRateLinkSnapshot.Phase) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(source.name, systemImage: "heart.text.square")
                .font(.title2.bold())
            if let bpm = model.freshBPM {
                RunMetric(title: "Live preview", value: RunFormatting.bpm(bpm))
                Label("Belt ready", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(RunStyle.accent)
            } else {
                Text(phase == .listening ? "Waiting for a heart-rate reading" : phase.rawValue)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .runCard()
        findBelts(title: "Choose a different belt")
        Button("Forget belt") {
            model.action(RecordingMessage.belt) { _ in try model.capture.forgetHeartRateBelt() }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(model.isUnavailable)
    }

    @ViewBuilder private func nearby(_ candidates: [HeartRateLinkSnapshot.Candidate]) -> some View {
        if candidates.isEmpty {
            ProgressView("Looking for nearby belts…")
            Text("Wear your belt and switch it to open connection mode.")
                .font(.subheadline).foregroundStyle(.secondary)
        } else {
            Text("Nearby belts").font(.headline).accessibilityAddTraits(.isHeader)
        }
        ForEach(candidates) { candidate in
            Button {
                model.action(RecordingMessage.belt) { _ in try model.capture.previewHeartRate(candidate.source) }
            } label: {
                HStack(spacing: 12) {
                    Label(candidate.source.name, systemImage: "heart")
                        .font(.headline)
                    Spacer(minLength: 0)
                    if candidates.filter({ $0.source.name == candidate.source.name }).count > 1 {
                        Text(candidate.source.id.suffix(8)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Connect")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RunStyle.accent)
                }
                .frame(minHeight: 44)
                .runCard()
            }
            .buttonStyle(.plain)
            .disabled(model.isUnavailable)
        }
    }

    private func findBelts(title: String) -> some View {
        Button(title) {
            model.action(RecordingMessage.belt) { _ in model.capture.prepareLocation(); try model.capture.browseHeartRate() }
        }
        .buttonStyle(RecordActionStyle())
        .disabled(model.isUnavailable)
    }
}

/// Looks for GPS again, or opens Settings when only a setting can help.
struct FindGPSButton: View {
    let model: RunModel
    let date: Date
    @Environment(\.openURL) private var openURL

    var body: some View {
        let needsSettings = model.capture.needsLocationSettings
        Button {
            if needsSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            } else {
                model.findGPS()
            }
        } label: {
            if model.isFindingGPS(at: date) {
                Label("Looking for GPS…", systemImage: "location.circle")
            } else {
                Label(needsSettings ? "Open Location Settings" : "Retry GPS", systemImage: needsSettings ? "gearshape" : "location")
            }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("record.checkGPS")
        .accessibilityValue(model.capture.usableFix ? "Ready" : model.capture.locationStatus)
        .disabled(model.isUnavailable || model.isFindingGPS(at: date))
    }
}
