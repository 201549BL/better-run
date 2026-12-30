import RecorderCore
import RunSpace
import SwiftUI

/// The run's distance, time and pace, or how far it had come where a finger is on a diagram.
struct RunTotals: View {
    let activity: ActivityRecord
    let track: TrackMetrics?
    let scene: MapScene
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Only a track knows how long each part of the run took.
        let metres = scene.touchedMetres, seconds = metres.flatMap { track?.movingSeconds(at: $0) }
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        layout {
            if let metres, let seconds {
                // The first metres are too few to give a pace.
                let pace = metres < 100 ? nil : ActivityRecord.pace(metres: metres, seconds: seconds)
                numbers(metres, "Moving time", seconds, pace)
            } else {
                numbers(activity.metres, activity.timeTitle, activity.activeSeconds, activity.secondsPerKilometre)
            }
        }
    }

    @ViewBuilder private func numbers(_ metres: Double?, _ timeTitle: String, _ seconds: Double?, _ pace: Double?) -> some View {
        BigNumber(title: "Distance", value: metres.map(DistanceFormat.kilometres), unit: "km")
        divider
        BigNumber(title: timeTitle, value: seconds.map { RunFormatting.duration($0) })
        divider
        BigNumber(title: "Avg. pace", value: pace.map { RunFormatting.pace($0, includeUnit: false) }, unit: "/km")
    }

    @ViewBuilder private var divider: some View {
        if !textSize.isAccessibilitySize { Divider().frame(height: 50) }
    }
}

/// One of the few numbers that a card is about.
struct BigNumber: View {
    let title: String
    /// Nil is unknown, which isn't zero.
    let value: String?
    var unit = ""
    @ScaledMetric(relativeTo: .title) private var size = 31

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value ?? "–").font(.system(size: size, weight: .bold)).monospacedDigit().tracking(-0.6)
                if value != nil, !unit.isEmpty { Text(unit).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(title, value, unit))
        .accessibilityAddTraits(.isStaticText)
    }

    static func spoken(_ title: String, _ value: String?, _ unit: String) -> String {
        "\(title), " + (value.map { unit.isEmpty ? $0 : "\($0) \(unit)" } ?? "Unavailable")
    }
}
