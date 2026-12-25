import SwiftUI

/// The map, with the run's stats and the drawer in front of it.
struct RecordingCanvas: View {
    let model: RunModel
    let rune: RuneViewHost
    let isSelected: Bool
    let showHistory: () -> Void
    let showReview: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var statsExpanded = false
    @State private var compactStatsHeight: CGFloat = 112
    @State private var drawer = DrawerPosition()
    @State private var drawerHeaderHeight: CGFloat = 122

    var body: some View {
        GeometryReader { geometry in
            let maximumDrawerHeight = min(410, geometry.size.height * 0.49)
            let drawerHeight = drawer.height(maximum: maximumDrawerHeight)
            TimelineView(.periodic(from: .now, by: 1)) { _ in map }
                // Anchor attribution above the compact controls while the map stays fixed.
                .safeAreaPadding(.bottom, drawerHeaderHeight + compactStatsHeight + geometry.safeAreaInsets.bottom + 20)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .topLeading) {
                    if !statsExpanded { closeButton }
                }
                .accessibilityHidden(statsExpanded)
                .allowsHitTesting(!statsExpanded)
                .overlay {
                    LiveStatsCard(stats: model.liveStats, isPaused: model.isPaused,
                                  showsSplitPace: model.state == .recording && !model.hasBacklog,
                                  rune: isSelected ? rune : nil, isExpanded: $statsExpanded, compactHeight: $compactStatsHeight)
                        .padding(.horizontal, statsExpanded ? 0 : 16)
                        .padding(.bottom, statsExpanded ? 0 : 10)
                        .opacity(statsExpanded ? 1 : 1 - min(1, drawerHeight / 64))
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(drawer.isExpanded && !statsExpanded)
                        .allowsHitTesting(statsExpanded || drawer.isClosed)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            Color.clear
                                .frame(height: drawerHeaderHeight + drawerHeight)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .overlay(alignment: .bottom) {
                            RecordingDrawer(model: model, maximumHeight: maximumDrawerHeight, coversStats: statsExpanded,
                                            showReview: showReview, position: $drawer, headerHeight: $drawerHeaderHeight)
                                .offset(y: maximumDrawerHeight - drawerHeight)
                        }
                }
        }
        .preferredColorScheme(statsExpanded && isSelected ? .dark : nil)
        .onChange(of: model.ready) { _, ready in
            if ready {
                drawer = DrawerPosition()
                statsExpanded = false
            }
        }
        // The drawer holds the explanation, so it opens when there is one.
        .onChange(of: model.issue, initial: true) { _, issue in
            if issue != nil { openDrawer() }
        }
        .onChange(of: model.hasBacklog, initial: true) { _, stopped in
            if stopped { openDrawer() }
        }
    }

    private func openDrawer() {
        withAnimation(reduceMotion ? nil : DrawerPosition.animation) { drawer = DrawerPosition(isExpanded: true) }
    }

    private var closeButton: some View {
        Button(action: showHistory) {
            Label("Back to History", systemImage: "chevron.down")
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .frame(width: 46, height: 46)
                .background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("record.close")
        .padding(14)
    }

    private var map: some View {
        let location = model.capture.usableFix ? model.capture.latestFix?.coordinate : nil
        let route = model.isInProgress ? model.latestMetrics?.routeSegments ?? [] : []
        return RunRouteMap(segments: route, location: location, presentation: .recording, showsControls: !statsExpanded)
            .overlay(alignment: .top) {
                if route.isEmpty && location == nil {
                    Text(model.gpsReadiness)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 22)
                        .allowsHitTesting(false)
                }
            }
    }
}
