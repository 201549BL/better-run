import SwiftUI

struct RunExportButton: View {
    let track: RunTrack
    @Binding var exported: RunTrack?

    var body: some View {
        Button("Export \(track.formatName)", systemImage: "square.and.arrow.up") { exported = track }
            .accessibilityIdentifier("detail.export")
    }
}

extension View {
    /// Asks where to send an exported run. A page with a card puts this on the card: iOS shows nothing from the page
    /// itself while the card is up, so `ShareLink` does nothing there.
    func shares(_ exported: Binding<RunTrack?>) -> some View {
        background { ShareSheet(exported: exported).accessibilityHidden(true) }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    @Binding var exported: RunTrack?

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard let exported, controller.presentedViewController == nil else { return }
        let sheet = UIActivityViewController(activityItems: [exported.exportURL], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in self.exported = nil }
        controller.present(sheet, animated: true)
    }
}
