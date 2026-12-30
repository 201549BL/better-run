import SwiftUI

/// What stands on a card that is exactly as tall as it needs to be, with its buttons at the foot.
/// It scrolls if the screen can't give it that much.
struct FittedCard<Content: View, Buttons: View>: View {
    /// The height it asks for.
    @Binding var height: CGFloat
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons
    @State private var contentHeight: CGFloat = 0
    @State private var buttonsHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 24).padding(.top, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            buttons.padding(.top, 14).padding(.bottom, 24)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonsHeight = $0 }
        }
        .ignoresSafeArea(edges: .bottom)
        .onChange(of: [contentHeight, buttonsHeight], initial: true) {
            if contentHeight > 0, buttonsHeight > 0 { height = (contentHeight + buttonsHeight).rounded(.up) }
        }
    }
}
