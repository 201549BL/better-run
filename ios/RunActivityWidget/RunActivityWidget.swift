import ActivityKit
import SwiftUI
import WidgetKit

@main
struct RunActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        RunActivityWidget()
    }
}

private struct RunActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunActivityAttributes.self) { context in
            let status = RunActivityStatus(state: context.state, isStale: context.isStale)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    RunActivityLabel(status: status)
                    Spacer()
                    if status != .running {
                        Text(status.label).font(.subheadline.weight(.semibold))
                    }
                }
                RunActivityMetrics(state: context.state, status: status)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.075, green: 0.113, blue: 0.122))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let status = RunActivityStatus(state: context.state, isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    RunActivityLabel(status: status)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if status != .running {
                        Text(status.label).font(.subheadline.weight(.semibold))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    RunActivityMetrics(state: context.state, status: status).padding(.top, 8)
                }
            } compactLeading: {
                RunActivitySymbol(status: status)
            } compactTrailing: {
                RunActivityElapsed(state: context.state, status: status)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 50, alignment: .trailing)
                    .multilineTextAlignment(.trailing)
            } minimal: {
                RunActivitySymbol(status: status)
            }
            .keylineTint(runActivityAccent)
        }
    }
}

private let runActivityAccent = Color(red: 1, green: 0.55, blue: 0.72)

private enum RunActivityStatus {
    case running, paused, stale

    init(state: RunActivityAttributes.ContentState, isStale: Bool) {
        if isStale { self = .stale }
        else { self = state.runningSince == nil ? .paused : .running }
    }

    var label: LocalizedStringKey {
        switch self {
        case .running: "Run in progress"
        case .paused: "Paused"
        case .stale: "Updates paused"
        }
    }

    var symbol: String {
        switch self {
        case .running: "figure.run"
        case .paused: "pause.fill"
        case .stale: "exclamationmark.circle"
        }
    }
}

private struct RunActivitySymbol: View {
    let status: RunActivityStatus

    var body: some View {
        Image(systemName: status.symbol)
            .foregroundStyle(runActivityAccent)
            .accessibilityLabel(status.label)
    }
}

private struct RunActivityLabel: View {
    let status: RunActivityStatus

    var body: some View {
        HStack(spacing: 6) {
            RunActivitySymbol(status: status).accessibilityHidden(true)
            Text("Better Run")
        }
        .font(.subheadline.weight(.semibold))
    }
}

private struct RunActivityMetrics: View {
    let state: RunActivityAttributes.ContentState
    let status: RunActivityStatus

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RunActivityMetric(title: "Active time") { RunActivityElapsed(state: state, status: status) }
            RunActivityMetric(title: "Distance") {
                if let distance = state.distanceMetres {
                    Text("\(distance / 1_000, format: .number.precision(.fractionLength(2))) km")
                } else {
                    Text("—").accessibilityLabel("Unavailable")
                }
            }
            if let pace = state.secondsPerKilometre {
                RunActivityMetric(title: "Avg. pace") {
                    Text("\(Duration.seconds(pace.rounded()).formatted(.time(pattern: .minuteSecond))) /km")
                }
            }
        }
    }
}

private struct RunActivityMetric<Value: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let value: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).opacity(0.75)
            value
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct RunActivityElapsed: View {
    let state: RunActivityAttributes.ContentState
    let status: RunActivityStatus

    var body: some View {
        Group {
            if status == .running, let measuredAt = state.runningSince {
                let start = measuredAt.addingTimeInterval(-state.activeSeconds)
                Text(timerInterval: start ... .distantFuture, countsDown: false)
            } else {
                Text(Duration.seconds(state.activeSeconds.rounded(.down)),
                     format: .time(pattern: state.activeSeconds < 3_600 ? .minuteSecond : .hourMinuteSecond))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }
}
