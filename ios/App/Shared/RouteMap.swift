import MapKit
import RecorderCore
import SwiftUI

/// A route cut into short pieces that each get one colour. Cutting it takes time, so keep it while the route is the same.
struct DrawnRoute {
    fileprivate struct Piece: Identifiable {
        let id: Int
        let start: Double
        let end: Double
        /// More than one if GPS was lost inside the piece.
        let lines: [MKPolyline]
    }

    fileprivate let segments: [RouteSegment]
    fileprivate let whole: [MKPolyline]
    fileprivate let pieces: [Piece]
    fileprivate let pace: RunScale?
    let bounds: MKMapRect

    /// `pace` must measure the same distance as the segments. Without it the route has one colour.
    init(_ segments: [RouteSegment] = [], pace: RunChart? = nil) {
        self.segments = segments
        self.pace = pace.map { RunScale($0, .pace) }
        whole = segments.map { Self.line($0.points) }
        bounds = whole.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
        let length = segments.last?.metresAlong.last ?? 0, step = max(45, length / 160)
        pieces = stride(from: 0, to: length, by: step).enumerated().map { index, start in
            Piece(id: index, start: start, end: start + step, lines: segments.lines(from: start, to: start + step).map(Self.line))
        }
    }

    var isEmpty: Bool { segments.isEmpty }
    var latitude: Double { segments.first?.points.first?.latitude ?? 0 }

    fileprivate var finish: CLLocationCoordinate2D? { segments.last?.points.last.map(CLLocationCoordinate2D.init) }

    fileprivate func colour(at metres: Double) -> Color { pace?.colour(at: metres) ?? RunStyle.accent }
    fileprivate func coordinate(at metres: Double) -> CLLocationCoordinate2D? { segments.point(at: metres).map(CLLocationCoordinate2D.init) }

    /// The part of a piece that comes before a finger, or all of it if there is none.
    fileprivate func lines(_ piece: Piece, until reached: Double?) -> [MKPolyline] {
        guard let reached, piece.end > reached else { return piece.lines }
        return segments.lines(from: piece.start, to: reached).map(Self.line)
    }

    fileprivate static func line(_ points: [RoutePoint]) -> MKPolyline {
        let points = points.map(CLLocationCoordinate2D.init)
        return MKPolyline(coordinates: points, count: points.count)
    }
}

extension CLLocationCoordinate2D {
    init(_ point: RoutePoint) { self.init(latitude: point.latitude, longitude: point.longitude) }
}

/// The runner, while the run isn't finished.
struct RunnerMark: Equatable {
    enum State { case ready, running, paused, lost }

    let place: RoutePoint
    let state: State
}

/// The whole-screen map: the route in the colours of its pace, with the runner or the finish at its end.
struct RouteMap: View {
    @Bindable var scene: MapScene
    /// Nil for a finished run. Its map shows where a finger is on the diagrams instead.
    var runner: RunnerMark?

    var body: some View {
        let route = scene.route ?? DrawnRoute(), reached = runner == nil ? scene.touchedMetres : nil
        Map(position: $scene.camera, bounds: MapCameraBounds(minimumDistance: 230), interactionModes: [.pan, .zoom]) {
            // A line that changes is drawn on top of its level, so the coloured pieces have a level of their own.
            ForEach(route.whole.indices, id: \.self) { index in
                MapPolyline(route.whole[index]).stroke(RunStyle.routeEdge, style: Self.stroke(10)).mapOverlayLevel(level: .aboveRoads)
                MapPolyline(route.whole[index]).stroke(RunStyle.unreached, style: Self.stroke(6)).mapOverlayLevel(level: .aboveRoads)
            }
            ForEach(route.pieces) { piece in
                ForEach(route.lines(piece, until: reached), id: \.self) { line in
                    MapPolyline(line)
                        .stroke(route.colour(at: (piece.start + piece.end) / 2), style: Self.stroke(6))
                        .mapOverlayLevel(level: .aboveLabels)
                }
            }
            marks(route, reached)
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls {}
        // The camera is late to tell that a finger moved it. By then the map may have followed the runner again.
        .simultaneousGesture(DragGesture().onChanged { _ in scene.isMoved = true })
        .simultaneousGesture(MagnifyGesture().onChanged { _ in scene.isMoved = true })
        .onChange(of: scene.camera.positionedByUser) { if $1 { scene.isMoved = true } }
    }

    @MapContentBuilder private func marks(_ route: DrawnRoute, _ reached: Double?) -> some MapContent {
        if let start = route.coordinate(at: 0) {
            Annotation("Start", coordinate: start) { RouteDot(colour: .black, size: 12) }.annotationTitles(.hidden)
        }
        if let runner {
            Annotation(runner.state == .lost ? "Your last known position" : "You", coordinate: CLLocationCoordinate2D(runner.place)) { RunnerDot(state: runner.state) }
                .annotationTitles(.hidden)
        } else if let reached {
            // Nothing marks a place that wasn't measured.
            if let here = route.coordinate(at: reached) {
                Annotation("Here", coordinate: here) { RouteDot(colour: RunStyle.action, size: 20) }.annotationTitles(.hidden)
            }
        } else if let finish = route.finish {
            Annotation("Finish", coordinate: finish) { RouteDot(colour: RunStyle.action, size: 14) }.annotationTitles(.hidden)
        }
    }

    private static func stroke(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
}

struct RouteDot: View {
    let colour: Color
    let size: CGFloat

    var body: some View {
        Circle().fill(colour).frame(width: size, height: size)
            .padding(3).background(.white, in: Circle())
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }
}

private struct RunnerDot: View {
    let state: RunnerMark.State
    @State private var isWide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var colour: Color {
        switch state {
        case .ready, .running: RunStyle.action
        case .paused: RunStyle.pause
        case .lost: Color(.systemGray)
        }
    }

    var body: some View {
        RouteDot(colour: colour, size: 18)
            .background {
                if state == .ready || state == .running {
                    Circle().fill(RunStyle.accent.opacity(isWide ? 0.12 : 0.3)).frame(width: 54, height: 54)
                        .scaleEffect(isWide ? 1.1 : 0.7)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 1.3).repeatForever(), value: isWide)
                }
            }
            .onAppear { isWide = true }
    }
}
