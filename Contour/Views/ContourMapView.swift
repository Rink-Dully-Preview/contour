import MapKit
import SwiftData
import SwiftUI

/// The dark 3D map: routes coloured only by transport mode, solid visit dots, the scrub marker and the fog layer.
struct ContourMapView: View {
    @Bindable var ui: TimelineUIState
    let items: [TimelineItem]
    let isSkiDay: Bool
    /// Shared with the HUD, which shows the compass and scale (the map's own would sit under the status bar).
    let scope: Namespace.ID
    @Environment(AppModel.self) private var model
    @State private var fogSheets: [FogLayer.Sheet] = []
    @Query(sort: \Place.visitCount, order: .reverse) private var places: [Place]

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
    /// Visits to the same place (or within 60 m of each other) share one dot, so a return trip does not stack two.
    private var visitGroups: [VisitGroup] {
        ui.tab == .places ? [] : VisitGroup.make(items.filter(\.isVisit))
    }
    /// On the Places tab the map shows the places (the busiest 40) instead of the day's visits; the busiest six
    /// are named, the rest once the map is close.
    private var placePins: [Place] { ui.tab == .places ? Array(places.prefix(40)) : [] }

    /// Which pins carry their name, worked out on screen: the busiest first (six, or all when close up), and a name
    /// only where its label, kept inside the map's edges, covers no other pin and no name already shown.
    private func namedPins(_ proxy: MapProxy) -> Set<UUID> {
        let width = ui.screenSize.width
        let points = placePins.compactMap { place in proxy.convert(place.coordinate, to: .local).map { (place, $0) } }
        let glyphs = points.map { PlacePin.glyphRect(at: $0.1) }
        var taken: [CGRect] = []
        var named: Set<UUID> = []
        for (index, (place, point)) in points.enumerated() where named.count < (showsVisitNames ? 40 : 6) {
            let label = PlacePin.labelRect(for: place.name, at: point, screenWidth: width)
            let covers = glyphs.indices.contains { $0 != index && glyphs[$0].intersects(label) }
            if !covers && !taken.contains(where: { $0.intersects(label) }) {
                taken.append(label)
                named.insert(place.id)
            }
        }
        return named
    }
    /// Names beside every dot once the map is close enough to read them (the selected one is always named).
    private var showsVisitNames: Bool { (ui.visibleRegion?.span.latitudeDelta ?? 1) < 0.012 }
    private var selectedTrip: TimelineItem? { trips.first { $0.id == ui.selectedID } }

