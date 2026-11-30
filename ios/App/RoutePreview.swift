import SwiftUI
import RecorderCore
import MapKit

struct RunRouteMap: View {
    let segments: [RouteSegment]
    var location: CLLocationCoordinate2D?
    var recordingCanvas = false
    var showsControls = true
    @State private var camera: MapCameraPosition = .automatic
    @Namespace private var scope

    var body: some View {
        Map(position: $camera, bounds: MapCameraBounds(minimumDistance: 230),
            interactionModes: recordingCanvas ? [.pan, .zoom] : .all, scope: scope) {
            ForEach(segments.indices, id: \.self) { index in
                MapPolyline(coordinates: segments[index].points.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                })
                .stroke(RunStyle.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            if let location {
                Annotation("Latest GPS fix", coordinate: location) {
                    Circle().fill(RunStyle.action)
                        .frame(width: 14, height: 14)
                        .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                        .padding(5)
                        .background(RunStyle.accent.opacity(0.25), in: Circle())
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls {
            if !recordingCanvas { MapCompass() }
            MapScaleView()
        }
        .ignoresSafeArea(edges: recordingCanvas ? .top : [])
        .overlay(alignment: recordingCanvas ? .topTrailing : .topLeading) {
            if showsControls {
                VStack(spacing: 10) {
                    if recordingCanvas {
                        MapCompass(scope: scope)
                            .mapControlVisibility(.visible)
                            .accessibilityIdentifier("record.compass")
                    }
                    Button {
                        if let location {
                            camera = .region(Self.region(around: location))
                        } else {
                            camera = .automatic
                        }
                    } label: {
                        Label(location == nil ? "Fit map" : "Center on current location", systemImage: "location.viewfinder")
                            .labelStyle(.iconOnly)
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }
                }
                .padding(recordingCanvas ? 14 : 10)
            }
        }
        .mapScope(scope)
        .onChange(of: location.map { SIMD2($0.latitude, $0.longitude) }, initial: true) {
            if let location, !camera.positionedByUser {
                camera = .region(Self.region(around: location))
            }
        }
    }

    private static func region(around location: CLLocationCoordinate2D) -> MKCoordinateRegion {
        MKCoordinateRegion(center: location, latitudinalMeters: 650, longitudinalMeters: 650)
    }
}
