import RecorderCore
import RuneContract
import SwiftUI
import UIKit

/// The run's stats: a card above the drawer, or the whole screen.
struct LiveStatsCard: View {
    let stats: LiveStats
    let isPaused: Bool
    let showsSplitPace: Bool
    /// Nil while another tab is in front. Then SwiftUI draws the numbers itself.
    let rune: RuneViewHost?
    @Binding var isExpanded: Bool
    @Binding var compactHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            if isExpanded {
                ExpandedStats(stats: stats, showsSplitPace: showsSplitPace, rune: rune, collapse: { setExpanded(false) })
                    .transition(.opacity)
            } else {
                CompactStats(stats: stats, rune: rune)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: isExpanded ? .infinity : nil)
        .foregroundStyle(Color.white, Color.white.opacity(0.75))
        .background {
            RoundedRectangle(cornerRadius: isExpanded ? 0 : 18)
                .fill(RunStyle.instrument)
                .ignoresSafeArea(edges: isExpanded ? .top : [])
        }
        .overlay {
            if !isExpanded {
                // Keep the compact metrics separate from the card's expand action for accessibility.
                Button {
                    setExpanded(true)
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Expand run stats")
                .accessibilityIdentifier("record.stats.expand")
                .simultaneousGesture(StatsSwipe(up: true) { setExpanded(true) })
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if !isExpanded { compactHeight = height }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Group {
                if isExpanded {
                    Text(RunFormatting.duration(stats.activeSeconds))
                        .font(.title.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .accessibilityLabel("Active time, \(RunFormatting.duration(stats.activeSeconds))")
                        .accessibilityIdentifier("record.duration")
                } else {
                    Text(isPaused ? "Paused" : "Run")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .contentTransition(.identity)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.leading, 54)
            .contentShape(Rectangle())
            .simultaneousGesture(StatsSwipe(up: false) { setExpanded(false) }, isEnabled: isExpanded)
            if isExpanded {
                Button {
                    setExpanded(false)
                } label: {
                    sizeIcon.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimize run stats")
                .accessibilityIdentifier("record.stats.minimize")
            } else {
                sizeIcon.accessibilityHidden(true)
            }
        }
        .padding(.horizontal, isExpanded ? 10 : 0)
        .foregroundStyle(isPaused ? .black : .white)
        .background {
            if isPaused {
                UnevenRoundedRectangle(topLeadingRadius: isExpanded ? 0 : 18, topTrailingRadius: isExpanded ? 0 : 18)
                    .fill(Color(red: 1, green: 0.78, blue: 0.16))
            }
        }
    }

    private var sizeIcon: some View {
        Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            .font(.body.weight(.semibold))
            .frame(width: 48, height: 48)
            .contentTransition(.identity)
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { isExpanded = expanded }
    }
}

/// A clearly vertical swipe, up or down.
struct StatsSwipe: Gesture {
    let up: Bool
    let perform: () -> Void

    var body: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .global)
            .onEnded { value in
                let vertical = up ? -value.translation.height : value.translation.height
                if vertical > 40 && vertical > abs(value.translation.width) { perform() }
            }
    }
}

/// Time, pace and distance in a row. Rune draws them, and SwiftUI does at accessibility text sizes.
private struct CompactStats: View {
    let stats: LiveStats
    let rune: RuneViewHost?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var valueSize = 25

    var body: some View {
        if let rune, !dynamicTypeSize.isAccessibilitySize {
            content.hidden()
                .overlay {
                    GeometryReader { geometry in
                        RuneContainer(host: rune, screen: .recordStats(fitted(to: geometry.size.width)))
                    }
                }
                .accessibilityRepresentation { content }
        } else {
            content
        }
    }

    private var content: some View {
        RunMetricRow {
            RunMetric(title: "Active time", value: RunFormatting.duration(stats.activeSeconds))
                .accessibilityIdentifier("record.duration")
            RunMetric(title: "Avg. pace", value: RunFormatting.pace(stats.secondsPerKilometre))
            RunMetric(title: "Distance", value: RunFormatting.distance(stats.distanceMetres))
        }
    }

    private func fitted(to width: CGFloat) -> RuneRecordStats {
        let labelFont = UIFont.preferredFont(forTextStyle: .caption1)
        let valueFont = UIFont.monospacedDigitSystemFont(ofSize: valueSize, weight: .semibold)
        let columnWidth = max(0, (width - 40) / 3)
        func fitted(_ text: String) -> RuneRecordStats.Value {
            let ideal = (text as NSString).size(withAttributes: [.font: valueFont]).width
            // Leave SwiftUI's trailing glyph clearance when fitting a value to one line.
            let scale = ideal > columnWidth ? max(0.65, (columnWidth - 3) / ideal) : 1
            return .init(text: text, size: Double(valueSize * scale))
        }
        return RuneRecordStats(activeTime: fitted(RunFormatting.duration(stats.activeSeconds)),
                               pace: fitted(RunFormatting.pace(stats.secondsPerKilometre)),
                               distance: fitted(RunFormatting.distance(stats.distanceMetres)),
                               labelSize: Double(labelFont.pointSize), labelLineHeight: Double(labelFont.lineHeight),
                               valueSize: Double(valueSize), valueLineHeight: Double(valueFont.lineHeight))
    }
}
