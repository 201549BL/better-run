import RecorderCore
import RunSpace
import SwiftUI

/// A saved run's page, whichever app saved it: its route on the whole screen, with a glass card in front of it.
/// A run without a route has nothing to put behind the card, so its page is only what the card would hold.
struct RunPage<Messages: View>: View {
    let activity: ActivityRecord
    let track: RunTrack?
    var stage = RunLoadStage.done
    var failure: RunLoadFailure?
    /// Asks whether to delete the run. Nil if it can't be deleted from here.
    var askToDelete: (() -> Void)?
    /// What the runner should know about this copy of the run. An alert that belongs to the page goes here too,
    /// because nothing can be shown from behind the card.
    @ViewBuilder let messages: Messages

    @State private var scene = MapScene()
    @State private var exported: RunTrack?
    @State private var place = CardPlace.middle
    @State private var isOnScreen = false
    @State private var screenHeight: CGFloat = 800
    @State private var overviewHeights = OverviewHeights()

    private var hasRoute: Bool { scene.route?.isEmpty == false }
    private var heights: CardHeights { overviewHeights.card(on: screenHeight) }

    var body: some View {
        Group {
            if hasRoute {
                RouteMap(scene: scene)
                    .safeAreaPadding(.bottom, (place == .low ? heights.low ?? heights.middle : heights.middle) + 10)
                    .safeAreaPadding(.top, 112)
                    .ignoresSafeArea()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.route")
                    .mapCard(isPresented: isOnScreen, heights: heights, place: $place) {
                        overview(isOnCard: true).tint(RunStyle.accent)
                    }
                    .onAppear { scene.showRoute(animated: false) }
                    .onChange(of: place) { old, new in
                        if old == .low || new == .low { scene.showRoute() }
                    }
            } else if scene.route != nil {
                overview(isOnCard: false).tint(RunStyle.accent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RunStyle.background)
        .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom } action: { screenHeight = $0 }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar { toolbar }
        .tint(.primary)
        // The card is in front of the whole app, so it has to leave together with the page.
        .onPagePresence { isOnScreen = $0 }
        // The record's own route is there at once. A track also knows the pace, and where GPS was lost.
        .onChange(of: track.map(ObjectIdentifier.init), initial: true) {
            let measured = track.map { DrawnRoute($0.metrics.routeSegments, pace: $0.metrics.paceChart) }
            scene.route = measured.flatMap { $0.isEmpty ? nil : $0 } ?? DrawnRoute(activity.routeSegments)
        }
    }

    private func overview(isOnCard: Bool) -> some View {
        RunOverview(activity: activity, track: track?.metrics, stage: stage, failure: failure, scene: scene,
                    place: isOnCard ? place : nil, heights: $overviewHeights) { messages }
            .shares($exported)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if hasRoute {
                Button("Show the whole route", systemImage: MapScene.wholeRouteIcon) { scene.showRoute() }
                    .accessibilityIdentifier("detail.fitRoute")
            }
            if track != nil || askToDelete != nil {
                Menu("Run actions", systemImage: "ellipsis") {
                    if let track { RunExportButton(track: track, exported: $exported) }
                    if let askToDelete { Button("Delete run", systemImage: "trash", role: .destructive, action: askToDelete) }
                }
                .accessibilityIdentifier("detail.actions")
            }
        }
    }
}
