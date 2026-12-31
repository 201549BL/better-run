import SwiftUI

extension View {
    /// Tells when this page starts to come on screen, and when it starts to leave. A page that a finger swipes back
    /// leaves once the finger lets go of it, if it doesn't return.
    ///
    /// SwiftUI's `onDisappear` waits until the page has gone.
    func onPagePresence(_ change: @escaping (_ isOnScreen: Bool) -> Void) -> some View {
        background { PagePresence(change: change).accessibilityHidden(true) }
    }
}

private struct PagePresence: UIViewControllerRepresentable {
    let change: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.change = change }

    final class Controller: UIViewController {
        var change: ((Bool) -> Void)?

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            change?(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let transitionCoordinator, transitionCoordinator.isInteractive else {
                change?(false)
                return
            }
            // A sheet that closes under a swipe holds the page still, and iOS then drops the swipe.
            transitionCoordinator.notifyWhenInteractionChanges { [weak self] swipe in
                if !swipe.isCancelled { self?.change?(false) }
            }
        }
    }
}
