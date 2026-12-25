import Charts
import RecorderCore
import SwiftUI

/// What a chart measures, and how its values are scaled and written.
enum RunMeasure {
    case heartRate, pace, elevation

    var unit: String {
        switch self {
        case .heartRate: "bpm"
        case .pace: "/km"
        case .elevation: "m"
        }
    }

    var colour: Color {
        switch self {
        case .heartRate, .pace: RunStyle.accent
        case .elevation: RunStyle.terrain
        }
    }

    var readoutColour: Color {
        switch self {
        case .heartRate, .pace: RunStyle.action
        case .elevation: RunStyle.terrainReadout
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

    var intervals: [Double] {
        switch self {
        case .heartRate: [10, 20, 50]
        case .pace: [30, 60, 120, 300, 600]
        case .elevation: [10, 20, 50, 100, 200, 500, 1_000, 2_000]
        }
    }

    func label(_ value: Double) -> String {
        switch self {
        case .pace: RunFormatting.pace(value, includeUnit: false)
        case .heartRate, .elevation: value.formatted(.number.precision(.fractionLength(0)))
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
}

/// A vertical scale that starts and ends on a labelled line.
private struct RunChartScale {
    let bottom: Double
    let top: Double
    let ticks: [Double]

    init(_ chart: RunChart, _ measure: RunMeasure) {
        let values = chart.averages.compactMap(\.self)
        let lowest = values.min() ?? 0, highest = values.max() ?? 0
        let padding = max((highest - lowest) * 0.05, (measure.minimumSpan - (highest - lowest)) / 2)
        let interval = measure.intervals.first { (highest - lowest + 2 * padding) / $0 <= 6 } ?? measure.intervals.last ?? 1
        // Only an altitude can be below zero.
        let start = measure == .elevation ? lowest - padding : max(0, lowest - padding)
        let first = (start / interval).rounded(.down) * interval
        let last = max(first + interval, ((highest + padding) / interval).rounded(.up) * interval)
        (bottom, top) = measure.isLowestOnTop ? (last, first) : (first, last)
        ticks = Array(stride(from: first, through: last, by: interval))
    }

    /// The same height on another scale.
    func place(_ value: Double, on other: RunChartScale) -> Double {
        other.bottom + (value - bottom) / (top - bottom) * (other.top - other.bottom)
    }
}

/// Every chart on the run page: a smooth filled line, the hills it was run over, and the value under a finger.
struct RunChartView: View {
    let chart: RunChart
    let measure: RunMeasure
    /// The run's elevation, drawn behind another measure.
    var terrain: RunChart?
    @State private var touched: Double?

    private static let readoutHeight: CGFloat = 26
    static let height = 200 + readoutHeight

    var body: some View {
        let scale = RunChartScale(chart, measure)
        Chart {
            area(chart, name: "Value", base: scale.bottom) { $0 }
                .foregroundStyle(measure.colour.opacity(0.55))
            if let terrain, terrain.axis == chart.axis {
                let heights = RunChartScale(terrain, .elevation)
                area(terrain, name: "Terrain", base: scale.bottom) { heights.place($0, on: scale) }
                    .foregroundStyle(RunStyle.terrain.opacity(0.35))
            }
            line
            if let touched { readout(chart.reading(at: touched)) }
        }
        .chartXScale(domain: 0...chart.length)
        .chartYScale(domain: [scale.bottom, scale.top])
        .chartXAxis {
            AxisMarks(values: positions) { mark in
                AxisGridLine()
                AxisValueLabel(anchor: .top) { if let position = mark.as(Double.self) { Text(positionLabel(position)) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: scale.ticks) { mark in
                AxisGridLine()
                AxisValueLabel {
                    if let value = mark.as(Double.self) {
                        Text(value == scale.bottom ? measure.unit : measure.label(value))
                    }
                }
            }
        }
        .chartXSelection(value: $touched)
        .chartLegend(.hidden)
        .padding(.top, Self.readoutHeight)
        .frame(height: Self.height)
    }

    private struct Mark: Identifiable {
        let id: Int
        let line: Int
        let point: RunChart.Point
    }

    private static func marks(_ chart: RunChart) -> [Mark] {
        chart.lines.enumerated().flatMap { line, points in points.map { (line, $0) } }
            .enumerated().map { Mark(id: $0.offset, line: $0.element.0, point: $0.element.1) }
    }

    /// Lines are kept apart by `series`, so nothing is drawn where nothing was measured.
    private func area(_ chart: RunChart, name: String, base: Double, height: @escaping (Double) -> Double) -> some ChartContent {
        ForEach(Self.marks(chart)) { mark in
            AreaMark(x: .value("Position", mark.point.position), yStart: .value("Base", base),
                     yEnd: .value(name, height(mark.point.value)), series: .value("Part", "\(name) \(mark.line)"))
                .interpolationMethod(.monotone)
        }
        .accessibilityHidden(true)
    }

    private var line: some ChartContent {
        ForEach(Self.marks(chart)) { mark in
            LineMark(x: .value("Position", mark.point.position), y: .value("Value", mark.point.value),
                     series: .value("Part", "Line \(mark.line)"))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .foregroundStyle(measure.colour)
                .accessibilityLabel(place(mark.point.position))
                .accessibilityValue(measure.readout(mark.point.value))
        }
    }

    @ChartContentBuilder
    private func readout(_ reading: (position: Double, value: Double?)) -> some ChartContent {
        RuleMark(x: .value("Position", reading.position))
            .lineStyle(StrokeStyle(lineWidth: 1.5))
            .foregroundStyle(Color.primary)
            .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(measure.readout(reading.value)).font(.subheadline.weight(.semibold))
                    Text(place(reading.position)).font(.caption2).opacity(0.85)
                }
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(measure.readoutColour, in: RoundedRectangle(cornerRadius: 6))
            }
        if let value = reading.value {
            PointMark(x: .value("Position", reading.position), y: .value("Value", value))
                .symbolSize(50)
                .foregroundStyle(Color.primary)
        }
    }

    private func place(_ position: Double) -> String {
        switch chart.axis {
        case .metres: RunFormatting.distance(position)
        case .activeSeconds: RunFormatting.duration(position)
        }
    }

    private var positions: [Double] {
        let intervals: [Double] = switch chart.axis {
        case .metres: [100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000, 50_000]
        case .activeSeconds: [60, 120, 300, 600, 1_200, 1_800, 3_600, 7_200, 14_400]
        }
        let interval = intervals.first { chart.length / $0 <= 5 } ?? chart.length / 5
        // A label at the very end wouldn't fit.
        return Array(stride(from: interval, through: chart.length * 0.96, by: interval))
    }

    private func positionLabel(_ position: Double) -> String {
        switch chart.axis {
        case .metres: (position / 1_000).formatted(.number.precision(.fractionLength(0...1))) + " km"
        case .activeSeconds: (position / 60).formatted(.number.precision(.fractionLength(0))) + " min"
        }
    }
}
