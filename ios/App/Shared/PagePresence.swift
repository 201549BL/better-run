import SwiftUI

extension View {
    /// Tells when this page starts to come on screen, and when it has left. The card in front of it moves with it as it
    /// leaves, also under a finger that swipes the page back.
    ///
    /// The card has to stay until then. iOS drops a swipe if a sheet closes under it.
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
            let change = change
            // The card is in a layer of its own, in front of the whole app.
            guard let transitionCoordinator, let card = view.window?.rootViewController?.presentedViewController?.presentationController?.containerView else {
                change?(false)
                return
            }
            transitionCoordinator.animateAlongsideTransition(in: card) { _ in
                card.transform = CGAffineTransform(translationX: card.bounds.width, y: 0)
            } completion: { transition in
                if transition.isCancelled {
                    card.transform = .identity
                } else {
                    // The card is out of sight, so nobody should have to wait for it to close.
                    withTransaction(\.disablesAnimations, true) { change?(false) }
                }
            }
        }
    }
}
