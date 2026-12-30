import SwiftUI

enum RunStyle {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.55, blue: 0.72, alpha: 1)
            : UIColor(red: 0.72, green: 0.13, blue: 0.37, alpha: 1)
    })
    static let action = Color(red: 0.72, green: 0.13, blue: 0.37)
    /// Elevation, both in its own chart and behind the others.
    static let terrain = Color(.systemGray)
    /// A part of a line that a finger hasn't reached, or that has no reading.
    static let unreached = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGray : .systemGray2 })
    /// Keeps the route apart from the map's own colours.
    static let routeEdge = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0, alpha: 0.7) : .white })
    /// A shape that shows against a glass card without any words on it.
    static let raised = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.2) : .systemGray4.withAlphaComponent(0.6) })
    static let pause = Color(red: 1, green: 0.78, blue: 0.16)
    /// System orange is too light to read on light glass.
    static let warning = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.68, green: 0.27, blue: 0, alpha: 1) })
    static let failure = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.5, blue: 0.47, alpha: 1) : UIColor(red: 0.75, green: 0.09, blue: 0.09, alpha: 1) })
    static let background = Color(.systemBackground)
    static let surface = Color(.secondarySystemGroupedBackground)
    static let wash = Color(.secondarySystemBackground)
    static let instrument = Color(red: 0.075, green: 0.113, blue: 0.122)
    static let routeSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.11, green: 0.16, blue: 0.17, alpha: 1)
            : UIColor(red: 0.93, green: 0.95, blue: 0.93, alpha: 1)
    })
}

struct RecordActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var primary = true
    var onInstrument = false
    var minimumHeight: CGFloat = 52

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: minimumHeight)
            .foregroundStyle(onInstrument
                             ? Color.white.opacity(isEnabled ? 1 : 0.6)
                             : isEnabled ? (primary ? Color.white : RunStyle.accent) : Color.secondary)
            .background(isEnabled && primary ? RunStyle.action
                        : onInstrument ? Color.white.opacity(0.12) : RunStyle.wash,
                        in: RoundedRectangle(cornerRadius: 16))
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

struct RunEyebrow: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.caption2.weight(.bold))
            .tracking(1.5)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

struct RunMetric: View {
    let title: String
    let value: String
    @ScaledMetric(relativeTo: .title2) private var valueSize = 25

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: valueSize, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct RunMetricRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        layout { content }
    }
}

private struct RunCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RunStyle.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
            }
    }
}

extension View {
    func runCard() -> some View { modifier(RunCard()) }
}
