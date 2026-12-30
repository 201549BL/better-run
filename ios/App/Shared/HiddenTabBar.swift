import SwiftUI

extension View {
    /// Hides the tab bar while this page is on screen.
    ///
    /// SwiftUI's `toolbarVisibility` loses the change when a card comes or goes at the same moment. The bar then shines
    /// through the glass, or it never comes back.
    func hidesTabBar(_ hides: Bool = true) -> some View {
        background { TabBarHider(hides: hides).accessibilityHidden(true) }
    }
}

private struct TabBarHider: UIViewControllerRepresentable {
    let hides: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.hides = hides }

    final class Controller: UIViewController {
        var hides = true { didSet { if hides != oldValue, isOnScreen { update() } } }
        private var isOnScreen = false
        /// Kept, because a page that is leaving no longer knows its tabs.
        private weak var tabs: UITabBarController?

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            isOnScreen = true
            tabs = tabBarController
            update()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isOnScreen = false
            update()
        }

        private func update() { tabs?.setTabBarHidden(hides && isOnScreen, animated: false) }
    }
}
