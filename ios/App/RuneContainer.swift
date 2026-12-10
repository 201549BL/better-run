#if BETTER_RUN_RUNE
import SwiftUI
import UIKit

@MainActor
struct RuneContainer: View {
    let host: RuneViewHost
    let snapshot: Data
    @State private var slot = RuneViewSlot()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        RuneMount(slot: slot, host: host, snapshot: snapshot, visible: scenePhase != .background)
            .onAppear { host.activate(slot) }
            .onDisappear { host.deactivate(slot) }
    }
}

@MainActor
private final class RuneViewSlot {
    weak var host: RuneViewHost?
    weak var view: UIView?
    var snapshot = Data()
    var visible = true
}

@MainActor
private struct RuneMount: UIViewRepresentable {
    let slot: RuneViewSlot
    let host: RuneViewHost
    let snapshot: Data
    let visible: Bool

    func makeCoordinator() -> RuneViewSlot { slot }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.clipsToBounds = true
        context.coordinator.host = host
        context.coordinator.view = view
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let slot = context.coordinator
        slot.snapshot = snapshot
        slot.visible = visible
        host.refresh(slot)
    }

    static func dismantleUIView(_ view: UIView, coordinator: RuneViewSlot) {
        coordinator.host?.detach(from: view)
        if coordinator.view === view { coordinator.view = nil }
    }
}

@MainActor
final class RuneViewHost {
    private weak var activeSlot: RuneViewSlot?
    private var runeView: UIView?
    private var snapshot: Data?
    private var rendering = false

    // SwiftUI retains inactive tab views. Their updates cannot take the shared runtime.
    fileprivate func activate(_ slot: RuneViewSlot) {
        activeSlot = slot
        refresh(slot)
    }

    fileprivate func deactivate(_ slot: RuneViewSlot) {
        guard activeSlot === slot else { return }
        activeSlot = nil
        if let container = runeView?.superview { detach(from: container) }
    }

    fileprivate func refresh(_ slot: RuneViewSlot) {
        guard activeSlot === slot, let container = slot.view else { return }
        publish(slot.snapshot)

        guard let view = runeView ?? createRuneView() else {
            if container.subviews.isEmpty {
                let message = UILabel()
                message.text = "Unable to open Better Run"
                message.textColor = .label
                message.textAlignment = .center
                add(message, to: container)
            }
            return
        }
        runeView = view
        let moved = view.superview !== container
        if moved { add(view, to: container) }
        setRendering(slot.visible)
        if moved && slot.visible { rune_ios_view_wake(Unmanaged.passUnretained(view).toOpaque()) }
    }

    fileprivate func detach(from container: UIView) {
        guard runeView?.superview === container else { return }
        setRendering(false)
        runeView?.removeFromSuperview()
    }

    private func createRuneView() -> UIView? {
        guard let pointer = better_run_rune_create_view() else { return nil }
        rendering = true
        return Unmanaged<UIView>.fromOpaque(pointer).takeRetainedValue()
    }

    private func add(_ view: UIView, to slot: UIView) {
        view.frame = slot.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        slot.addSubview(view)
    }

    private func publish(_ snapshot: Data) {
        guard snapshot != self.snapshot else { return }
        self.snapshot = snapshot
        snapshot.withUnsafeBytes { bytes in
            let payload = bytes.bindMemory(to: UInt8.self)
            better_run_rune_set_snapshot(payload.baseAddress, payload.count)
        }
        if rendering, let runeView { rune_ios_view_wake(Unmanaged.passUnretained(runeView).toOpaque()) }
    }

    private func setRendering(_ rendering: Bool) {
        guard let runeView, self.rendering != rendering else { return }
        self.rendering = rendering
        let pointer = Unmanaged.passUnretained(runeView).toOpaque()
        if rendering { rune_ios_view_resume(pointer) }
        else { rune_ios_view_pause(pointer) }
    }
}
#endif
