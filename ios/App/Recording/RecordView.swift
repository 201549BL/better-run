import SwiftUI

/// The Record page. It shows the map with its card, or the page for a run that was interrupted.
struct RecordView: View {
    let model: RunModel
    /// Leaves Record for the page the runner came from.
    let goBack: () -> Void
    let showHistory: () -> Void

    var body: some View {
        Group {
            if model.phase == .interrupted {
                InterruptedRunView(model: model)
            } else {
                RecordScene(model: model, goBack: goBack, showHistory: showHistory)
                    .toolbar(removing: .title)
            }
        }
        .background(RunStyle.background)
        .background { SensorSearch(model: model) }
        .navigationTitle("Record")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }
}

/// Looks for GPS and the belt while Record is on screen and a run can start or go on. It draws nothing.
private struct SensorSearch: View {
    let model: RunModel
    @Environment(\.scenePhase) private var scenePhase

    private var isOnScreen: Bool { scenePhase == .active && model.snapshot != nil }
    private var shouldFindGPS: Bool {
        isOnScreen && !model.capture.needsLocationSettings
            && (model.ready || (model.needsGPSToResume && !model.legacyHeartRate))
    }

    var body: some View {
        Color.clear
            .onChange(of: shouldFindGPS, initial: true) { _, shouldFind in
                if shouldFind { model.findGPS() }
            }
            .onChange(of: isOnScreen && model.ready, initial: true) { _, shouldRestore in
                if shouldRestore { model.capture.restoreHeartRatePreview() }
            }
    }
}
