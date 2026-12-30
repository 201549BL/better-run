import MapKit
import RecorderCore
import SwiftUI

/// What a map shares with the card in front of it. Only the views that draw something from it read it.
@MainActor @Observable
final class MapScene {
    /// Where a finger is on one of the run's diagrams.
    struct Touch {
        let measure: RunMeasure
        let position: Double
        let axis: RunChart.Axis
    }

    enum Subject { case runner, route }

    static let wholeRouteIcon = "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left"

    /// Nil until it has been worked out. A run without a route has an empty one.
    var route: DrawnRoute?
    private var runner: RunnerMark?
    var touch: Touch?
    var camera = MapCameraPosition.automatic
    /// What the camera keeps in view.
    private(set) var subject = Subject.runner
    /// The runner moved the map, so it stays there until they ask for something else.
    var isMoved = false

    /// How far along the run the finger is. Nil if the diagram is drawn by time.
    var touchedMetres: Double? { touch.flatMap { $0.axis == .metres ? $0.position : nil } }

    func showRoute(animated: Bool = true) {
        subject = .route
        isMoved = false
        guard let route, !route.bounds.isNull else { return }
        // Extra room below, so the route stays clear of Apple's label. A few metres shouldn't fill the screen.
        let bounds = route.bounds, least = 400 * MKMapPointsPerMeterAtLatitude(route.latitude)
        let width = max(bounds.width, least), height = max(bounds.height, least)
        move(to: .rect(MKMapRect(x: bounds.midX - width * 0.6, y: bounds.midY - height * 0.53, width: width * 1.2, height: height * 1.11)),
             animated ? .smooth(duration: 0.8) : nil)
    }

    func showRunner() {
        subject = .runner
        isMoved = false
        if let runner { move(to: Self.around(runner.place), camera == .automatic ? nil : .smooth(duration: 0.8)) }
    }

    /// Keeps the runner in the middle, unless the map shows something else.
    func follow(_ runner: RunnerMark?) {
        self.runner = runner
        guard subject == .runner, !isMoved, let runner else { return }
        move(to: Self.around(runner.place), camera == .automatic ? nil : .linear(duration: 1))
    }

    private func move(to position: MapCameraPosition, _ animation: Animation?) {
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : animation) { camera = position }
    }

    private static func around(_ place: RoutePoint) -> MapCameraPosition {
        .region(MKCoordinateRegion(center: CLLocationCoordinate2D(place), latitudinalMeters: 650, longitudinalMeters: 650))
    }
}
