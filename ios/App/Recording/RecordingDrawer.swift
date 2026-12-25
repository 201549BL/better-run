import SwiftUI

/// Where the drawer is: open or closed, and how far a finger has moved it from there.
struct DrawerPosition: Equatable {
    static let animation = Animation.smooth(duration: 0.25)
    var isExpanded = false
    var drag: CGFloat = 0

    var isClosed: Bool { !isExpanded && drag == 0 }
    func height(maximum: CGFloat) -> CGFloat { min(maximum, max(0, (isExpanded ? maximum : 0) - drag)) }
    /// How far a swipe moves the drawer. It can only move the way it isn't already.
    func travel(_ translation: CGSize) -> CGFloat {
        guard abs(translation.height) > abs(translation.width) else { return 0 }
        return isExpanded ? max(0, translation.height) : min(0, translation.height)
    }
}

/// The recording controls, with sensors and notices below them when it is open.
struct RecordingDrawer: View {
    let model: RunModel
    let maximumHeight: CGFloat
    let coversStats: Bool
    let showReview: () -> Void
    @Binding var position: DrawerPosition
    @Binding var headerHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isDragging = false
    @State private var detailsAtTop = true

    var body: some View {
        VStack(spacing: 0) {
            header
            details
        }
        .foregroundStyle(.white)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                .fill(RunStyle.instrument)
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(.white.opacity(0.55))
                        .frame(width: 46, height: 5)
                        .padding(.top, 19.5)
                }
                .background(coversStats ? RunStyle.instrument : .clear)
                .ignoresSafeArea(edges: .bottom)
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging && position.drag != 0 {
                // A cancelled gesture has no onEnded callback.
                Task { @MainActor in
                    if !isDragging && position.drag != 0 { settle(expanded: position.isExpanded) }
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 2) {
            Button {
                settle(expanded: !position.isExpanded)
            } label: {
                Color.clear
                    .frame(height: 44)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(position.isExpanded ? "Collapse recording controls" : "Expand recording controls")
            .accessibilityIdentifier("record.drawer")
            RecordingControls(model: model, showReview: showReview)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .contentShape(Rectangle())
        .highPriorityGesture(swipe)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            headerHeight = height
        }
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Sensors").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    SensorCards(model: model, date: context.date)
                }
                if let problem = model.capture.heartRateSnapshot.problem {
                    RecordingNotice(text: RecordingMessage.heartRate(problem), color: .orange)
                }
                if model.hasBacklog { Text(model.backlogExplanation).font(.footnote).foregroundStyle(.orange) }
                RecordingNotices(model: model)
                DiagnosticsLink(model: model)
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top <= 1
        } action: { _, atTop in
            detailsAtTop = atTop
        }
        .simultaneousGesture(swipe, isEnabled: position.isExpanded && detailsAtTop)
        .frame(height: maximumHeight)
        .mask(alignment: .top) { Rectangle().frame(height: position.height(maximum: maximumHeight)) }
        .accessibilityHidden(!position.isExpanded)
        .allowsHitTesting(position.isExpanded)
        .environment(\.colorScheme, .dark)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($isDragging) { _, dragging, _ in
                dragging = true
            }
            .onChanged { value in
                position.drag = position.travel(value.translation)
            }
            .onEnded { value in
                let travel = abs(position.travel(value.translation))
                let projectedTravel = abs(position.travel(value.predictedEndTranslation))
                let crossesThreshold = travel >= 36 || (travel >= 12 && projectedTravel >= 48)
                settle(expanded: crossesThreshold ? !position.isExpanded : position.isExpanded)
            }
    }

    private func settle(expanded: Bool) {
        withAnimation(reduceMotion ? nil : DrawerPosition.animation) { position = DrawerPosition(isExpanded: expanded) }
    }
}
