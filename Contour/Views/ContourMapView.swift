import MapKit
import SwiftUI

/// The dark 3D map: routes coloured only by transport mode, solid visit dots, the scrub marker and the fog layer.
struct ContourMapView: View {
    @Bindable var ui: TimelineUIState
    let items: [TimelineItem]
    let isSkiDay: Bool
    @Environment(AppModel.self) private var model
    @State private var fogPolygon: MKPolygon?

    private var trips: [TimelineItem] { items.filter(\.isTrip) }
    private var visits: [TimelineItem] { items.filter(\.isVisit) }

    var body: some View {
        MapReader { proxy in
            Map(position: $ui.camera, interactionModes: .all) {
                if ui.showFog, let fog = fogPolygon {
                    MapPolygon(fog)
                        .foregroundStyle(Color.black.opacity(0.78))
                        .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                }
                ForEach(trips) { item in
                    route(for: item)
                }
                ForEach(visits) { item in
                    Annotation(item.title, coordinate: item.coordinate, anchor: .center) {
                        VisitDot(selected: ui.selectedID == item.id, size: ui.selectedID == item.id ? 12 : 9)
                            .onTapGesture { ui.select(item, skiDay: isSkiDay) }
                    }
                }
                .annotationTitles(.hidden)
                if let c = ui.scrubCoordinate {
                    Annotation("", coordinate: c, anchor: .center) {
                        ScrubMarker(color: selectedMode?.color ?? .white)
                    }
                }
                UserAnnotation()
            }
            .mapStyle(mapStyle)
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                ui.visibleRegion = context.region
                ui.cameraSettled(context.camera)
                refreshFog()
            }
            .onTapGesture { point in
                handleTap(at: point, proxy: proxy)
            }
            .onChange(of: model.fog.version) { _, _ in refreshFog() }
            .onChange(of: ui.showFog) { _, _ in refreshFog() }
        }
    }

    private var selectedMode: TransportMode? {
        items.first { $0.id == ui.selectedID }?.mode
    }

    private var mapStyle: MapStyle {
        if isSkiDay { return .imagery(elevation: .realistic) }
        return .standard(elevation: ui.is3D ? .realistic : .flat, emphasis: .muted, pointsOfInterest: .excludingAll,
                         showsTraffic: false)
    }

    @MapContentBuilder
    private func route(for item: TimelineItem) -> some MapContent {
        let g = ui.geometry(for: item)
        let selected = ui.selectedID == item.id
        let dimmed = ui.selectedID != nil && !selected
        let coordinates = selected ? g.coordinates(progress: ui.drawProgress) : g.coordinates
        MapPolyline(coordinates: coordinates)
            .stroke(item.mode.color.opacity(dimmed ? 0.32 : 1),
                    style: StrokeStyle(lineWidth: selected ? 4.5 : 2.5, lineCap: .round, lineJoin: .round,
                                       dash: item.mode.dash.map { CGFloat($0) }))
    }

    /// Fog: one polygon over (three times) the visible area, with every cleared rectangle cut out of it.
    private func refreshFog() {
        // Only at city to country scale: zoomed out further (or before the first framing, when MapKit may show the
        // whole world) a fog polygon would reach past the poles and the date line.
        guard ui.showFog, let region = ui.visibleRegion, region.span.latitudeDelta < 30,
              region.span.longitudeDelta < 30, CLLocationCoordinate2DIsValid(region.center) else {
            fogPolygon = nil
            return
        }
        let c = region.center, s = region.span
        let view = GeoBounds(minLatitude: c.latitude - s.latitudeDelta, maxLatitude: c.latitude + s.latitudeDelta,
                             minLongitude: c.longitude - s.longitudeDelta, maxLongitude: c.longitude + s.longitudeDelta)
        let holes = model.fog.clearedRectangles(in: view).map { r -> MKPolygon in
            let corners = [
                CLLocationCoordinate2D(latitude: r.maxLatitude, longitude: r.minLongitude),
                CLLocationCoordinate2D(latitude: r.maxLatitude, longitude: r.maxLongitude),
                CLLocationCoordinate2D(latitude: r.minLatitude, longitude: r.maxLongitude),
                CLLocationCoordinate2D(latitude: r.minLatitude, longitude: r.minLongitude),
            ]
            return MKPolygon(coordinates: corners, count: corners.count)
        }
        let north = min(85, c.latitude + s.latitudeDelta * 3), south = max(-85, c.latitude - s.latitudeDelta * 3)
        let west = max(-180, c.longitude - s.longitudeDelta * 3), east = min(180, c.longitude + s.longitudeDelta * 3)
        let outer = [
            CLLocationCoordinate2D(latitude: north, longitude: west),
            CLLocationCoordinate2D(latitude: north, longitude: east),
            CLLocationCoordinate2D(latitude: south, longitude: east),
            CLLocationCoordinate2D(latitude: south, longitude: west),
        ]
        fogPolygon = MKPolygon(coordinates: outer, count: outer.count, interiorPolygons: holes)
    }

    /// Tapping near a route or a visit selects it.
    private func handleTap(at point: CGPoint, proxy: MapProxy) {
        guard let coordinate = proxy.convert(point, from: .local) else { return }
        let p = GeoPoint(coordinate.latitude, coordinate.longitude)
        let span = ui.visibleRegion?.span.latitudeDelta ?? 0.02
        let threshold = max(25, span * Geo.metersPerDegreeLatitude * 0.035)
        var best: (TimelineItem, Double)?
        for item in items {
            let g = ui.geometry(for: item)
            let pts = item.isVisit ? [g.center] : g.points
            let step = max(1, pts.count / 400)
            for i in stride(from: 0, to: pts.count, by: step) {
                let d = Geo.distance(p, pts[i])
                if d < (best?.1 ?? .infinity) { best = (item, d) }
            }
        }
        if let best, best.1 <= threshold {
            ui.select(best.0, skiDay: isSkiDay)
        }
    }
}

/// Where the scrubber is on the route.
struct ScrubMarker: View {
    let color: Color

    var body: some View {
        ZStack {
            Circle().fill(Color.black).frame(width: 18, height: 18)
            Circle().strokeBorder(Color.white, lineWidth: 2).frame(width: 18, height: 18)
            Circle().fill(color).frame(width: 7, height: 7)
        }
    }
}