    var body: some View {
        MapReader { proxy in
            Map(position: $ui.camera, interactionModes: .all, scope: scope) {
                if ui.showFog {
                    ForEach(fogSheets) { sheet in
                        ForEach(sheet.polygons, id: \.self) { polygon in
                            MapPolygon(polygon).foregroundStyle(Color.black.opacity(sheet.opacity))
                        }
                    }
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
                let named = namedPins(proxy)
                ForEach(placePins) { place in
                    Annotation(place.name, coordinate: place.coordinate, anchor: .center) {
                        PlacePin(place: place, showsName: named.contains(place.id),
                                 screenX: proxy.convert(place.coordinate, to: .local)?.x, screenWidth: ui.screenSize.width)
                            .onTapGesture { ui.showPlace(place) }
                    }
                }
                .annotationTitles(.hidden)
                ForEach(visitGroups) { group in
                    Annotation(group.title, coordinate: group.coordinate, anchor: .center) {
                        VisitPin(group: group, selectedID: ui.selectedID, showsName: showsVisitNames)
                            .onTapGesture { ui.select(group.next(after: ui.selectedID), skiDay: isSkiDay) }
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
        let coreOpacity = dimmed ? (isSkiDay ? 0.25 : 0.32) : 1.0
        let width = CGFloat(3 - 0.4 * t)
        if g.hasEstimatedRuns {
            ForEach(Self.pieces(g, id: layer.id)) { piece in
                if piece.isEstimated {
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(core.opacity(coreOpacity * Self.estimatedOpacity), style: Self.estimated(width: width))
                } else {
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(under.opacity(underOpacity), style: Self.glow(width: 6.5 + 1.5 * t))
                    MapPolyline(coordinates: piece.coordinates)
                        .stroke(core.opacity(coreOpacity), style: Self.core(width: width, mode: item.mode))
                }
            }
        } else {
            MapPolyline(coordinates: g.display)
                .stroke(under.opacity(underOpacity), style: Self.glow(width: 6.5 + 1.5 * t))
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
                .stroke(halo(item.mode), style: Self.glow(width: haloWidth))
            MapPolyline(coordinates: part.coordinates)
                .stroke(item.mode.color, style: Self.core(width: 4.5, mode: item.mode))
        }
        ForEach(pieces) { piece in
            if piece.isEstimated {
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(item.mode.color.opacity(Self.estimatedOpacity), style: Self.estimated(width: 4))
            } else {
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(halo(item.mode), style: Self.glow(width: haloWidth))
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(item.mode.color, style: Self.core(width: 4.5, mode: item.mode))
            }
        }
    }

    /// Under the selected line: a soft glow on the dark map; on satellite (ski days) a thin dark casing instead,
    /// since a glow over photographs reads as a smear. The glow narrows close up, where it would braid with
    /// neighbouring lines.
    private func halo(_ mode: TransportMode) -> Color {
        isSkiDay ? Color.black.opacity(0.55) : mode.color.opacity(0.22)
    }

    private var haloWidth: CGFloat {
        if isSkiDay { return 7.5 }
        return ui.routeColorAmount >= 1 ? 10 : 15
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

    /// Fog over (three times) the visible area, with the cleared ground cut out as smooth openings.
    private func refreshFog() {
        // Only at city to country scale: zoomed out further (or before the first framing, when MapKit may show the
        // whole world) a fog polygon would reach past the poles and the date line.
        guard ui.showFog, let region = ui.visibleRegion, region.span.latitudeDelta < 30,
              region.span.longitudeDelta < 30, CLLocationCoordinate2DIsValid(region.center) else {
            fogSheets = []
            return
        }
        fogSheets = FogLayer.sheets(cells: model.fog.cells, region: region)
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

/// One dot on the map for one or more visits to the same spot.
struct VisitGroup: Identifiable {
    let visits: [TimelineItem]
    var id: UUID { visits[0].id }
    var coordinate: CLLocationCoordinate2D { visits[0].coordinate }
    var title: String { visits[0].title }

    /// Taps cycle through the visits at a shared dot.
    func next(after selected: UUID?) -> TimelineItem {
        guard let i = visits.firstIndex(where: { $0.id == selected }) else { return visits[0] }
        return visits[(i + 1) % visits.count]
    }

    static func make(_ visits: [TimelineItem]) -> [VisitGroup] {
        var groups: [[TimelineItem]] = []
        for visit in visits {
            let match = groups.firstIndex { group in
                let first = group[0]
                if let a = first.place?.id, let b = visit.place?.id { return a == b }
                return Geo.distance(first.center, visit.center) < 60
            }
            if let match { groups[match].append(visit) } else { groups.append([visit]) }
        }
        return groups.map(VisitGroup.init)
    }
}

/// A visit dot with a 44 pt tap area, "×2" when visited more than once that day, and its name when selected or
/// close up.
struct VisitPin: View {
    let group: VisitGroup
    let selectedID: UUID?
    let showsName: Bool

    private var isSelected: Bool { group.visits.contains { $0.id == selectedID } }

    var body: some View {
        ZStack {
            VisitDot(selected: isSelected, size: isSelected ? 13 : 11)
            if group.visits.count > 1 {
                Text("×\(group.visits.count)")
                    .font(AppFont.fixed(.text, size: 10, weight: .bold, tabular: true))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 4)
                    .background(Capsule().fill(Color.black))
                    .offset(x: 13, y: -11)
            }
            if isSelected || showsName {
                Text(group.title)
                    .font(AppFont.fixed(.text, size: 12, weight: .semibold, tabular: false))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.72)))
                    .offset(y: 24)
            }
        }
        .frame(width: Theme.minTap, height: Theme.minTap)
        .contentShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.title)
        .accessibilityValue(group.visits.count > 1 ? "\(group.visits.count) visits" : "Visit")
        .accessibilityAddTraits(.isButton)
    }
}

/// A learned place on the Places tab's map: its category glyph in a dark disc, named, with a 44 pt tap area. A name
/// that would run off the side of the map slides inwards (the glyph stays on the place).
struct PlacePin: View {
    let place: Place
    var showsName = true
    /// Where the place is on screen and how wide the map is, to keep the name inside it.
    var screenX: CGFloat?
    var screenWidth: CGFloat = 0
    @State private var labelWidth: CGFloat = 0

    private var labelShift: CGFloat {
        guard let x = screenX, labelWidth > 0, screenWidth > 0 else { return 0 }
        return Self.shift(x: x, width: labelWidth, screenWidth: screenWidth)
    }

    /// How far a label centred at `x` slides to stay 10 pt inside the map.
    static func shift(x: CGFloat, width: CGFloat, screenWidth: CGFloat) -> CGFloat {
        let margin: CGFloat = 10, half = width / 2
        if x - half < margin { return margin - (x - half) }
        if x + half > screenWidth - margin { return screenWidth - margin - (x + half) }
        return 0
    }

    /// A long name cut at a word, so one label can't span the map: "Tokyo Metropolitan…".
    static func shortName(_ name: String) -> String {
        guard name.count > 24 else { return name }
        let head = String(name.prefix(24))
        let cut = head.lastIndex(of: " ").map { String(head[..<$0]) } ?? head
        return cut + "…"
    }

    /// The pin's glyph and its label on screen, for the map's collision check. The pin is centred on its place
    /// (glyph 24 pt, 3 pt gap, label about 18 pt); label widths are estimated from the name's length.
    static func glyphRect(at p: CGPoint) -> CGRect {
        CGRect(x: p.x - 14, y: p.y - 24.5, width: 28, height: 28)
    }

    static func labelRect(for name: String, at p: CGPoint, screenWidth: CGFloat) -> CGRect {
        let width = CGFloat(shortName(name).count) * 6.6 + 12
        let x = p.x - width / 2 + shift(x: p.x, width: width, screenWidth: screenWidth)
        return CGRect(x: x - 2, y: p.y + 3, width: width + 4, height: 22)
    }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: place.listSymbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.black))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5))
            Text(Self.shortName(place.name))
                .font(AppFont.fixed(.text, size: 11, weight: .semibold, tabular: false))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.72)))
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { labelWidth = $0 }
                .offset(x: labelShift)
                .opacity(showsName ? 1 : 0)
        }
        .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(place.name)
        .accessibilityValue(place.visitCount == 1 ? "1 visit" : "\(place.visitCount) visits")
        .accessibilityAddTraits(.isButton)
    }
}
