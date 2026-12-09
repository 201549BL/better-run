import SwiftUI
import RecorderCore
import MapKit

struct RunRouteMap: View {
    enum Presentation { case preview, explore, recording }

    private let coordinates: [[CLLocationCoordinate2D]]
    private let location: CLLocationCoordinate2D?
    private let presentation: Presentation
    private let showsControls: Bool
    @State private var camera: MapCameraPosition = .automatic
    @Namespace private var scope

    init(segments: [RouteSegment], location: CLLocationCoordinate2D? = nil,
         presentation: Presentation = .explore, showsControls: Bool = true) {
        self.init(coordinates: segments.map { segment in
            segment.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        }, location: location, presentation: presentation, showsControls: showsControls)
    }

    init(coordinates: [[CLLocationCoordinate2D]], location: CLLocationCoordinate2D? = nil,
         presentation: Presentation, showsControls: Bool = true) {
        self.coordinates = coordinates
        self.location = location
        self.presentation = presentation
        self.showsControls = showsControls
    }

    private var interactionModes: MapInteractionModes {
        switch presentation {
        case .preview: []
        case .explore: .all
        case .recording: [.pan, .zoom]
        }
    }

    var body: some View {
        if presentation == .preview {
            map.allowsHitTesting(false).accessibilityHidden(true)
        } else {
            map
        }
    }

    private var map: some View {
        Map(position: $camera, bounds: MapCameraBounds(minimumDistance: 230),
            interactionModes: interactionModes, scope: scope) {
            ForEach(coordinates.indices, id: \.self) { index in
                MapPolyline(coordinates: coordinates[index])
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
            if presentation == .explore { MapCompass() }
            if presentation != .preview { MapScaleView() }
        }
        .ignoresSafeArea(edges: presentation == .recording ? .top : [])
        .overlay(alignment: presentation == .recording ? .topTrailing : .topLeading) {
            if presentation != .preview && showsControls {
                VStack(spacing: 10) {
                    if presentation == .recording {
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
                .padding(presentation == .recording ? 14 : 10)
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
