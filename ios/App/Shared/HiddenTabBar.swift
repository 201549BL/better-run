import SwiftUI

extension View {
    /// Hides the tab bar while this page is on screen.
    ///
    /// SwiftUI's `toolbarVisibility` loses the change when a card comes or goes at the same moment. The bar then shines
    /// through the glass, or it never comes back.
    func hidesTabBar() -> some View {
        background { TabBarHider().accessibilityHidden(true) }
    }
}

private struct TabBarHider: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        /// Kept, because a page that is leaving no longer knows its tabs.
        private weak var tabs: UITabBarController?

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            tabs = tabBarController
            tabs?.setTabBarHidden(true, animated: false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            tabs?.setTabBarHidden(false, animated: false)
        }
    }
}
