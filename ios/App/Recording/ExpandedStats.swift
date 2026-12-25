import RecorderCore
import RuneContract
import SwiftUI

/// The stats at full size: pace, distance and the latest splits.
struct ExpandedStats: View {
    let stats: LiveStats
    /// While recording, the pace is the current kilometre's. Otherwise it is the whole run's.
    let showsSplitPace: Bool
    let rune: RuneViewHost?
    let collapse: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isAtTop = true

    private var pace: Double? {
        guard showsSplitPace else { return stats.secondsPerKilometre }
        return stats.splits.last.flatMap { $0.kind == .kilometre ? nil : $0.secondsPerKilometre }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 0)
                    largeMetric(showsSplitPace ? "Split avg. pace (/km)" : "Avg. pace (/km)",
                                value: pace.map { RunFormatting.pace($0, includeUnit: false) }, unknown: "–:––", size: 86)
                    Spacer(minLength: 0)
                    largeMetric("Distance (km)", value: stats.distanceMetres.map(DistanceFormat.kilometres), unknown: "–", size: 112)
                        .accessibilityIdentifier("record.stats.distance")
                    Spacer(minLength: 0)
                    RecentSplits(splits: stats.splits.filter { $0.kind != .timeOnly }.suffix(3),
                                 rune: dynamicTypeSize == .large ? rune : nil)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { scroll in
                scroll.contentOffset.y + scroll.contentInsets.top <= 1
            } action: { _, atTop in
                isAtTop = atTop
            }
            .simultaneousGesture(StatsSwipe(up: false, perform: collapse), isEnabled: isAtTop)
        }
    }

    private func largeMetric(_ title: String, value: String?, unknown: String, size: CGFloat) -> some View {
        VStack(spacing: 4) {
            Text(value ?? unknown)
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .accessibilityLabel(value ?? "Unavailable")
            Text(title).font(.headline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The last three kilometres. Rune draws them at the default text size.
private struct RecentSplits: View {
    let splits: ArraySlice<RunSplit>
    let rune: RuneViewHost?

    var body: some View {
        if let rune {
            content.hidden()
                .overlay { RuneContainer(host: rune, screen: .recordSplits(splits.map(runeSplit))) }
                .accessibilityRepresentation { content }
        } else {
            content
        }
    }

    private func runeSplit(_ split: RunSplit) -> RuneSplit {
        RuneSplit(ordinal: split.ordinal, pace: pace(split), progress: progress(split), partial: split.kind == .partial)
    }
    private func pace(_ split: RunSplit) -> String { split.secondsPerKilometre.map { RunFormatting.pace($0) } ?? "–:––" }
    private func progress(_ split: RunSplit) -> Double { min(1, split.distanceMetres / 1_000) }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Splits").font(.headline).accessibilityAddTraits(.isHeader)
            if splits.isEmpty {
                Text("Splits appear as you cover distance.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                RunMetricRow {
                    ForEach(splits, id: \.ordinal) { split in
                        VStack(alignment: .leading, spacing: 6) {
                            RunMetric(title: "Kilometre \(split.ordinal)", value: pace(split))
                            ProgressView(value: progress(split))
                                .tint(split.kind == .partial ? RunStyle.accent : .white)
                                .accessibilityLabel("Split distance")
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
    }
}
