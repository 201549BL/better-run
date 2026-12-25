import CoreLocation
import RecorderCore
import RunSpace
import SwiftUI

struct RunHeadlineSection: View {
    let activity: ActivityRecord
    let track: TrackMetrics?
    @State private var showExpandedRoute = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 20) {
                route
                VStack(alignment: .leading, spacing: 8) {
                    if let date = activity.dateText {
                        Text(date).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(activity.name).font(.largeTitle.weight(.heavy)).accessibilityAddTraits(.isHeader)
                }
                RunMetricRow {
                    RunMetric(title: "Distance", value: RunFormatting.distance(activity.metres))
                    RunMetric(title: "Avg. pace", value: RunFormatting.pace(activity.secondsPerKilometre))
                    RunMetric(title: activity.timeTitle, value: RunFormatting.duration(activity.activeSeconds))
                }
            }
            .runCard()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("detail.summary")
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .sheet(isPresented: $showExpandedRoute) { expandedRoute }
        }
    }

    /// The record's route is one line. A track also knows where the run was paused or lost GPS.
    private var coordinates: [[CLLocationCoordinate2D]] {
        if let segments = track?.routeSegments, !segments.isEmpty {
            return segments.map { $0.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } }
        }
        let route = activity.coordinates
        return route.count > 1 ? [route] : []
    }

    private var route: some View {
        VStack(alignment: .leading, spacing: 12) {
            if coordinates.isEmpty {
                ContentUnavailableView("No route", systemImage: "location.slash", description: Text("This run doesn’t include a route."))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button {
                    showExpandedRoute = true
                } label: {
                    Label("Explore route", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .frame(height: 220)
                        .contentShape(Rectangle())
                        .background {
                            RunRouteMap(coordinates: coordinates, presentation: .preview)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Explore recorded route")
                .accessibilityIdentifier("detail.expandRoute")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.route")
    }

    private var expandedRoute: some View {
        NavigationStack {
            RunRouteMap(coordinates: coordinates, presentation: .explore)
                .frame(maxHeight: .infinity)
                .navigationTitle("Route")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showExpandedRoute = false }
                    }
                }
        }
    }
}
