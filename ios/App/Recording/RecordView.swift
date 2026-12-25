import RecorderCore
import SwiftUI

/// The Record tab. It shows the map with its controls, or the page for a run that was interrupted.
struct RecordView: View {
    let model: RunModel
    let isSelected: Bool
    let showHistory: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var rune = RuneViewHost()
    @State private var reviewPresented = false

    private var isOnScreen: Bool { isSelected && scenePhase == .active && model.snapshot != nil }
    private var shouldFindGPS: Bool {
        isOnScreen && !model.capture.needsLocationSettings
            && (model.ready || (model.needsGPSToResume && !model.legacyHeartRate))
    }

    var body: some View {
        Group {
            if model.showsRecordingCanvas {
                RecordingCanvas(model: model, rune: rune, isSelected: isSelected,
                                showHistory: showHistory, showReview: { reviewPresented = true })
            } else {
                InterruptedRunView(model: model)
            }
        }
        .background(RunStyle.background)
        .navigationTitle("Record")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(model.showsRecordingCanvas ? .hidden : .visible, for: .navigationBar)
        .toolbarVisibility(model.showsRecordingCanvas ? .hidden : .visible, for: .tabBar)
        .onChange(of: shouldFindGPS, initial: true) { _, shouldFind in
            if shouldFind { model.findGPS() }
        }
        .onChange(of: isOnScreen && model.ready, initial: true) { _, shouldRestore in
            if shouldRestore { model.capture.restoreHeartRatePreview() }
        }
        .onChange(of: isSelected && model.state == .reviewing, initial: true) { _, reviewing in
            reviewPresented = reviewing
        }
        .sheet(isPresented: $reviewPresented) {
            if let run = model.snapshot?.run {
                NavigationStack {
                    RunReviewView(model: model, run: run).id(run.id)
                }
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(model.busy)
            }
        }
    }
}
