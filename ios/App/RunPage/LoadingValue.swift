import SwiftUI

/// How long a run's track has been loading. Fast loads finish in `opening`, before any placeholder shows.
enum RunLoadStage { case opening, waiting, slow, done }

private struct Pulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .phaseAnimator(reduceMotion ? [1] : [1, 0.45]) { bar, opacity in
                bar.opacity(opacity)
            } animation: { _ in .easeInOut(duration: 0.8) }
            .accessibilityHidden(true)
    }
}

/// A gently pulsing bar the size of the text it stands in for.
struct LoadingValue: View {
    let text: String

    var body: some View { Text(text).redacted(reason: .placeholder).modifier(Pulse()) }
}

struct LoadingChart: View {
    var body: some View { RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)).modifier(Pulse()) }
}
