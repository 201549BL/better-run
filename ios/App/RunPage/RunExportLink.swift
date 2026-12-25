import SwiftUI

struct RunExportLink: View {
    let track: RunTrack

    var body: some View {
        ShareLink(item: track.exportURL) { Label("Export \(track.formatName)", systemImage: "square.and.arrow.up") }
            .accessibilityIdentifier("detail.export")
    }
}
