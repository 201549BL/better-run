import SwiftUI
import UIKit
import MapKit
import RecorderCore

struct RecordView: View {
    @Bindable var model: RunModel
    let isSelected: Bool
    var showHistory: () -> Void
    #if BETTER_RUN_RUNE
    var runeStats: ((RuneRecordStats) -> AnyView)? = nil
    var runeSplits: (([RuneSplit]) -> AnyView)? = nil
    @ScaledMetric(relativeTo: .title2) private var compactValueSize = 25
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmDiscard = false
    @State private var confirmStartWithoutBelt = false
    @State private var drawerExpanded = false
    @State private var drawerDetailsAtTop = true
    @State private var drawerDrag: CGFloat = 0
    @GestureState private var drawerDragActive = false
    @State private var statsExpanded = false
    @State private var expandedStatsAtTop = true
    @State private var reviewPresented = false
    @State private var drawerHeaderHeight: CGFloat = 122
    @State private var compactStatsHeight: CGFloat = 112
    @State private var gpsCheckStartedAt: Date?
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize = 72
    private var state: RunState? { model.snapshot?.run?.state }
    private var backlog: Bool { model.snapshot?.captureStop != nil && !model.ready }
    private var unavailable: Bool { model.busy || model.recorder == nil }
    private var showsPreparation: Bool { model.ready }
    private var shouldRestoreBelt: Bool {
        isSelected && scenePhase == .active && model.snapshot != nil && showsPreparation
    }
    private var shouldFindGPS: Bool {
        isSelected && scenePhase == .active && model.snapshot != nil
            && !model.capture.needsLocationSettings
            && (showsPreparation || (needsGPSForResume && !model.legacyHeartRate))
    }
    private var recordingPaused: Bool { state == .paused || state == .reviewing }
    private var needsGPSForResume: Bool { state == .interrupted || state == .reviewing || (state == .paused && backlog) }
    private var canShowRecordingMap: Bool { state == .recording || recordingPaused || state == .finishing }
    private var showsRecordingCanvas: Bool { showsPreparation || state == .starting || canShowRecordingMap }
    private var checkingGPS: Bool {
        guard let gpsCheckStartedAt, !model.capture.needsLocationSettings, !model.capture.usableFix else { return false }
        return Date.now.timeIntervalSince(gpsCheckStartedAt) < 8
    }
    private var hasNotices: Bool {
        model.issue != nil || model.snapshot?.issue != nil
            || model.capture.locationFailure != nil || model.resultsIssue != nil
    }
    private var latestMetrics: RunMetrics? {
        guard let run = model.snapshot?.run, let metrics = model.currentMetrics,
              metrics.source.runID == run.id, metrics.source.generation == run.generation else { return nil }
        return metrics
    }

    var body: some View {
        Group {
            if showsRecordingCanvas {
                recordingCanvas
            } else {
                recordingStatus
            }
        }
        .background(RunStyle.background)
        .navigationTitle("Record")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(showsRecordingCanvas ? .hidden : .visible, for: .navigationBar)
        .toolbarVisibility(showsRecordingCanvas ? .hidden : .visible, for: .tabBar)
        .preferredColorScheme(statsExpanded && isSelected ? .dark : nil)
        .onChange(of: showsPreparation) { _, preparing in
            if preparing {
                drawerExpanded = false
                statsExpanded = false
            }
        }
        .onChange(of: showsRecordingCanvas) { _, visible in
            if !visible {
                drawerExpanded = false
                statsExpanded = false
            }
        }
        .onChange(of: drawerDragActive) { _, active in
            if !active && drawerDrag != 0 {
                // A cancelled gesture has no onEnded callback.
                Task { @MainActor in
                    if !drawerDragActive && drawerDrag != 0 { setDrawerExpanded(drawerExpanded) }
                }
            }
        }
        .onChange(of: shouldFindGPS, initial: true) { _, shouldFind in
            if shouldFind { findGPS() }
        }
        .onChange(of: shouldRestoreBelt, initial: true) { _, shouldRestore in
            if shouldRestore { model.capture.restoreHeartRatePreview() }
        }
        .onChange(of: isSelected && state == .reviewing, initial: true) { _, reviewing in
            reviewPresented = reviewing
        }
        .sheet(isPresented: $reviewPresented) {
            if let run = model.snapshot?.run {
                NavigationStack {
                    RunReviewView(model: model, run: run).id(run.id)
                }
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(model.busy)
            }
        }
        .onChange(of: model.issue) { _, issue in
            if issue != nil && showsRecordingCanvas { setDrawerExpanded(true) }
        }
        .onChange(of: backlog) { _, stopped in
            if stopped && showsRecordingCanvas { setDrawerExpanded(true) }
        }
        .toolbar {
            if state != .reviewing {
                ToolbarItem(placement: .topBarTrailing) { diagnosticsLink }
            }
        }
        .alert("Heart-rate belt isn’t ready", isPresented: $confirmStartWithoutBelt) {
            Button("Start without heart rate") { model.startGPS() }
            Button("Wait", role: .cancel) {}
        } message: {
            Text("Wait for a live reading or start the run with GPS only.")
        }
        .alert("Discard this interrupted recording?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) {}
            Button("Discard interrupted recording", role: .destructive) { model.action(RecordingMessage.discard) { try await $0.discard() } }
        } message: {
            Text("It will leave recovery and will not appear in saved history. Raw evidence remains in local storage.")
        }
    }

