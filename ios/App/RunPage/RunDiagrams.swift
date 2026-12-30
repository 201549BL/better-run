import Charts
import RecorderCore
import SwiftUI

/// One measure to draw along the run.
struct RunDiagram: Identifiable {
    let measure: RunMeasure
    /// Nil while the track is loading.
    let chart: RunChart?
    let summary: String?
    var id: RunMeasure { measure }

    /// Nil if there is nothing to draw, now or later.
    init?(_ measure: RunMeasure, _ chart: RunChart?, isLoading: Bool, summary: String?) {
        guard chart != nil || isLoading else { return nil }
        self.measure = measure
        self.chart = chart
        self.summary = summary
    }
}

/// A run's diagrams below each other, from edge to edge.
///
/// Nothing moves when the card is pulled up: its lower edge just uncovers the next diagram.
struct RunDiagrams: View {
    let diagrams: [RunDiagram]
    /// The run's elevation, drawn behind the other measures.
    let hills: RunChart?
    let scene: MapScene
    let showsOnlyFirst: Bool
    /// A diagram with its labels, at the usual text size.
    static let firstHeight: CGFloat = 146
    @ScaledMetric(relativeTo: .footnote) private var labelHeight = 20

    var body: some View {
        VStack(spacing: 38) {
            ForEach(diagrams) { diagram in
                Group {
                    if let chart = diagram.chart {
                        RunDiagramView(chart: chart, measure: diagram.measure, hills: diagram.measure == .elevation || hills?.axis != chart.axis ? nil : hills,
                                       summary: diagram.summary, scene: scene, labelHeight: labelHeight)
                    } else {
                        LoadingChart().padding(.horizontal, 24).frame(height: RunDiagramView.plotHeight + labelHeight)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("detail.\(diagram.measure)")
                .opacity(showsOnlyFirst && diagram.id != diagrams.first?.id ? 0 : 1)
            }
        }
        .animation(.smooth, value: showsOnlyFirst)
    }
}

/// A smooth line with its name and value above it, and the hills it was run over behind it.
/// A finger moves the card's numbers and the dot on the map, but only the diagram it touches shows a line.
private struct RunDiagramView: View {
    let chart: RunChart
    let measure: RunMeasure
    let hills: RunChart?
    let summary: String?
    let scene: MapScene
    let labelHeight: CGFloat

    static let plotHeight: CGFloat = 108

    /// The finger, if it is on this diagram.
    private var touched: Binding<Double?> {
        Binding {
            scene.touch.flatMap { $0.measure == measure ? $0.position : nil }
        } set: { position in
            if let position {
                scene.touch = .init(measure: measure, position: min(chart.length, max(0, position)), axis: chart.axis)
            } else if scene.touch?.measure == measure {
                scene.touch = nil
            }
        }
    }

    var body: some View {
        let scale = RunScale(chart, measure), touched = touched
        VStack(spacing: 4) {
            ZStack {
                if let hills {
                    let ground = RunScale(hills, .elevation)
                    plot(ground) { area(hills, ground, RunStyle.terrain.opacity(0.36)) }
                        .mask { Self.fade(1, 0.25) }
                }
                plot(scale) { area(chart, scale, scale.gradient(until: touched.wrappedValue, then: hills == nil ? RunStyle.unreached : .clear)) }
                    .mask { Self.fade(0.42, 0.03) }
                plot(scale) {
                    line(scale.gradient(until: touched.wrappedValue, then: Color(.systemGray)))
                    if let position = touched.wrappedValue, let value = height(at: position) {
                        PointMark(x: .value("Here", position), y: .value("Value", value))
                            .symbol { RouteDot(colour: RunStyle.action, size: 9) }
                            .accessibilityHidden(true)
                    }
                }
                .chartXSelection(value: touched)
                .accessibilityLabel(description)
            }
            .frame(height: Self.plotHeight + labelHeight)
            .overlay(alignment: .top) { heading(touched.wrappedValue) }
            .background { rules(touched.wrappedValue) }
            positions
        }
        .sensoryFeedback(.selection, trigger: touched.wrappedValue.map { Int($0 / interval) })
    }

    private var description: String {
        switch measure {
        case .pace: "Pace along the run, without stops. Faster pace is higher on the diagram."
        case .heartRate: "Heart rate along the run. Gaps have no readings."
        case .elevation: "Elevation along the run"
        }
    }

    private func heading(_ touched: Double?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(measure.title).fontWeight(.semibold)
            Spacer()
            if let touched {
                // The card's numbers follow the distance, but not the time.
                let place = chart.axis == .activeSeconds ? RunFormatting.duration(touched) + " · " : ""
                Text(place + measure.readout(chart.reading(at: touched).value)).fontWeight(.semibold)
            } else if let summary {
                Text(summary).foregroundStyle(.secondary)
            }
        }
        .font(.footnote).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, 24)
        .allowsHitTesting(false)
    }

