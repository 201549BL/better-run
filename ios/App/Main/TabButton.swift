import SwiftUI

extension View {
    /// Goes on the first tab. Tapping the tab at `index` runs `action`, and the selected tab stays selected.
    ///
    /// SwiftUI can also refuse a tab, but it shows that tab's empty page for a moment first.
    func tabActsAsButton(_ index: Int, action: @escaping () -> Void) -> some View {
        background { TabButton(index: index, action: action).accessibilityHidden(true) }
    }
}

private struct TabButton: UIViewControllerRepresentable {
    let index: Int
    let action: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        (controller.taps.index, controller.taps.action) = (index, action)
    }

    final class Controller: UIViewController {
        let taps = Taps()

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            guard let tabs = tabBarController, tabs.delegate !== taps else { return }
            taps.original = tabs.delegate
            tabs.delegate = taps
        }
    }

    /// Passes everything but that one tap on to SwiftUI.
    final class Taps: NSObject, UITabBarControllerDelegate {
        var index = 0
        var action: () -> Void = {}
        weak var original: UITabBarControllerDelegate?

        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || original?.responds(to: selector) == true }
        override func forwardingTarget(for selector: Selector!) -> Any? { original }

        // iOS asks one of these two, depending on how SwiftUI made the tabs.
        func tabBarController(_ tabs: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            if tabs.tabs.firstIndex(of: tab) == index { action(); return false }
            return original?.tabBarController?(tabs, shouldSelectTab: tab) ?? true
        }

        func tabBarController(_ tabs: UITabBarController, shouldSelect page: UIViewController) -> Bool {
            if tabs.viewControllers?.firstIndex(of: page) == index { action(); return false }
            return original?.tabBarController?(tabs, shouldSelect: page) ?? true
        }
    }
}
