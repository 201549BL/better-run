import RecorderCore
import SwiftUI

/// What a chart measures, and how its values are scaled and written.
enum RunMeasure {
    case heartRate, pace, elevation

    var title: String {
        switch self {
        case .heartRate: "Heart rate"
        case .pace: "Pace"
        case .elevation: "Elevation"
        }
    }

    /// A faster pace is a lower number, and it belongs at the top.
    var isLowestOnTop: Bool { self == .pace }

    /// Without a smallest span, a flat route or a steady heart rate would look dramatic.
    var minimumSpan: Double {
        switch self {
        case .heartRate: 30
        case .pace: 90
        case .elevation: 40
        }
    }

    func readout(_ value: Double?) -> String {
        guard let value else { return "No reading" }
        switch self {
        case .heartRate: return RunFormatting.bpm(value)
        case .pace: return RunFormatting.pace(value)
        case .elevation: return RunFormatting.elevation(value)
        }
    }

    /// The weakest and the strongest colour. Only pace has two: stronger is faster.
    fileprivate var colours: (faint: Color, strong: Color) {
        switch self {
        case .pace: (.light(0xFF85B3, dark: 0x9E3366), .light(0xA81252, dark: 0xFF9EC7))
        case .heartRate: (RunStyle.accent, RunStyle.accent)
        case .elevation: (.light(0x5C5C5C, dark: 0xC7C7C7), .light(0x5C5C5C, dark: 0xC7C7C7))
        }
    }
}

/// How one measure of a run becomes heights and colours. The map, the pace diagram and the splits share the pace scale,
/// so a colour means the same in all three.
struct RunScale {
    let bottom: Double
    let top: Double
    private let chart: RunChart
    private let slowest: Double
    private let fastest: Double
    private let colours: (faint: Color, strong: Color)

    init(_ chart: RunChart, _ measure: RunMeasure) {
        self.chart = chart
        colours = measure.colours
        let values = chart.averages.compactMap(\.self), least = values.min() ?? 0, most = values.max() ?? 1
        let spare = max((most - least) * 0.06, (measure.minimumSpan - (most - least)) / 2)
        let low = least - spare, high = most + spare
        // Room below the line, so the fill has somewhere to fade.
        let room = (high - low) * 0.12
        (bottom, top) = measure.isLowestOnTop ? (high + room, low) : (low - room, high)
        (slowest, fastest) = measure.isLowestOnTop ? (high, low) : (low, high)
    }

    func colour(_ value: Double) -> Color {
        colours.faint.mix(with: colours.strong, by: min(1, max(0, (value - slowest) / (fastest - slowest))))
    }

    /// Grey where nothing was measured.
    func colour(at position: Double) -> Color { chart.reading(at: position).value.map { colour($0) } ?? RunStyle.unreached }

    /// The run's colours from left to right as far as `end`, then `rest`.
    func gradient(until end: Double?, then rest: Color) -> LinearGradient {
        let step = 1 / Double(chart.averages.count), end = end.map { min(1, max(0, $0 / chart.length)) }
        var stops = chart.averages.indices.compactMap { index -> Gradient.Stop? in
            let place = (Double(index) + 0.5) * step
            return place < end ?? 1 ? .init(color: colour(at: place * chart.length), location: place) : nil
        }
        if let end {
            stops += [.init(color: colour(at: end * chart.length), location: end),
                      .init(color: rest, location: end), .init(color: rest, location: 1)]
        }
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }
}

private extension Color {
    static func light(_ light: Int, dark: Int) -> Color {
        func colour(_ hex: Int) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? colour(dark) : colour(light) })
    }
}
