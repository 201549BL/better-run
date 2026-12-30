import RecorderCore
import SwiftUI

/// The run's numbers. With `pulled` at 0 they stand in one row. At 1 they fill the card, and every number has slid and
/// grown between its two places.
struct LiveNumbers: View, @preconcurrency Animatable {
    let stats: LiveStats
    let bpm: Double?
    var pulled: Double
    /// The room there is at 1.
    let fullHeight: CGFloat
    @ScaledMetric(relativeTo: .title) private var small = 31

    var animatableData: Double { get { pulled } set { pulled = newValue } }

    var body: some View {
        // Small phones get smaller numbers, not fewer.
        let fit = min(1, fullHeight / 556), late = max(0, pulled * 5 - 4)
        let distance = stats.distanceMetres.map(DistanceFormat.kilometres)
        GeometryReader { space in
            let column = space.size.width / 3, row = 344 * fit
            ZStack(alignment: .topLeading) {
                number("Distance", distance, "km", size: mix(small, Self.width(distance) * fit), y: mix(0, 14 * fit))
                    .accessibilityIdentifier("record.distance")
                number("Time", stats.activeSeconds.map { RunFormatting.duration($0) }, "", width: column - 8, x: mix(column + 8, 0), y: mix(0, row))
                    .accessibilityIdentifier("record.duration")
                number("Avg. pace", stats.secondsPerKilometre.map(Self.pace), "/km", width: column - 4, x: mix(column * 2 + 12, column + 8), y: mix(0, row))
                    .accessibilityIdentifier("record.pace")
                if late > 0 {
                    Group {
                        number("This kilometre", stats.kilometrePace.map(Self.pace), "/km", size: mix(40, 84 * fit), y: mix(0, 196 * fit))
                            .accessibilityIdentifier("record.kilometre")
                        number("Heart rate", bpm.map { $0.formatted(.number.precision(.fractionLength(0))) }, "bpm", width: column - 4, x: column * 2 + 12, y: row)
                            .accessibilityIdentifier("record.heartRate")
                        RecentKilometres(splits: stats.recent.suffix(max(1, Int((fullHeight - 442 * fit) / 38))), scale: stats.paceScale)
                            .offset(y: 442 * fit)
                    }
                    .opacity(late)
                }
            }
        }
    }

    private func mix(_ down: Double, _ up: Double) -> Double { down + (up - down) * pulled }

    /// "9.99" can be larger than "10.00".
    private static func width(_ distance: String?) -> Double {
        switch distance?.count ?? 0 {
        case ...4: 116
        case 5: 98
        default: 80
        }
    }

    private static func pace(_ seconds: Double) -> String { RunFormatting.pace(seconds, includeUnit: false) }

    private func number(_ title: String, _ value: String?, _ unit: String, size: Double? = nil, width: Double? = nil,
                        x: Double = 0, y: Double) -> some View {
        let size = size ?? small, grown = max(0, size - small)
        return VStack(alignment: .leading, spacing: 4 - grown / 14) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3 + grown / 14) {
                Text(value ?? "–").font(.system(size: size, weight: .bold)).monospacedDigit().tracking(-size / 50)
                    // Rolling digits would be drawn cut off while they grow.
                    .contentTransition(.identity)
                if value != nil, !unit.isEmpty { Text(unit).font(size > 60 ? .title2 : .subheadline).foregroundStyle(.secondary) }
            }
            .minimumScaleFactor(0.6)
        }
        .lineLimit(1)
        .fixedSize(horizontal: width == nil, vertical: false)
        .frame(width: width.map { max(0, $0) }, alignment: .leading)
        .offset(x: x, y: y)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BigNumber.spoken(title, value, unit))
        .accessibilityAddTraits(.isStaticText)
    }
}

/// The same numbers below each other, for the largest text sizes.
struct LiveNumberList: View {
    let stats: LiveStats

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            BigNumber(title: "Distance", value: stats.distanceMetres.map(DistanceFormat.kilometres), unit: "km")
                .accessibilityIdentifier("record.distance")
            BigNumber(title: "Time", value: stats.activeSeconds.map { RunFormatting.duration($0) })
                .accessibilityIdentifier("record.duration")
            BigNumber(title: "This kilometre", value: stats.kilometrePace.map { RunFormatting.pace($0, includeUnit: false) }, unit: "/km")
            BigNumber(title: "Avg. pace", value: stats.secondsPerKilometre.map { RunFormatting.pace($0, includeUnit: false) }, unit: "/km")
        }
    }
}

/// The last kilometres. The one being run fills up.
private struct RecentKilometres: View {
    let splits: ArraySlice<RunSplit>
    let scale: RunScale?

    var body: some View {
        VStack(spacing: 14) {
            ForEach(splits, id: \.ordinal) { split in
                let covered = min(1, max(0, split.distanceMetres / 1_000))
                HStack(spacing: 12) {
                    Text("\(split.ordinal)").foregroundStyle(.secondary).frame(minWidth: 18, alignment: .leading)
                    GeometryReader { space in
                        Capsule().fill(.primary.opacity(0.08))
                        Capsule().fill(split.secondsPerKilometre.flatMap { scale?.colour($0) } ?? RunStyle.unreached)
                            .frame(width: max(10, space.size.width * covered))
                    }
                    .frame(height: 10)
                    Text(split.secondsPerKilometre.map { RunFormatting.pace($0, includeUnit: false) } ?? "–")
                        .fontWeight(.semibold).frame(minWidth: 50, alignment: .trailing)
                }
                .monospacedDigit().lineLimit(1).frame(height: 24)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Kilometre \(split.ordinal), \(RunFormatting.pace(split.secondsPerKilometre))")
            }
        }
    }
}
