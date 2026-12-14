import MapKit
import SwiftUI

/// The dark 3D map: routes coloured only by transport mode, solid visit dots, the scrub marker and the fog layer.
struct ContourMapView: View {
    @Bindable var ui: TimelineUIState
    let items: [TimelineItem]
    let isSkiDay: Bool
    /// Shared with the HUD, which shows the compass and scale (the map's own would sit under the status bar).
    let scope: Namespace.ID
    @Environment(AppModel.self) private var model
    @State private var fogPolygon: MKPolygon?

    /// Steps of the draw-in animation; each step is drawn as a new map element (see `selectedRoute`).
    private static let drawSteps = 36

    private struct DrawStep: Identifiable {
        let id: String
        let coordinates: [CLLocationCoordinate2D]
    }

    /// One measured or estimated stretch of a fully drawn route (issue #5). Its identity carries its parent's, so
    /// a colour or dimming step makes it a new map element too (see `RouteLayer`).
    private struct RunPiece: Identifiable {
        let id: String
        let coordinates: [CLLocationCoordinate2D]
        let isEstimated: Bool
    }

    private static func pieces(_ g: RouteGeometry, id: String) -> [RunPiece] {
        g.runs.enumerated().compactMap { index, run in
            run.coordinates.count > 1
                ? RunPiece(id: "\(id)-run\(index)", coordinates: run.coordinates, isEstimated: run.isEstimated)
                : nil
        }
    }

    private var trips: [TimelineItem] { items.filter(\.isTrip) }
    private var visits: [TimelineItem] { items.filter(\.isVisit) }
    private var selectedTrip: TimelineItem? { trips.first { $0.id == ui.selectedID } }

