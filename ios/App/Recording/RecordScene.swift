import CoreLocation
import RecorderCore
import SwiftUI

/// Recording as one scene, from Start until the run is saved: the map stays, and the card in front of it changes.
///
/// This view presents the card, so it reads only what changes when the run does. See `mapCard`.
struct RecordScene: View {
    enum Card { case ready, running, review, saved }

    let model: RunModel
    let isSelected: Bool
    let goBack: () -> Void
    let showHistory: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var scene = MapScene()
    @State private var place = CardPlace.middle
    /// The height that the ready or the running card asks for.
    @State private var fittedHeight: CGFloat = 240
    @State private var screenHeight: CGFloat = 800
    /// The runner has gone back from the review, and can still resume.
    @State private var isBackAtRun = false
    /// The run being reviewed, kept on screen when it is saved until the runner leaves it.
    @State private var detail: RunDetail?
    @State private var showsDiagnostics = false
    @State private var exported: RunTrack?
    @State private var overviewHeights = OverviewHeights()

    private var card: Card {
        switch model.phase {
        case .opening, .starting, .interrupted, .discarded: .ready
        // Once its upload is confirmed, a saved run is no longer the recorder's.
        case .none, .saved: detail == nil ? .ready : .saved
        case .inProgress: .running
        case .reviewing: isBackAtRun ? .running : .review
        }
    }

    /// Before a run the way back is beside Start, where a thumb reaches it, unless large text leaves no room there.
    /// During a run it stays out of the thumb's way.
    private var hasBackInToolbar: Bool { card == .running || (card == .ready && textSize.isAccessibilitySize) }

    private var heights: CardHeights {
        let most = (screenHeight * 0.66).rounded()
        return switch card {
        case .ready: CardHeights(middle: min(most, fittedHeight), opens: false)
        case .running: CardHeights(middle: min(most, fittedHeight))
        case .review, .saved: overviewHeights.card(on: screenHeight, buttons: 86)
        }
    }

    var body: some View {
        let card = card, heights = heights
        RecordMap(model: model, scene: scene, card: card, finished: card == .review || card == .saved ? detail?.track : nil)
            .safeAreaPadding(.bottom, (place == .low ? heights.low ?? heights.middle : heights.middle) + 10)
            .safeAreaPadding(.top, 112)
            .ignoresSafeArea()
            .toolbar { toolbar(card) }
            .tint(.primary)
            .mapCard(isPresented: isSelected && model.phase != .opening, heights: heights, place: $place) {
                content(card)
                    .animation(.smooth(duration: 0.45), value: card)
                    .sheet(isPresented: $showsDiagnostics) { diagnostics }
                    .shares($exported)
                    .tint(RunStyle.accent)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom } action: { screenHeight = $0 }
            // Coming back to Record with a finished run always shows its review.
            .onChange(of: isSelected && model.phase == .reviewing) { isBackAtRun = false }
            .onChange(of: model.phase) { _, phase in
                if phase == .inProgress || phase == .discarded { detail = nil }
            }
            .onChange(of: isSelected) { if !isSelected, card == .saved { detail = nil } }
            .onChange(of: card) {
                scene.touch = nil
                // Starting with the card up isn't possible, and a review begins where its first diagram shows.
                if place != .middle { place = .middle }
            }
            .sensoryFeedback(.impact, trigger: model.phase)
    }

    @ViewBuilder private func content(_ card: Card) -> some View {
        switch card {
        case .ready: ReadyCard(model: model, height: $fittedHeight, goBack: hasBackInToolbar ? nil : goBack).transition(.opacity)
        case .running: RunningCard(model: model, height: $fittedHeight, screenHeight: screenHeight) { isBackAtRun = false }.transition(.opacity)
        case .review, .saved:
            ReviewCard(model: model, scene: scene, place: place, isSaved: card == .saved, detail: $detail, heights: $overviewHeights, done: showHistory)
                .transition(.opacity)
        }
    }