    private var recordingStatus: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                switch state {
                case .saving: saving
                default: interruptedRecording
                }
                if hasNotices { notices }
                if dynamicTypeSize.isAccessibilitySize { controls }
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 12) { controls }
                    .padding(16)
                    .background(RunStyle.background)
            }
        }
    }

    private var recordingCanvas: some View {
        GeometryReader { geometry in
            let maximumDrawerHeight = min(410, geometry.size.height * 0.49)
            let mapAttributionInset = drawerHeaderHeight + compactStatsHeight + geometry.safeAreaInsets.bottom + 20
            let restingDrawerHeight = drawerExpanded ? maximumDrawerHeight : 0
            let drawerHeight = min(maximumDrawerHeight, max(0, restingDrawerHeight - drawerDrag))
            let compactStatsOpacity = 1 - min(1, drawerHeight / 64)
            TimelineView(.periodic(from: .now, by: 1)) { _ in recordingMap }
                // Anchor attribution above the compact controls while the map stays fixed.
                .safeAreaPadding(.bottom, mapAttributionInset)
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .topLeading) {
                    if !statsExpanded {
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
                }
                .accessibilityHidden(statsExpanded)
                .allowsHitTesting(!statsExpanded)
                .overlay {
                    liveStats
                        .padding(.horizontal, statsExpanded ? 0 : 16)
                        .padding(.bottom, statsExpanded ? 0 : 10)
                        .opacity(statsExpanded ? 1 : compactStatsOpacity)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(drawerExpanded && !statsExpanded)
                        .allowsHitTesting(statsExpanded || (!drawerExpanded && drawerDrag == 0))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            Color.clear
                                .frame(height: drawerHeaderHeight + drawerHeight)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .overlay(alignment: .bottom) {
                            recordingDrawer(maximumDetailHeight: maximumDrawerHeight, visibleDetailHeight: drawerHeight)
                                .offset(y: maximumDrawerHeight - drawerHeight)
                        }
                }
        }
    }

    private var activeSeconds: Double { canShowRecordingMap ? model.snapshot?.liveActiveSeconds ?? 0 : 0 }
    private var distanceMetres: Double { canShowRecordingMap ? latestMetrics?.summary.distanceMetres ?? 0 : 0 }
    private var distanceInKilometres: String {
        (distanceMetres / 1_000).formatted(.number.precision(.fractionLength(2)))
    }
    private var averagePace: Double? {
        canShowRecordingMap ? model.liveSummary?.secondsPerKilometre ?? latestMetrics?.summary.secondsPerKilometre : nil
    }
    private var isActivelyRecording: Bool { state == .recording && !backlog }

    private var liveStats: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Group {
                    if statsExpanded {
                        Text(RunFormatting.duration(activeSeconds))
                            .font(.title.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .accessibilityLabel("Active time, \(RunFormatting.duration(activeSeconds))")
                            .accessibilityIdentifier("record.duration")
                    } else {
                        Text(recordingPaused ? "Paused" : "Run")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .contentTransition(.identity)
                .frame(maxWidth: .infinity, minHeight: 48)
                .padding(.leading, 54)
                .contentShape(Rectangle())
                .simultaneousGesture(statsSwipe(expanding: false), isEnabled: statsExpanded)
                if statsExpanded {
                    Button {
                        setStatsExpanded(false)
                    } label: {
                        statsSizeIcon.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Minimize run stats")
                    .accessibilityIdentifier("record.stats.minimize")
                } else {
                    statsSizeIcon.accessibilityHidden(true)
                }
            }
            .padding(.horizontal, statsExpanded ? 10 : 0)
            .foregroundStyle(recordingPaused ? .black : .white)
            .background {
                if recordingPaused {
                    UnevenRoundedRectangle(topLeadingRadius: statsExpanded ? 0 : 18,
                                           topTrailingRadius: statsExpanded ? 0 : 18)
                        .fill(Color(red: 1, green: 0.78, blue: 0.16))
                }
            }
            if statsExpanded {
                expandedStats.transition(.opacity)
            } else {
                compactStats.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: statsExpanded ? .infinity : nil)
        .foregroundStyle(Color.white, Color.white.opacity(0.75))
        .background {
            RoundedRectangle(cornerRadius: statsExpanded ? 0 : 18)
                .fill(RunStyle.instrument)
                .ignoresSafeArea(edges: statsExpanded ? .top : [])
        }
        .overlay {
            if !statsExpanded {
                // Keep the compact metrics separate from the card's expand action for accessibility.
                Button {
                    setStatsExpanded(true)
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Expand run stats")
                .accessibilityIdentifier("record.stats.expand")
                .simultaneousGesture(statsSwipe(expanding: true))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if !statsExpanded { compactStatsHeight = height }
        }
    }

    private var statsSizeIcon: some View {
        Image(systemName: statsExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            .font(.body.weight(.semibold))
            .frame(width: 48, height: 48)
            .contentTransition(.identity)
    }

    private func setStatsExpanded(_ expanded: Bool) {
        if expanded { expandedStatsAtTop = true }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
            statsExpanded = expanded
        }
    }

    private func statsSwipe(expanding: Bool) -> some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .global)
            .onEnded { value in
                let travel = value.translation
                let vertical = expanding ? -travel.height : travel.height
                if vertical > 40 && vertical > abs(travel.width) {
                    setStatsExpanded(expanding)
                }
            }
    }

    private var compactStats: some View {
        compactStatsSurface
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
    }

    @ViewBuilder private var compactStatsSurface: some View {
        #if BETTER_RUN_RUNE
        if let runeStats, !dynamicTypeSize.isAccessibilitySize {
            compactStatsContent.hidden()
                .overlay {
                    GeometryReader { geometry in
                        runeStats(compactRecordStats(width: geometry.size.width))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityRepresentation { compactStatsContent }
        } else {
            compactStatsContent
        }
        #else
        compactStatsContent
        #endif
    }

    private var compactStatsContent: some View {
        RunMetricRow {
            RunMetric(title: "Active time", value: RunFormatting.duration(activeSeconds))
                .accessibilityIdentifier("record.duration")
            RunMetric(title: "Avg. pace", value: RunFormatting.pace(averagePace))
            RunMetric(title: "Distance", value: "\(distanceInKilometres) km")
        }
    }

    #if BETTER_RUN_RUNE
    private func compactRecordStats(width: CGFloat) -> RuneRecordStats {
        let activeTime = RunFormatting.duration(activeSeconds)
        let pace = RunFormatting.pace(averagePace)
        let distance = "\(distanceInKilometres) km"
        let labelFont = UIFont.preferredFont(forTextStyle: .caption1)
        let valueFont = UIFont.monospacedDigitSystemFont(ofSize: compactValueSize, weight: .semibold)
        let columnWidth = max(0, (width - 40) / 3)
        let sizes = [activeTime, pace, distance].map { value in
            let ideal = (value as NSString).size(withAttributes: [.font: valueFont]).width
            // Leave SwiftUI's trailing glyph clearance when fitting a value to one line.
            let scale = ideal > columnWidth ? max(0.65, (columnWidth - 3) / ideal) : 1
            return Double(compactValueSize * scale)
        }
        return RuneRecordStats(activeTime: activeTime, pace: pace, distance: distance,
                               labelSize: Double(labelFont.pointSize), valueSize: Double(compactValueSize),
                               valueSizes: sizes, labelLineHeight: Double(labelFont.lineHeight),
                               valueLineHeight: Double(valueFont.lineHeight))
    }
    #endif

    private var expandedStats: some View {
        let splits = canShowRecordingMap ? latestMetrics?.splits ?? [] : []
        let currentSplit = splits.last.flatMap { $0.kind == .kilometre ? nil : $0 }
        let pace = isActivelyRecording ? currentSplit?.secondsPerKilometre : averagePace
        return GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 0)
                    largeMetric(isActivelyRecording ? "Split avg. pace (/km)" : "Avg. pace (/km)",
                                value: pace.map { RunFormatting.pace($0, includeUnit: false) } ?? "–:––",
                                size: 86)
                    Spacer(minLength: 0)
                    largeMetric("Distance (km)", value: distanceInKilometres, size: 112)
                        .accessibilityIdentifier("record.stats.distance")
                    Spacer(minLength: 0)
                    recentSplits(splits.filter { $0.kind != .timeOnly }.suffix(3))
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { scroll in
                scroll.contentOffset.y + scroll.contentInsets.top <= 1
            } action: { _, atTop in
                expandedStatsAtTop = atTop
            }
            .simultaneousGesture(statsSwipe(expanding: false), isEnabled: expandedStatsAtTop)
        }
    }

    private func largeMetric(_ title: String, value: String, size: CGFloat) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.45)
            Text(title).font(.headline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func recentSplits(_ splits: ArraySlice<RunSplit>) -> some View {
        #if BETTER_RUN_RUNE
        if let runeSplits, dynamicTypeSize == .large {
            let stats = splits.map { split in
                RuneSplit(ordinal: split.ordinal, pace: split.secondsPerKilometre.map { RunFormatting.pace($0) } ?? "–:––",
                          progress: min(1, split.distanceMetres / 1_000), partial: split.kind == .partial)
            }
            let content = recentSplitsContent(splits)
            content.hidden()
                .overlay { runeSplits(stats).allowsHitTesting(false).accessibilityHidden(true) }
                .accessibilityRepresentation { content }
        } else {
            recentSplitsContent(splits)
        }
        #else
        recentSplitsContent(splits)
        #endif
    }

    private func recentSplitsContent(_ splits: ArraySlice<RunSplit>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Splits").font(.headline).accessibilityAddTraits(.isHeader)
            if splits.isEmpty {
                Text("Splits appear as you cover distance.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                RunMetricRow {
                    ForEach(splits, id: \.ordinal) { split in
                        VStack(alignment: .leading, spacing: 6) {
                            RunMetric(title: "Kilometre \(split.ordinal)",
                                      value: split.secondsPerKilometre.map { RunFormatting.pace($0) } ?? "–:––")
                            ProgressView(value: min(1, split.distanceMetres / 1_000))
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

    private func recordingDrawer(maximumDetailHeight: CGFloat, visibleDetailHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                Button {
                    setDrawerExpanded(!drawerExpanded)
                } label: {
                    Color.clear
                        .frame(height: 44)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(drawerExpanded ? "Collapse recording controls" : "Expand recording controls")
                .accessibilityIdentifier("record.drawer")
                VStack(spacing: 12) { controls }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(drawerSwipe)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                drawerHeaderHeight = height
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Sensors").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        VStack(alignment: .leading, spacing: 12) {
                            gpsSensorStatus(at: context.date)
                            if showsPreparation {
                                beltStatus
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label("Heart rate", systemImage: "heart").font(.headline)
                                    Text(model.snapshot?.run?.heartRate.source?.name ?? "GPS only")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                    if model.snapshot?.run?.heartRate.source != nil {
                                        RunMetric(title: "Current reading", value: liveHeartRate)
                                    }
                                }
                                .runCard()
                            }
                        }
                    }
                    if let problem = model.capture.heartRateSnapshot.problem { notice(RecordingMessage.heartRate(problem), color: .orange) }
                    if backlog { Text(stateExplanation).font(.footnote).foregroundStyle(.orange) }
                    if hasNotices { notices }
                    diagnosticsLink
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top <= 1
            } action: { _, atTop in
                drawerDetailsAtTop = atTop
            }
            .simultaneousGesture(drawerSwipe, isEnabled: drawerExpanded && drawerDetailsAtTop)
            .frame(height: maximumDetailHeight)
            .mask(alignment: .top) { Rectangle().frame(height: visibleDetailHeight) }
            .accessibilityHidden(!drawerExpanded)
            .allowsHitTesting(drawerExpanded)
            .environment(\.colorScheme, .dark)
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
                .background(statsExpanded ? RunStyle.instrument : .clear)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var drawerSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($drawerDragActive) { _, active, _ in
                active = true
            }
            .onChanged { value in
                drawerDrag = drawerSwipeTravel(value.translation)
            }
            .onEnded { value in
                let travel = abs(drawerSwipeTravel(value.translation))
                let projectedTravel = abs(drawerSwipeTravel(value.predictedEndTranslation))
                let crossesThreshold = travel >= 36 || (travel >= 12 && projectedTravel >= 48)
                setDrawerExpanded(crossesThreshold ? !drawerExpanded : drawerExpanded)
            }
    }

    private func drawerSwipeTravel(_ travel: CGSize) -> CGFloat {
        guard abs(travel.height) > abs(travel.width) else { return 0 }
        return drawerExpanded ? max(0, travel.height) : min(0, travel.height)
    }

    private func setDrawerExpanded(_ expanded: Bool) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
            drawerExpanded = expanded
            drawerDrag = 0
        }
    }

    private var diagnosticsLink: some View {
        NavigationLink {
            DiagnosticsView(model: model).toolbarVisibility(.visible, for: .navigationBar)
        } label: {
            Label("Recording diagnostics", systemImage: "info.circle")
        }
        .accessibilityIdentifier("diagnostics.open")
    }

    private var gpsReadinessText: String {
        if model.capture.usableFix { return "GPS ready" }
        return model.capture.needsLocationSettings ? "Precise GPS needed" : "Waiting for GPS"
    }

    private var liveHeartRate: String {
        if let bpm = freshBPM { return RunFormatting.bpm(bpm) }
        guard model.snapshot?.run?.heartRate.source != nil else { return "GPS only" }
        return model.capture.heartRateSnapshot.phase == .listening ? "No reading" : "Signal lost"
    }

    @ViewBuilder private var notices: some View {
        if let issue = model.issue { notice(issue, color: .red) }
        if let issue = model.snapshot?.issue { notice(RecordingMessage.unsaved(issue), color: .red) }
        if let failure = model.capture.locationFailure { notice(RecordingMessage.location(failure), color: .orange) }
        if let issue = model.resultsIssue {
            VStack(alignment: .leading, spacing: 12) {
                notice(issue, color: .orange)
                Button("Retry results") { model.retryResults() }
                    .buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    private var interruptedRecording: some View {
        VStack(alignment: .leading, spacing: 24) {
            stateLabel
            VStack(spacing: 8) {
                RunEyebrow(title: "Active time")
                Text(RunFormatting.duration(model.snapshot?.liveActiveSeconds ?? 0))
                    .font(.system(size: timerSize, weight: .bold, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                    .accessibilityIdentifier("record.duration")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            RunMetricRow {
                RunMetric(title: "Distance", value: RunFormatting.distance(model.liveSummary?.distanceMetres ?? model.committedDistanceMetres))
                RunMetric(title: "Average pace", value: RunFormatting.pace(model.liveSummary?.secondsPerKilometre))
            }
            .runCard()
            Divider()
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                RunMetricRow {
                    RunMetric(title: "Heart rate now", value: liveHeartRate)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Heart-rate source").font(.caption).foregroundStyle(.secondary)
                        Text(model.snapshot?.run?.heartRate.source?.name ?? "GPS only")
                            .font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(stateExplanation).font(.subheadline).foregroundStyle(backlog || state == .interrupted ? .orange : .secondary)
            if let run = model.snapshot?.run, let metrics = model.currentMetrics, RunRevision(run).matches(metrics.source) {
                ForEach([RunMetricsIssue.invalidTiming, .ambiguousClock].filter { metrics.issues.contains($0) }, id: \.self) { issue in
                    Text(RunFormatting.issue(issue)).font(.caption).foregroundStyle(.orange)
                }
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                LabeledContent("GPS feed", value: RunFormatting.gpsStatus(model.snapshot?.lastGPS, at: context.date))
                    .font(.subheadline)
                    .padding(.vertical, 14)
                    .accessibilityIdentifier("record.gps")
            }
            if state == .interrupted || (state == .paused && backlog) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if !model.capture.usableFix { gpsReadiness.buttonStyle(.bordered) }
                }
            }
            Text("Distance updates as data is saved locally. Missing sensor coverage stays a gap.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var recordingMap: some View {
        let location = model.capture.usableFix ? model.capture.latestFix?.coordinate : nil
        let route = canShowRecordingMap ? latestMetrics?.routeSegments ?? [] : []
        return RunRouteMap(segments: route, location: location, presentation: .recording, showsControls: !statsExpanded)
            .overlay(alignment: .top) {
                if route.isEmpty && location == nil {
                    Text(gpsReadinessText)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 22)
                        .allowsHitTesting(false)
                }
            }
    }

    private var saving: some View {
        VStack(alignment: .leading, spacing: 24) {
            stateLabel
            if model.snapshot?.issue == nil { ProgressView().controlSize(.large).padding(.top, 40) }
            Text(model.snapshot?.issue == nil ? "Saving your run." : "Your run hasn't\nfinished saving.")
                .font(.largeTitle.bold())
            Text(stateExplanation).font(.subheadline).foregroundStyle(.secondary)
            savedMetrics
            Text("The recording stays on this iPhone until the server confirms the save.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var savedMetrics: some View {
        RunMetricRow {
            RunMetric(title: "Distance", value: RunFormatting.distance(model.liveSummary?.distanceMetres ?? model.committedDistanceMetres))
            RunMetric(title: "Active time", value: RunFormatting.duration(model.snapshot?.liveActiveSeconds ?? 0))
                .accessibilityIdentifier("record.duration")
            RunMetric(title: "Average pace", value: RunFormatting.pace(model.liveSummary?.secondsPerKilometre))
        }
        .padding(.vertical, 16)
    }

    private var stateLabel: some View {
        Label(stateTitle, systemImage: stateSymbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(backlog || state == .interrupted ? .orange : RunStyle.accent)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RunStyle.wash, in: Capsule())
            .accessibilityIdentifier("record.state")
            .accessibilityValue(showsPreparation ? "ready" : state?.rawValue ?? "ready")
    }

    @ViewBuilder private var controls: some View {
        if showsRecordingCanvas {
            RunMetricRow {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    primaryRecordingButton
                }
                if canShowRecordingMap {
                    finishButton.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: canShowRecordingMap)
        }
        if state == .interrupted && !model.legacyHeartRate { resumeButton }
        if state == .interrupted && model.legacyHeartRate {
            Text("This run used legacy HealthKit heart rate. Save its recorded portion, then start a new Bluetooth recording.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if state == .interrupted { finishButton }
        if model.snapshot?.issue != nil || state == .saving || (state == .finishing && !model.busy) || backlog {
            Button { model.retry() } label: { Label("Retry local save and retained data", systemImage: "arrow.clockwise").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("record.retry").disabled(unavailable)
        }
        if state == .interrupted {
            Button("Discard interrupted recording", role: .destructive) { confirmDiscard = true }
                .frame(minHeight: 44).disabled(unavailable)
        }
        if model.busy && !showsRecordingCanvas { ProgressView("Working on the recording…").font(.caption) }
    }

    private var primaryRecordingButton: some View {
        let starting = !canShowRecordingMap
        let title = if starting {
            model.capture.heartRateSnapshot.source == nil ? "Start without heart rate" : "Start"
        } else {
            recordingPaused ? "Resume" : "Pause"
        }
        return Button {
            if starting {
                if model.capture.heartRateSnapshot.source == nil {
                    model.startGPS()
                } else if model.capture.selectedSourceIsFresh {
                    model.startSelected()
                } else {
                    confirmStartWithoutBelt = true
                }
            } else if recordingPaused {
                model.action(RecordingMessage.resume) { try await $0.resume() }
            } else {
                model.action(RecordingMessage.pause) { try await $0.pause() }
            }
        } label: {
            HStack(spacing: 7) {
                if !starting {
                    Image(systemName: recordingPaused ? "play.fill" : "pause.fill")
                        .transition(.identity)
                }
                Text(title)
            }
            .contentTransition(.identity)
        }
        .buttonStyle(RecordActionStyle(onInstrument: true, minimumHeight: 64))
        .accessibilityIdentifier(starting ? "record.start" : recordingPaused ? "record.resume" : "record.pause")
        .disabled(unavailable || state == .starting || state == .finishing
                  || ((starting || needsGPSForResume) && !model.capture.usableFix)
                  || (state == .reviewing && model.legacyHeartRate)
                  || (recordingPaused && backlog && model.snapshot?.issue != nil))
    }

    private var resumeButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Button(state == .interrupted ? "Resume interrupted run" : "Resume", systemImage: "play.fill") {
                model.action(RecordingMessage.resume) { try await $0.resume() }
            }
            .buttonStyle(RecordActionStyle(onInstrument: canShowRecordingMap,
                                           minimumHeight: canShowRecordingMap ? 62 : 52))
            .accessibilityIdentifier("record.resume")
            .disabled(unavailable || (backlog && model.snapshot?.issue != nil) || ((state == .interrupted || backlog) && !model.capture.usableFix))
        }
    }

    private var finishButton: some View {
        Button(state == .interrupted ? "Review recorded portion" : "Finish", systemImage: "flag.checkered") {
            if state == .reviewing {
                reviewPresented = true
            } else {
                model.action(RecordingMessage.finish) { try await $0.prepareReview() }
            }
        }
        .buttonStyle(RecordActionStyle(primary: model.legacyHeartRate, onInstrument: canShowRecordingMap,
                                       minimumHeight: canShowRecordingMap ? 64 : 52))
        .accessibilityIdentifier("record.finish")
        .disabled(unavailable || state == .finishing)
    }

    private var gpsReadiness: some View {
        Button {
            if model.capture.needsLocationSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            } else {
                findGPS()
            }
        } label: {
            if checkingGPS {
                Label("Looking for GPS…", systemImage: "location.circle")
            } else {
                Label(model.capture.needsLocationSettings ? "Open Location Settings" : "Retry GPS",
                      systemImage: model.capture.needsLocationSettings ? "gearshape" : "location")
            }
        }
        .accessibilityIdentifier("record.checkGPS")
        .accessibilityValue(model.capture.usableFix ? "Ready" : model.capture.locationStatus)
        .disabled(unavailable || checkingGPS)
    }

    private func findGPS() {
        gpsCheckStartedAt = .now
        model.capture.prepareLocation()
    }

    private func gpsSensorStatus(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("GPS", systemImage: "location").font(.headline)
            if showsPreparation {
                Text(gpsReadinessText)
                if !model.capture.usableFix {
                    Text(model.capture.locationStatus).font(.subheadline).foregroundStyle(.secondary)
                    if !checkingGPS { gpsReadiness.buttonStyle(.bordered) }
                }
            } else {
                Text(RunFormatting.gpsStatus(model.snapshot?.lastGPS, at: date))
                if needsGPSForResume && !model.capture.usableFix {
                    gpsReadiness.buttonStyle(.bordered)
                }
            }
            if let fix = model.capture.latestFix, fix.horizontalAccuracy >= 0,
               abs(fix.timestamp.timeIntervalSince(date)) <= 10 {
                LabeledContent("Horizontal accuracy", value: RunFormatting.elevation(fix.horizontalAccuracy))
                    .font(.subheadline)
            }
        }
        .runCard()
    }

    private var beltStatus: some View {
        let snapshot = model.capture.heartRateSnapshot
        return VStack(alignment: .leading, spacing: 16) {
            if let source = snapshot.source {
                VStack(alignment: .leading, spacing: 12) {
                    Label(source.name, systemImage: "heart.text.square")
                        .font(.title2.bold())
                    if let bpm = freshBPM {
                        RunMetric(title: "Live preview", value: RunFormatting.bpm(bpm))
                        Label("Belt ready", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(RunStyle.accent)
                    } else {
                        Text(snapshot.phase == .listening ? "Waiting for a heart-rate reading" : snapshot.phase.rawValue)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .runCard()
                findBelts(title: "Choose a different belt")
                Button("Forget belt") {
                    model.action(RecordingMessage.belt) { _ in try model.capture.forgetHeartRateBelt() }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(unavailable)
            } else if snapshot.phase == .browsing {
                if snapshot.candidates.isEmpty {
                    ProgressView("Looking for nearby belts…")
                    Text("Wear your belt and switch it to open connection mode.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Nearby belts").font(.headline).accessibilityAddTraits(.isHeader)
                }
                ForEach(snapshot.candidates) { candidate in
                    Button {
                        model.action(RecordingMessage.belt) { _ in try model.capture.previewHeartRate(candidate.source) }
                    } label: {
                        HStack(spacing: 12) {
                            Label(candidate.source.name, systemImage: "heart")
                                .font(.headline)
                            Spacer(minLength: 0)
                            if snapshot.candidates.filter({ $0.source.name == candidate.source.name }).count > 1 {
                                Text(candidate.source.id.suffix(8)).font(.caption).foregroundStyle(.secondary)
                            }
                            Text("Connect")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(RunStyle.accent)
                        }
                        .frame(minHeight: 44)
                        .runCard()
                    }
                    .buttonStyle(.plain)
                    .disabled(unavailable)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Heart-rate belt", systemImage: "heart").font(.headline)
                    Text("Wear your belt in open connection mode.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if snapshot.phase == .waiting {
                        ProgressView("Waiting for Bluetooth…")
                    } else {
                        findBelts(title: "Find heart-rate belts")
                    }
                }
                .runCard()
            }
        }
    }

    private func findBelts(title: String) -> some View {
        Button(title) {
            model.action(RecordingMessage.belt) { _ in model.capture.prepareLocation(); try model.capture.browseHeartRate() }
        }
        .buttonStyle(RecordActionStyle())
        .disabled(unavailable)
    }

    private var freshBPM: Double? {
        guard let reading = model.capture.heartRateSnapshot.latest, reading.isFresh(at: model.capture.clock.now()) else { return nil }
        if !model.ready {
            guard model.snapshot?.run?.heartRate.source?.id == reading.source.id else { return nil }
        }
        return reading.bpm
    }
    private var stateTitle: String {
        if backlog { return "Capture stopped" }
        switch state {
        case nil, .saved, .discarded: return "Ready to record"
        case .starting: return "Starting recording"
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .saving: return model.snapshot?.issue == nil ? "Saving locally" : "Save needs attention"
        case .finishing: return model.snapshot?.issue == nil ? "Finishing" : "Finish needs attention"
        case .reviewing: return "Review run"
        case .interrupted: return "Recording interrupted"
        }
    }
    private var stateSymbol: String {
        if backlog || state == .interrupted { return "exclamationmark.circle" }
        switch state {
        case .recording: return "record.circle.fill"
        case .paused: return "pause.circle.fill"
        case .saving, .starting, .finishing: return "hourglass"
        default: return "figure.run"
        }
    }
    private var stateExplanation: String {
        if backlog {
            return state == .recording
                ? "GPS and heart-rate capture stopped to protect retained data. The timer continues until you press Pause. Pause, retry local save, then resume."
                : "Capture stopped to protect retained data. Retry local save before resuming."
        }
        switch state {
        case nil, .discarded: return "Record even while offline. Choose GPS only or your selected heart-rate belt."
        case .starting: return "Wait for Recording and an increasing active timer before beginning."
        case .recording: return "Your run is recording locally."
        case .paused: return "Active time is paused. Raw GPS and heart-rate capture continue."
        case .saving: return "The run is not saved yet. Retry local save if this does not complete."
        case .saved: return "Ready to record."
        case .finishing: return "Preparing your run for review."
        case .reviewing: return "Review your run before saving."
        case .interrupted: return "Capture is stopped at the last durable checkpoint. Resume or review the recorded portion. Missing time stays a gap."
        }
    }
    private func notice(_ text: String, color: Color) -> some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.subheadline).foregroundStyle(color)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RunStyle.wash, in: RoundedRectangle(cornerRadius: 10))
    }
}