    var body: some View {
        MapReader { proxy in
            Map(position: $ui.camera, interactionModes: .all, scope: scope) {
                if ui.showFog, let fog = fogPolygon {
                    MapPolygon(fog)
                        .foregroundStyle(Color.black.opacity(0.78))
                        .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                }
                if ui.showHeatmap {
                    HeatmapLayer(cells: model.fog.heatmapCells(in: ui.visibleRegion))
                }
                ForEach(routeLayers) { layer in
                    route(for: layer)
                }
                if let item = selectedTrip {
                    // Keyed by mode too, so a one-tap mode change redraws the line in its new colour.
                    ForEach([SelectedLayer(item: item, id: "\(item.id.uuidString)-\(item.modeRaw)")]) { layer in
                        selectedRoute(for: layer.item)
                    }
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
            .mapControls {}
            // Keeps MapKit's logo and Legal link above the sheet (they must stay visible). MapKit also centres the
            // camera in this safe area, which CameraFraming takes into account (`Window.principal`).
            .safeAreaPadding(.bottom, ui.mapBottomInset)
            // Programmatic flights: one spring (response 0.36 s, damping 0.86) on every camera property, turning
            // the shorter way round. Keyframes set the camera frame by frame, so 3D terrain anchors each frame at
            // the ground under it (see TimelineUIState.Flight).
            .mapCameraKeyframeAnimator(trigger: ui.flight) { start in
                let end = ui.flight.target ?? start
                let spring = Spring(response: 0.36, dampingRatio: 0.86)
                let duration = TimelineUIState.flightDuration
                let turn = (end.heading - start.heading + 540).truncatingRemainder(dividingBy: 360) - 180
                KeyframeTrack(\MapCamera.centerCoordinate) {
                    SpringKeyframe(end.centerCoordinate, duration: duration, spring: spring)
                }
                KeyframeTrack(\MapCamera.distance) {
                    SpringKeyframe(end.distance, duration: duration, spring: spring)
                }
                KeyframeTrack(\MapCamera.heading) {
                    SpringKeyframe(start.heading + turn, duration: duration, spring: spring)
                }
                KeyframeTrack(\MapCamera.pitch) {
                    SpringKeyframe(end.pitch, duration: duration, spring: spring)
                }
            }
            // One handler per frequency: a second handler with the same frequency is never called (run 13).
            .onMapCameraChange(frequency: .continuous) { context in
                ui.cameraMoved(context.camera, proxy: proxy)
                let amount = Self.colorAmount(distance: context.camera.distance)
                if amount != ui.routeColorAmount { ui.routeColorAmount = amount }
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                ui.visibleRegion = context.region
                refreshFog()
                // Also after programmatic moves that report no continuous updates.
                let amount = Self.colorAmount(distance: context.camera.distance)
                if amount != ui.routeColorAmount { ui.routeColorAmount = amount }
            }
            .onTapGesture { point in
                handleTap(at: point, proxy: proxy)
            }
            .onChange(of: model.fog.version) { _, _ in refreshFog() }
            .onChange(of: ui.showFog) { _, _ in refreshFog() }
        }
    }

    /// An unselected route. Its identity includes the colour step and the dimming, because MapKit keeps drawing a
    /// polyline's old stroke while its identity stays the same (run 14: the colour reached 1 and the lines stayed
    /// blue); each step is a new map element instead.
    private struct RouteLayer: Identifiable {
        let item: TimelineItem
        let id: String
    }

    private var routeLayers: [RouteLayer] {
        let step = Int((ui.routeColorAmount * 4).rounded())
        let dimmed = ui.selectedID != nil
        return trips.filter { $0.id != ui.selectedID }
            .map { RouteLayer(item: $0, id: "\($0.id.uuidString)-\(step)-\(dimmed)-\($0.modeRaw)") }
    }

    private struct SelectedLayer: Identifiable {
        let item: TimelineItem
        let id: String
    }

    private var selectedMode: TransportMode? {
        items.first { $0.id == ui.selectedID }?.mode
    }

    private var mapStyle: MapStyle {
        if isSkiDay { return .imagery(elevation: ui.is3D ? .realistic : .flat) }
        return .standard(elevation: ui.is3D ? .realistic : .flat, emphasis: .muted, pointsOfInterest: .excludingAll,
                         showsTraffic: false)
    }

    /// How much transport colour the routes show: 0 (one blue, like Google Timeline) with the camera 12 km or
    /// more away, 1 (each mode's own colour) from 3.5 km in, in quarter steps so the map redraws only five times
    /// on the way.
    static func colorAmount(distance: Double) -> Double {
        let far = 12_000.0, near = 3_500.0
        let t = (log(far) - log(max(distance, 1))) / (log(far) - log(near))
        return (min(1, max(0, t)) * 4).rounded() / 4
    }

    /// Every route is two strokes on the same smoothed curve. Zoomed out: a blue core on a darker blue rim.
    /// Zoomed in: the transport colour with a soft glow (see `colorAmount`).
    /// Stretches estimated across a silence (issue #5) are only the core, dashed and a little dimmer, with no rim,
    /// so a gap reads as estimated rather than recorded.
    @MapContentBuilder
    private func route(for layer: RouteLayer) -> some MapContent {
        let item = layer.item
        let g = ui.geometry(for: item)
        let dimmed = ui.selectedID != nil
        let t = ui.routeColorAmount
        let core = Theme.routeBlue.mix(with: item.mode.color, by: t)
        let under = Theme.routeCasing.mix(with: item.mode.color, by: t)
        let underOpacity = (dimmed ? 0.3 : 1) * (0.9 + (0.22 - 0.9) * t)
        let coreOpacity = dimmed ? 0.32 : 1.0
        let width = CGFloat(3 - 0.4 * t)
        if g.hasEstimatedRuns {
            ForEach(Self.pieces(g, id: layer.id)) { piece in
                if piece.isEstimated {
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(core.opacity(coreOpacity * Self.estimatedOpacity), style: Self.estimated(width: width))
                } else {
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(under.opacity(underOpacity), style: Self.glow(width: 6.5 + 3.5 * t))
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(core.opacity(coreOpacity), style: Self.core(width: width, mode: item.mode))
                }
            }
        } else {
            MapPolyline(coordinates: g.display)
                .stroke(under.opacity(underOpacity), style: Self.glow(width: 6.5 + 3.5 * t))
            MapPolyline(coordinates: g.display)
                .stroke(core.opacity(coreOpacity), style: Self.core(width: width, mode: item.mode))
        }
    }

    /// The selected trip on top of the others: its whole curve as a faint ghost, and the glow and core drawing in
    /// along it. Every step of the draw-in is a new map element, because MapKit does not reliably redraw a
    /// polyline whose coordinates change while its identity stays the same.
    /// Once fully drawn, a route with estimated stretches is drawn run by run (estimated runs dashed, no glow).
    @MapContentBuilder
    private func selectedRoute(for item: TimelineItem) -> some MapContent {
        let g = ui.geometry(for: item)
        let step = min(Self.drawSteps, max(0, Int((ui.drawProgress * Double(Self.drawSteps)).rounded(.down))))
        let byRuns = step == Self.drawSteps && g.hasEstimatedRuns
        let drawn = step == 0 || byRuns ? [] : [DrawStep(id: "\(item.id.uuidString)-\(step)",
                                                         coordinates: g.displayCoordinates(progress: Double(step) / Double(Self.drawSteps)))]
        let pieces = byRuns ? Self.pieces(g, id: "\(item.id.uuidString)-\(step)-\(item.modeRaw)") : []
        if !byRuns {
            // The faint ghost of the whole curve while it draws in (it would fill an estimated gap's dashes).
            MapPolyline(coordinates: g.display)
                .stroke(item.mode.color.opacity(0.18), style: Self.core(width: 4.5, mode: item.mode))
        }
        ForEach(drawn) { part in
            MapPolyline(coordinates: part.coordinates)
                .stroke(item.mode.color.opacity(0.22), style: Self.glow(width: 15))
            MapPolyline(coordinates: part.coordinates)
                .stroke(item.mode.color, style: Self.core(width: 4.5, mode: item.mode))
        }
        ForEach(pieces) { piece in
            if piece.isEstimated {
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(item.mode.color.opacity(Self.estimatedOpacity), style: Self.estimated(width: 4))
            } else {
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(item.mode.color.opacity(0.22), style: Self.glow(width: 15))
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(item.mode.color, style: Self.core(width: 4.5, mode: item.mode))
            }
        }
    }

    /// Estimated stretches: dashed, a little dimmer. Round caps lengthen each dash by the line width, so 2 on / 7
    /// off reads as about 5 pt dashes with 4 pt gaps.
    private static let estimatedDash: [CGFloat] = [2, 7]
    private static let estimatedOpacity = 0.7

    private static func estimated(width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: estimatedDash)
    }

    private static func glow(width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    private static func core(width: CGFloat, mode: TransportMode) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: mode.dash.map { CGFloat($0) })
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
        // On Explore with the heatmap on, a tap opens that cell's records (ExploreView shows them).
        if ui.showHeatmap, ui.tab == .explore, model.fog.selectHeatmapCell(at: p, in: ui.visibleRegion) { return }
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
