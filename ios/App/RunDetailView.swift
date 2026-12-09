import SwiftUI
import Charts
import RecorderCore

struct RunReviewView: View {
    @Bindable var model: RunModel
    let run: RunRecord
    @Environment(\.dismiss) private var dismiss
    @State private var detail: RunDetail?
    @State private var issue: String?
    @State private var confirmDiscard = false

    var body: some View {
        List {
            if let failure = model.issue ?? model.snapshot?.storageError {
                Text(failure).foregroundStyle(.red)
            }
            if let detail {
                RunDetailSections(detail: detail)
            } else if issue == nil {
                ProgressView("Loading this run…")
            }
            if let issue {
                Section {
                    Text("Run details could not load. \(issue)").foregroundStyle(.red)
                    Button("Retry details") { Task { await load() } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(RunStyle.background)
        .listSectionSpacing(18)
        .navigationTitle("Review run")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back to run") { dismiss() }
                    .disabled(model.busy)
                    .accessibilityIdentifier("record.review.back")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            RunMetricRow {
                Button("Discard", role: .destructive) { confirmDiscard = true }
                    .buttonStyle(RecordActionStyle(primary: false))
                    .accessibilityIdentifier("record.discard")
                Button("Save") { model.action { try await $0.finish() } }
                    .buttonStyle(RecordActionStyle())
                    .accessibilityIdentifier("record.save")
            }
            .disabled(model.busy)
            .padding(16)
            .background(RunStyle.background)
        }
        .task(id: RunRevision(run)) { await load() }
        .alert("Discard this run?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) {}
            Button("Discard run", role: .destructive) {
                model.action { try await $0.discard() }
            }
        } message: {
            Text("This run won’t appear in History.")
        }
    }

    private func load() async {
        issue = nil
        do {
            let result = try await model.detail(run.id, reusing: detail)
            guard !Task.isCancelled, model.snapshot?.run?.id == run.id,
                  model.snapshot?.run?.state == .reviewing, let result else { return }
            detail = result
        } catch {
            guard !Task.isCancelled else { return }
            issue = error.localizedDescription
        }
    }
}

struct RunDetailSections: View {
    let detail: RunDetail
    var savedRecording: SavedRunDetail?
    @State private var showExpandedRoute = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 20) {
                route(detail.metrics)
                VStack(alignment: .leading, spacing: 8) {
                    Text(RunFormatting.date(detail.inspection.run)).font(.subheadline).foregroundStyle(.secondary)
                    Text("Outdoor run").font(.largeTitle.weight(.heavy)).accessibilityAddTraits(.isHeader)
                }
                RunMetricRow {
                    RunMetric(title: "Distance", value: RunFormatting.distance(detail.metrics.summary.distanceMetres))
                    RunMetric(title: "Avg. pace", value: RunFormatting.pace(detail.metrics.summary.secondsPerKilometre))
                    RunMetric(title: "Active time", value: RunFormatting.duration(detail.metrics.summary.activeSeconds))
                }
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.summary")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .sheet(isPresented: $showExpandedRoute) { expandedRoute }
        }
        splits(detail.metrics)
        heartRate(detail.metrics)
        paceChart(detail.metrics)
        elevation(detail.metrics)
        bestEfforts(detail.metrics.bestEfforts)
        Section("Recording details") {
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("Elapsed time", value: RunFormatting.duration(detail.metrics.summary.elapsedSeconds))
                LabeledContent("Estimated moving time", value: RunFormatting.duration(detail.metrics.movement?.movingSeconds))
                if let movement = detail.metrics.movement {
                    LabeledContent("Estimated stopped time", value: RunFormatting.duration(movement.stoppedSeconds))
                    let unknown = max(0, (detail.metrics.summary.activeSeconds ?? 0) - movement.coveredActiveSeconds)
                    if unknown >= 1 {
                        LabeledContent("Movement unknown", value: RunFormatting.duration(unknown))
                    }
                }
                LabeledContent("Heart-rate source", value: detail.inspection.run.heartRate.source?.name ?? "GPS only")
                LabeledContent("GPS coverage", value: detail.metrics.issues.contains(.invalidTiming) ? "Unavailable" : RunFormatting.duration(detail.metrics.gpsCoveredActiveSeconds))
                Text("Date and time use the run's original local offset. Distance uses the connected route segments above.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .runCard()
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        if !detail.metrics.issues.isEmpty {
            Section("Coverage and quality") {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(detail.metrics.issues.sorted { $0.rawValue < $1.rawValue }, id: \.self) { metricIssue in
                        Label(RunFormatting.issue(metricIssue), systemImage: "info.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .runCard()
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        Section {
            NavigationLink("Raw recording and export") {
                RawRecordingView(inspection: detail.inspection, savedRecording: savedRecording)
            }
            .accessibilityIdentifier("detail.raw")
            Text("Calculation version \(detail.metrics.source.calculationVersion) · Recording revision \(detail.metrics.source.revision)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func route(_ metrics: RunMetrics) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if metrics.routeSegments.isEmpty {
                ContentUnavailableView("No supported route", systemImage: "location.slash", description: Text("There aren’t enough connected GPS fixes to draw a route. Raw fixes remain available below."))
            } else {
                Button {
                    showExpandedRoute = true
                } label: {
                    Label("Explore route", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .frame(height: 220)
                        .contentShape(Rectangle())
                        .background {
                            RunRouteMap(segments: metrics.routeSegments, presentation: .preview)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Explore recorded route")
                .accessibilityIdentifier("detail.expandRoute")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.route")
    }

    private var expandedRoute: some View {
        NavigationStack {
            RunRouteMap(segments: detail.metrics.routeSegments)
                .frame(maxHeight: .infinity)
                .navigationTitle("Route")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showExpandedRoute = false }
                    }
                }
        }
    }

    private func splits(_ metrics: RunMetrics) -> some View {
        Section("Splits") {
            VStack(alignment: .leading, spacing: 14) {
                if metrics.splits.isEmpty {
                    Text("Splits are unavailable for this timing evidence.").foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("Split")
                        Spacer()
                        Text("Active time")
                    }.font(.caption).foregroundStyle(.secondary)
                }
                ForEach(metrics.splits.indices, id: \.self) { index in
                    let split = metrics.splits[index]
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(splitTitle(split)).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(RunFormatting.duration(split.activeSeconds)).monospacedDigit()
                        }
                        HStack {
                            Text(RunFormatting.distance(split.distanceMetres))
                            Spacer()
                            Text(RunFormatting.pace(split.secondsPerKilometre)).fontWeight(.semibold).foregroundStyle(.primary)
                        }.font(.subheadline).foregroundStyle(.secondary)
                        if let elevation = metrics.elevation?.splits[split.ordinal] {
                            Label("+\(RunFormatting.elevation(elevation.gainMetres)) / −\(RunFormatting.elevation(elevation.lossMetres))",
                                  systemImage: "mountain.2")
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityLabel("Estimated climb \(RunFormatting.elevation(elevation.gainMetres)), descent \(RunFormatting.elevation(elevation.lossMetres))")
                            if let gap = elevation.gradeAdjustedPace {
                                LabeledContent("Grade-adjusted pace", value: RunFormatting.pace(gap.secondsPerKilometre))
                                    .font(.subheadline)
                            }
                        }
                        if let heartRate = metrics.splitHeartRates[split.ordinal] {
                            LabeledContent("Average heart rate", value: RunFormatting.bpm(heartRate.averageBPM))
                                .font(.subheadline)
                            Text("Heart-rate coverage \(coverage(heartRate.coveredActiveSeconds, of: split.activeSeconds))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let pace = split.secondsPerKilometre,
                           let slowest = metrics.splits.compactMap(\.secondsPerKilometre).max(), slowest > 0 {
                            ProgressView(value: pace, total: slowest)
                                .tint(RunStyle.accent)
                                .padding(.vertical, 4)
                                .accessibilityHidden(true)
                        }
                        if split.unlocatedActiveSeconds > 0 {
                            Text("\(RunFormatting.duration(split.unlocatedActiveSeconds)) without supported GPS distance")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if index != metrics.splits.indices.last { Divider() }
                }
                Text("Split times include stationary time and GPS gaps. Missing distance is not estimated.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.splits")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private func heartRate(_ metrics: RunMetrics) -> some View {
        Section("Heart rate") {
            VStack(alignment: .leading, spacing: 14) {
                RunMetricRow {
                    RunMetric(title: "Average", value: RunFormatting.bpm(metrics.heartRate.averageBPM))
                    RunMetric(title: "Maximum", value: RunFormatting.bpm(metrics.heartRate.maximumBPM))
                }
                LabeledContent("Active-time coverage", value: metrics.issues.contains(.invalidTiming) ? "Unavailable"
                    : coverage(metrics.heartRate.coveredActiveSeconds, of: metrics.heartRate.activeSeconds)).font(.subheadline)
                if metrics.heartRate.spans.isEmpty {
                    Text("No supported heart-rate duration. Missing data is not zero BPM.").foregroundStyle(.secondary)
                } else {
                    Chart {
                        ForEach(metrics.heartRate.spans.indices, id: \.self) { index in
                            let span = metrics.heartRate.spans[index]
                            RuleMark(xStart: .value("Start active seconds", span.startActiveSeconds),
                                     xEnd: .value("End active seconds", span.endActiveSeconds), y: .value("BPM", span.bpm))
                                .lineStyle(StrokeStyle(lineWidth: 3))
                                .foregroundStyle(span.provenance == .bluetoothPhoneReceipt ? RunStyle.accent : Color.teal)
                        }
                    }
                    .chartXScale(domain: 0...max(1, metrics.heartRate.activeSeconds))
                    .chartYScale(domain: .automatic(includesZero: false))
                    .chartXAxisLabel("Active seconds")
                    .chartYAxisLabel("BPM")
                    .frame(height: 200)
                    .accessibilityLabel("Supported heart-rate spans. Gaps have no coverage.")
                    Text("Each line covers only its supported interval. Bluetooth uses phone receipt time. Legacy HealthKit intervals retain their declared times.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.heartRate")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private func paceChart(_ metrics: RunMetrics) -> some View {
        Section("Pace") {
            VStack(alignment: .leading, spacing: 14) {
                RunMetricRow {
                    RunMetric(title: "Average pace", value: RunFormatting.pace(metrics.summary.secondsPerKilometre))
                    RunMetric(title: "Grade-adjusted", value: RunFormatting.pace(metrics.elevation?.change.gradeAdjustedPace?.secondsPerKilometre))
                }
                if metrics.paceSpans.isEmpty {
                    Text("There isn’t enough reliable GPS movement for a pace chart.").foregroundStyle(.secondary)
                } else {
                    Chart {
                        ForEach(metrics.paceSpans, id: \.startActiveSeconds) { span in
                            RuleMark(xStart: .value("Start active seconds", span.startActiveSeconds),
                                     xEnd: .value("End active seconds", span.endActiveSeconds),
                                     y: .value("Pace", -span.secondsPerKilometre))
                                .foregroundStyle(RunStyle.accent)
                                .lineStyle(StrokeStyle(lineWidth: 3))
                        }
                    }
                    .chartXScale(domain: 0...max(1, metrics.summary.activeSeconds ?? 0),
                                 range: .plotDimension(endPadding: 20))
                    .chartYScale(domain: paceScale(metrics.paceSpans))
                    .chartYAxis {
                        AxisMarks { mark in
                            AxisGridLine()
                            AxisValueLabel {
                                if let seconds = mark.as(Double.self) {
                                    Text(RunFormatting.pace(-seconds, includeUnit: false)).frame(width: 42, alignment: .leading)
                                }
                            }
                        }
                    }
                    .chartXAxisLabel("Active seconds")
                    .chartYAxisLabel("Min/km")
                    .frame(height: 200)
                    .accessibilityLabel("Pace over active time. Faster pace is higher on the chart.")
                    Text("Compare with elevation at the same time. Pace uses about 30 seconds of connected GPS data per line.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Grade-adjusted pace estimates equivalent flat-ground pace. It needs reliable elevation for at least 90% of active time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.pace")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private func bestEfforts(_ efforts: [RunBestEffort]) -> some View {
        Section("Best efforts in this run") {
            if efforts.isEmpty {
                Text("No continuous GPS stretch reached a benchmark distance.").foregroundStyle(.secondary)
            } else {
                ForEach(efforts, id: \.benchmark) { effort in
                    LabeledContent(RunFormatting.benchmark(effort.benchmark), value: RunFormatting.duration(effort.elapsedSeconds))
                }
                Text("Fastest continuous stretches by elapsed time, including stops. Pauses and GPS gaps break a stretch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("detail.bestEfforts")
    }

    private func paceScale(_ spans: [RunPaceSpan]) -> ClosedRange<Double> {
        let paces = spans.lazy.map(\.secondsPerKilometre)
        guard let fastest = paces.min(), let slowest = paces.max() else { return -600 ... -300 }
        let padding = max(15, (90 - (slowest - fastest)) / 2)
        // Chart coordinates are negated so faster paces appear higher.
        return -(slowest + padding) ... -max(0, fastest - padding)
    }

    private func elevation(_ metrics: RunMetrics) -> some View {
        Section("Elevation") {
            VStack(alignment: .leading, spacing: 14) {
                if let elevation = metrics.elevation {
                    RunMetricRow {
                        RunMetric(title: "Climbed", value: RunFormatting.elevation(elevation.change.gainMetres))
                        RunMetric(title: "Descended", value: RunFormatting.elevation(elevation.change.lossMetres))
                    }
                    LabeledContent("Active-time coverage",
                                   value: coverage(elevation.change.coveredActiveSeconds, of: metrics.summary.activeSeconds ?? 0))
                        .font(.subheadline)
                    Chart {
                        ForEach(elevation.segments.indices, id: \.self) { index in
                            ForEach(elevation.segments[index], id: \.activeSeconds) { point in
                                LineMark(x: .value("Active seconds", point.activeSeconds),
                                         y: .value("Elevation", point.altitudeMetres),
                                         series: .value("Segment", index))
                                    .foregroundStyle(RunStyle.accent)
                            }
                        }
                    }
                    .chartXScale(domain: 0...max(1, metrics.summary.activeSeconds ?? 0),
                                 range: .plotDimension(endPadding: 20))
                    .chartYScale(domain: elevationScale(elevation))
                    .chartYAxis {
                        AxisMarks { mark in
                            AxisGridLine()
                            AxisValueLabel {
                                if let metres = mark.as(Double.self) {
                                    Text(metres.formatted(.number.precision(.fractionLength(0)))).frame(width: 42, alignment: .leading)
                                }
                            }
                        }
                    }
                    .chartXAxisLabel("Active seconds")
                    .chartYAxisLabel("Metres")
                    .frame(height: 200)
                    .accessibilityLabel("Estimated elevation over active time")
                    .accessibilityIdentifier("detail.elevationChart")
                    Text("Estimates use smoothed GPS altitude. Small changes can fall below the accuracy of the recording.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("There isn’t enough reliable elevation data for this run.").foregroundStyle(.secondary)
                }
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.elevation")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    private func elevationScale(_ elevation: RunElevation) -> ClosedRange<Double> {
        let altitudes = elevation.segments.lazy.joined().map(\.altitudeMetres)
        guard let lowest = altitudes.min(), let highest = altitudes.max() else { return 0...40 }
        let span = highest - lowest
        let padding = max(span * 0.1, (40 - span) / 2)
        let lower = ((lowest - padding) / 5).rounded(.down) * 5
        let upper = ((highest + padding) / 5).rounded(.up) * 5
        return lower...upper
    }

    private func coverage(_ covered: Double, of active: Double) -> String {
        guard active > 0 else { return "Unavailable" }
        return String(format: "%.0f%%", min(100, covered / active * 100)) + " · "
            + RunFormatting.duration(covered) + " of " + RunFormatting.duration(active)
    }
    private func splitTitle(_ split: RunSplit) -> String {
        switch split.kind {
        case .kilometre: "Kilometre \(split.ordinal)"
        case .partial: "Final partial kilometre"
        case .timeOnly: "Time without measured distance"
        }
    }
}
