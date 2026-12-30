import MapKit
import SwiftUI

/// A small picture of a route. It doesn't react to touches.
struct RoutePreview: View {
    let coordinates: [CLLocationCoordinate2D]

    var body: some View {
        Map(bounds: MapCameraBounds(minimumDistance: 230), interactionModes: []) {
            MapPolyline(coordinates: coordinates)
                .stroke(RunStyle.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