    // ── The plot ──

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
    private func area(_ chart: RunChart, _ scale: RunScale, _ style: some ShapeStyle) -> some ChartContent {
        ForEach(Self.marks(chart)) { mark in
            AreaMark(x: .value("Position", mark.point.position), yStart: .value("Base", scale.bottom),
                     yEnd: .value("Value", mark.point.value), series: .value("Part", mark.line))
                .interpolationMethod(.monotone)
        }
        .foregroundStyle(style)
        .alignsMarkStylesWithPlotArea()
        .accessibilityHidden(true)
    }

    private func line(_ style: some ShapeStyle) -> some ChartContent {
        ForEach(Self.marks(chart)) { mark in
            LineMark(x: .value("Position", mark.point.position), y: .value("Value", mark.point.value), series: .value("Part", mark.line))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .accessibilityLabel(chart.axis == .metres ? RunFormatting.distance(mark.point.position) : RunFormatting.duration(mark.point.position))
                .accessibilityValue(measure.readout(mark.point.value))
        }
        .foregroundStyle(style)
        .alignsMarkStylesWithPlotArea()
    }

    private func plot(_ scale: RunScale, @ChartContentBuilder content: () -> some ChartContent) -> some View {
        Chart(content: content)
            .chartXScale(domain: 0...chart.length, range: .plotDimension(padding: 0))
            .chartYScale(domain: [scale.bottom, scale.top], range: .plotDimension(startPadding: 0, endPadding: labelHeight))
            .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
    }

    private static func fade(_ top: Double, _ bottom: Double) -> LinearGradient {
        LinearGradient(colors: [.black.opacity(top), .black.opacity(bottom)], startPoint: .top, endPoint: .bottom)
    }

    /// Where the line is at a position. Nil in a gap.
    private func height(at position: Double) -> Double? {
        for line in chart.lines {
            guard let next = line.firstIndex(where: { $0.position >= position }) else { continue }
            guard next > 0 else { return line[next].position == position ? line[next].value : nil }
            let start = line[next - 1], end = line[next]
            guard end.position > start.position else { return end.value }
            return start.value + (end.value - start.value) * (position - start.position) / (end.position - start.position)
        }
        return nil
    }

    // ── The distance or time below it ──

    private var interval: Double {
        let intervals: [Double] = switch chart.axis {
        case .metres: [100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000, 50_000]
        case .activeSeconds: [60, 120, 300, 600, 1_200, 1_800, 3_600, 7_200, 14_400]
        }
        return intervals.first { chart.length / $0 <= 8 } ?? chart.length / 8
    }

    /// A label at the very end wouldn't fit.
    private var steps: [Double] { Array(stride(from: interval, to: chart.length * 0.97, by: interval)) }

    /// The steps, and the line under a finger.
    private func rules(_ touched: Double?) -> some View {
        GeometryReader { space in
            ForEach(steps, id: \.self) { step in
                VerticalLine().stroke(.primary.opacity(0.13), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    // Below the heading, which would be hard to read behind it.
                    .padding(.top, labelHeight)
                    .frame(width: 1).offset(x: step / chart.length * space.size.width)
            }
            if let touched {
                RunStyle.accent.frame(width: 1.5).offset(x: touched / chart.length * space.size.width - 0.75)
            }
        }
        .accessibilityHidden(true)
    }

    private var positions: some View {
        GeometryReader { space in
            ForEach(steps, id: \.self) { step in
                Text(label(step)).font(.caption2).foregroundStyle(.secondary).fixedSize()
                    .position(x: step / chart.length * space.size.width, y: 7)
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    private func label(_ step: Double) -> String {
        let value = step / (chart.axis == .metres ? 1_000 : 60), unit = chart.axis == .metres ? " km" : " min"
        return value.formatted(.number.precision(.fractionLength(0...1))) + (step == steps.first ? unit : "")
    }
}

private struct VerticalLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}