    private var diagnostics: some View {
        NavigationStack {
            DiagnosticsView(model: model)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { showsDiagnostics = false } }
                }
        }
    }

    @ToolbarContentBuilder private func toolbar(_ card: Card) -> some ToolbarContent {
        if hasBackInToolbar || card == .review {
            ToolbarItem(placement: .topBarLeading) {
                if hasBackInToolbar {
                    Button("Back", systemImage: "chevron.left", action: goBack)
                        .accessibilityIdentifier("record.back")
                } else {
                    Button("Back to run", systemImage: "chevron.left") { isBackAtRun = true }
                        .disabled(model.busy)
                        .accessibilityIdentifier("record.review.back")
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            AimButton(scene: scene, card: card)
            Menu("More", systemImage: "ellipsis") {
                if card == .review || card == .saved, let detail { RunExportButton(track: detail.track, exported: $exported) }
                Button("Recording diagnostics", systemImage: "info.circle") { showsDiagnostics = true }
                    .accessibilityIdentifier("diagnostics.open")
            }
            .accessibilityIdentifier("detail.actions")
        }
    }
}

/// Moves the map back to the runner, or out to the whole route.
private struct AimButton: View {
    let scene: MapScene
    let card: RecordScene.Card

    var body: some View {
        switch card {
        case .ready:
            Button("Center on current location", systemImage: "location.viewfinder") { scene.showRunner() }
                .accessibilityIdentifier("record.aim")
        case .running:
            let isAway = scene.subject == .route || scene.isMoved
            Button(isAway ? "Center on current location" : "Show the whole route",
                   systemImage: isAway ? "location.fill" : MapScene.wholeRouteIcon) {
                if isAway { scene.showRunner() } else { scene.showRoute() }
            }
            .accessibilityIdentifier("record.aim")
        case .review, .saved:
            Button("Show the whole route", systemImage: MapScene.wholeRouteIcon) { scene.showRoute() }
                .accessibilityIdentifier("record.aim")
        }
    }
}

/// Keeps the scene's route and runner up to date.
private struct RecordMap: View {
    let model: RunModel
    let scene: MapScene
    let card: RecordScene.Card
    let finished: RunTrack?
    @State private var now = Date.now

    private enum Source: Hashable { case none, live(RunMetricsSource), track(ObjectIdentifier) }

    private var source: Source {
        if let finished { return .track(ObjectIdentifier(finished)) }
        return card == .ready ? .none : model.latestMetrics.map { .live($0.source) } ?? .none
    }

    var body: some View {
        let runner = runner
        RouteMap(scene: scene, runner: runner)
            .onChange(of: runner, initial: true) { scene.follow(runner) }
            // A fix gets too old without anything else changing.
            .task {
                while !Task.isCancelled {
                    now = .now
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .onChange(of: source, initial: true) {
                if let track = finished?.metrics {
                    scene.route = DrawnRoute(track.routeSegments, pace: track.paceChart)
                } else if source != .none, let metrics = model.latestMetrics {
                    scene.route = DrawnRoute(metrics.routeSegments, pace: metrics.paceChart)
                } else {
                    scene.route = DrawnRoute()
                }
                if scene.subject == .route, !scene.isMoved { scene.showRoute() }
            }
            .onChange(of: card) {
                switch card {
                case .ready, .running: scene.showRunner()
                case .review, .saved: scene.showRoute()
                }
            }
    }

    private var runner: RunnerMark? {
        guard card == .ready || card == .running, let fix = model.capture.latestFix, CLLocationCoordinate2DIsValid(fix.coordinate) else { return nil }
        let state: RunnerMark.State
        if card == .ready {
            // Before a run, an old position says nothing about where the runner is.
            guard model.capture.usableFix else { return nil }
            state = .ready
        } else if model.isPaused {
            state = .paused
        } else {
            state = model.hasLostGPS(at: now) || model.hasBacklog ? .lost : .running
        }
        return RunnerMark(place: RoutePoint(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude), state: state)
    }
}
