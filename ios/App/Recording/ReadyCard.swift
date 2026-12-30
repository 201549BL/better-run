import SwiftUI

/// Before a run: whether GPS and the belt are ready, the way back, and Start.
struct ReadyCard: View {
    let model: RunModel
    @Binding var height: CGFloat
    /// Nil if the way back is elsewhere.
    let goBack: (() -> Void)?
    @State private var choosesBelt = false
    @State private var asksToStartWithoutBelt = false

    var body: some View {
        FittedCard(height: $height) {
            // Readings get old without anything else changing.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 0) { status(at: context.date) }
            }
        } buttons: {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                GlassButtonRow {
                    if let goBack {
                        RoundGlassButton(title: "Back", icon: "chevron.left", action: goBack)
                            .accessibilityIdentifier("record.back")
                    }
                    GlassButton(title: hasBelt ? "Start" : "Start without heart rate", isMain: true, action: start)
                        .accessibilityIdentifier("record.start")
                        .disabled(model.isUnavailable || model.state == .starting || !model.capture.usableFix)
                }
            }
        }
        .alert("Heart-rate belt isn’t ready", isPresented: $asksToStartWithoutBelt) {
            Button("Start without heart rate") { model.startGPS() }
            Button("Wait", role: .cancel) {}
        } message: {
            Text("Wait for a live reading or start the run with GPS only.")
        }
        .sheet(isPresented: $choosesBelt) { BeltPicker(model: model) }
    }

    private var hasBelt: Bool { model.capture.heartRateSnapshot.source != nil }

    private func start() {
        if !hasBelt {
            model.startGPS()
        } else if model.capture.selectedSourceIsFresh {
            model.startSelected()
        } else {
            asksToStartWithoutBelt = true
        }
    }

    @ViewBuilder private func status(at date: Date) -> some View {
        let capture = model.capture, isReady = capture.usableFix
        Text(isReady ? "Ready to run" : capture.needsLocationSettings ? "GPS is off" : "Finding you…")
            .font(.title.bold()).accessibilityAddTraits(.isHeader)
            .padding(.bottom, 10)
        SensorRow(title: "GPS", icon: "location.fill", value: gps(at: date), isReady: isReady)
            .accessibilityElement(children: .combine)
        if !isReady, !model.isFindingGPS(at: date) {
            VStack(alignment: .leading, spacing: 8) {
                if capture.needsLocationSettings { Text(capture.locationStatus).font(.subheadline).foregroundStyle(.secondary) }
                FindGPSButton(model: model, date: date)
            }
            .padding(.bottom, 8)
        }
        Button { choosesBelt = true } label: {
            SensorRow(title: "Heart rate", icon: "heart.fill", value: model.beltStatus, isReady: model.freshBPM != nil, opens: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("record.belt")
        VStack(alignment: .leading, spacing: 8) {
            if let problem = capture.heartRateSnapshot.problem { RecordingNotice(text: RecordingMessage.heartRate(problem)) }
            RecordingNotices(model: model)
        }
    }

    private func gps(at date: Date) -> String {
        guard model.capture.usableFix, let fix = model.capture.latestFix else {
            return model.capture.needsLocationSettings ? "Not allowed" : "Waiting for a signal"
        }
        return "Ready · \(RunFormatting.elevation(fix.horizontalAccuracy))"
    }
}

private struct SensorRow: View {
    let title: String
    let icon: String
    let value: String
    let isReady: Bool
    var opens = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(isReady ? RunStyle.accent : Color(.systemGray)).frame(minWidth: 22)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack { Text(title); Spacer(); reading }
                VStack(alignment: .leading) { Text(title); reading }
            }
            if opens {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var reading: some View { Text(value).foregroundStyle(.secondary).monospacedDigit() }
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
