import SwiftUI

/// A big button on a glass card, easy to hit while running.
struct GlassButton: View {
    let title: String
    var icon: String?
    var isMain = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).contentTransition(.symbolEffect(.replace)) }
                Text(title).contentTransition(.identity).multilineTextAlignment(.center)
            }
            .font(.title3.weight(.semibold))
            .lineLimit(2).minimumScaleFactor(0.7)
            .foregroundStyle(isMain && isEnabled ? Color.white : isEnabled ? .primary : .secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: Self.height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(isMain && isEnabled ? RunStyle.action : Color(.systemBackground).opacity(0.65)).interactive(), in: .capsule)
    }

    static let height: CGFloat = 64
}

/// A button beside a big one that needs no words.
struct RoundGlassButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: icon, action: action)
            .labelStyle(.iconOnly).font(.title2.weight(.semibold))
            .frame(width: GlassButton.height, height: GlassButton.height)
            .contentShape(Circle())
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(RunStyle.raised).interactive(), in: .circle)
    }
}

/// Big buttons side by side, or below each other at the largest text sizes.
struct GlassButtonRow<Buttons: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ViewBuilder let buttons: Buttons

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        GlassEffectContainer(spacing: 12) { layout { buttons } }
            .padding(.horizontal, 24)
    }
}
