import MapKit
import Observation
import QuartzCore
import SwiftUI
import os

enum SheetDetent: Int, CaseIterable {
    case peek, half, full
}

enum SheetTab: String, CaseIterable, Identifiable {
    case timeline, places, insights, explore
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum ProfileMetric: String, CaseIterable, Identifiable {
    case elevation, speed
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Coordinates and profile data for one visit or trip, built once from its samples.
struct RouteGeometry {
    let id: UUID
    let mode: TransportMode
    let isVisit: Bool
    let center: GeoPoint
    let radius: Double
    let points: [GeoPoint]
    let coordinates: [CLLocationCoordinate2D]
    let cumulative: [Double]
    let altitudes: [Double]
    let speeds: [Double]
    /// The same profiles with spikes and sensor noise smoothed out, for the chart and its readout.
    let displayAltitudes: [Double]
    let displaySpeeds: [Double]
    let times: [Date]
    /// The route as drawn on the map: GPS jitter simplified away, then a centripetal Catmull–Rom curve
    /// (`Geo.smoothPath`), so lines bend with the road instead of zig-zagging between fixes.
    let displayPoints: [GeoPoint]
    let display: [CLLocationCoordinate2D]
    let displayCumulative: [Double]

    var length: Double { cumulative.last ?? 0 }

    init(item: TimelineItem) {
        id = item.id
        mode = item.mode
        isVisit = item.isVisit
        center = item.center
        radius = item.radius
        var pts: [GeoPoint] = [], alts: [Double] = [], spds: [Double] = [], ts: [Date] = []
        let samples = item.sortedSamples
        if item.isTrip, let lead = item.leadIn {
            pts.append(lead)
            alts.append(samples.first?.altitude ?? 0)
            spds.append(0)
            ts.append(item.startDate)
        }
        for s in samples {
            pts.append(s.point)
            alts.append(s.altitude)
            spds.append(max(0, s.speed))
            ts.append(s.timestamp)
        }
        if item.isTrip, samples.isEmpty, let out = item.leadOut {
            pts.append(out)
            alts.append(alts.last ?? 0)
            spds.append(0)
            ts.append(item.endDate)
        }
        if pts.isEmpty { pts = [item.center]; alts = [0]; spds = [0]; ts = [item.startDate] }
        points = pts
        coordinates = pts.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        cumulative = Geo.cumulativeDistances(pts)
        altitudes = alts
        speeds = spds
        let length = cumulative.last ?? 0
        displayAltitudes = ProfileSmoothing.smooth(alts, cumulative: cumulative,
                                                   halfWindow: ProfileSmoothing.halfWindow(forLength: length))
        displaySpeeds = ProfileSmoothing.smooth(spds, cumulative: cumulative,
                                                halfWindow: ProfileSmoothing.halfWindow(forLength: length, minimum: 8) / 2)
        times = ts
        let curve = item.isVisit ? [item.center] : Geo.smoothPath(pts, tolerance: 3, spacing: 8)
        displayPoints = curve
        display = curve.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        displayCumulative = Geo.cumulativeDistances(curve)
    }

    /// The first part of the drawn curve, for the draw-in animation.
    func displayCoordinates(progress: Double) -> [CLLocationCoordinate2D] {
        guard progress < 1 else { return display }
        return Geo.trim(displayPoints, cumulative: displayCumulative, to: progress)
            .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// Where fix `i` sits on the drawn curve (the same share of the route's length), for the scrub marker.
    func displayCoordinate(forIndex i: Int) -> CLLocationCoordinate2D? {
        guard cumulative.indices.contains(i) else { return nil }
        guard length > 0, displayPoints.count > 1 else { return coordinates[i] }
        return Geo.point(along: displayPoints, cumulative: displayCumulative, at: cumulative[i] / length)
            .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    /// `trim(from: 0, to: progress)` for the map: the first part of the line by length.
    func coordinates(progress: Double) -> [CLLocationCoordinate2D] {
        guard progress < 1 else { return coordinates }
        return Geo.trim(points, cumulative: cumulative, to: progress)
            .map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    func index(atDistance d: Double) -> Int {
        var lo = 0, hi = max(0, cumulative.count - 1)
        while lo < hi {
            let mid = (lo + hi) / 2
            if cumulative[mid] < d { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func index(at date: Date) -> Int {
        var lo = 0, hi = max(0, times.count - 1)
        while lo < hi {
            let mid = (lo + hi) / 2
            if times[mid] < date { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Up to `limit` fixes spread along the item, with their (smoothed) heights, for fitting the camera.
    /// Flights leave the heights out: the map draws them on the ground, not at cruising altitude.
    func framingSamples(limit: Int = 150) -> (points: [GeoPoint], altitudes: [Double]?) {
        let heights: [Double]? = mode == .airplane ? nil : displayAltitudes
        if isVisit {
            let mean = heights.map { $0.isEmpty ? 0 : $0.reduce(0, +) / Double($0.count) }
            return ([center], mean.map { [$0] })
        }
        let step = max(1, points.count / limit)
        var picks = Array(stride(from: 0, to: points.count, by: step))
        if picks.last != points.count - 1 { picks.append(points.count - 1) }
        return (picks.map { points[$0] }, heights.map { h in picks.map { h[$0] } })
    }

    /// The direction that looks up the slope along the item: a ski run is seen from below, so all of it faces the
    /// camera on MapKit's 3D terrain instead of dropping out of sight behind a ridge.
    var uphillBearing: Double {
        guard let first = displayAltitudes.first, let last = displayAltitudes.last, last < first else { return bearing }
        return (bearing + 180).truncatingRemainder(dividingBy: 360)
    }

    /// Overall direction, for pointing the camera down a ski run.
    var bearing: Double {
        guard let a = points.first, let b = points.last, points.count > 1 else { return 0 }
        return Geo.bearing(a, b)
    }
}

/// Drives a 0→1 value every display frame (CADisplayLink), with an ease-in-out curve.
@MainActor
final class ProgressAnimator: NSObject {
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.9
    private var onFrame: ((Double) -> Void)?

    func run(duration: CFTimeInterval, onFrame: @escaping (Double) -> Void) {
        stop()
        self.duration = duration
        self.onFrame = onFrame
        start = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        onFrame(0)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() {
        let t = min(1, (CACurrentMediaTime() - start) / duration)
        let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        onFrame?(eased)
        if t >= 1 { stop() }
    }
}

/// Everything the map and the sheet share: the day, the selection, the camera, the scrubber.
@MainActor
@Observable
final class TimelineUIState {
    var day: Date
    var tab: SheetTab = .timeline
    var detent: SheetDetent = .half
    var screenSize: CGSize = .zero
    /// The status bar's height; the map's status chip sits just under it.
    var topInset: CGFloat = 59
    /// The home indicator's height, which the sheet also covers.
    var bottomInset: CGFloat = 34
    var camera: MapCameraPosition = .automatic
    var selectedID: UUID?
    var expandedID: UUID?
    var expandedPhotoID: String?
    var drawProgress: Double = 1
    var scrubIndex: Int?
    var scrubCoordinate: CLLocationCoordinate2D?
    var showFog = UserDefaults.standard.bool(forKey: AppSettings.fogVisible)
    var is3D = true
    var visibleRegion: MKCoordinateRegion?
    var showSettings = false
    var showCalendar = false
    var profileMetric: ProfileMetric = .elevation
    @ObservationIgnored private var cache: [UUID: (key: String, geometry: RouteGeometry)] = [:]
    /// What MapKit has shown it allows for pitch (see `PitchLimit`), and the last framing, to correct it once.
    @ObservationIgnored private var pitchLimit = PitchLimit()
    @ObservationIgnored private var lastFraming: Framing?
    /// Screenshot runs log every settled camera next to the one that was asked for.
    @ObservationIgnored var logsCameras = false
    private let log = Logger(subsystem: "app.contour", category: "camera")

    private struct Framing {
        let points: [GeoPoint]
        let altitudes: [Double]?
        let pitch: Double
        let heading: Double
        let minimumSpan: Double
        let camera: MapCamera
        let window: CameraFraming.Window
        var at: Date
        var corrected = false
        var retries = 0
    }
    private let animator = ProgressAnimator()

    init(day: Date) {
        self.day = day
    }

    func geometry(for item: TimelineItem) -> RouteGeometry {
        let key = "\(item.samples.count)|\(item.endDate.timeIntervalSince1970)|\(item.startDate.timeIntervalSince1970)|\(item.modeRaw)"
        if let hit = cache[item.id], hit.key == key { return hit.geometry }
        let g = RouteGeometry(item: item)
        cache[item.id] = (key, g)
        return g
    }

    // MARK: Choreography

    /// Fly the camera to the item and draw its route in.
    func select(_ item: TimelineItem, skiDay: Bool) {
        let g = geometry(for: item)
        let isNew = selectedID != item.id
        selectedID = item.id
        scrubIndex = nil
        scrubCoordinate = nil
        move(to: cameraFraming(g, skiDay: skiDay))
        if item.isTrip && isNew {
            animator.run(duration: 0.9) { [weak self] p in self?.drawProgress = p }
        } else if !item.isTrip {
            drawProgress = 1
        }
    }

    func expand(_ item: TimelineItem, skiDay: Bool) {
        // The sheet first, so the camera is fitted above the sheet's new height.
        withAnimation(Theme.spring) {
            expandedID = item.id
            if detent == .peek { detent = .half }
        }
        if selectedID != item.id { select(item, skiDay: skiDay) }
    }

    func collapse() {
        withAnimation(Theme.spring) {
            expandedID = nil
            expandedPhotoID = nil
            scrubIndex = nil
            scrubCoordinate = nil
        }
    }

    func clearSelection(items: [TimelineItem]) {
        animator.stop()
        drawProgress = 1
        selectedID = nil
        scrubIndex = nil
        scrubCoordinate = nil
        frameDay(items)
    }

    func frameDay(_ items: [TimelineItem]) {
        var pts: [GeoPoint] = [], heights: [Double]? = []
        for item in items {
            let sample = geometry(for: item).framingSamples(limit: 60)
            pts += sample.points
            if let h = sample.altitudes, heights != nil { heights! += h } else { heights = nil }
        }
        guard !pts.isEmpty else { return }
        move(to: cameraFitting(pts, altitudes: heights, pitch: is3D ? 35 : 0, heading: 0, minimumSpan: 600))
    }

    func fly(to point: GeoPoint, span: Double = 700) {
        move(to: cameraFitting([point], pitch: is3D ? 50 : 0, heading: 0, minimumSpan: span))
    }

    /// Switches between the 3D and the flat map and frames the selection (or the day) again for it.
    func toggle3D(items: [TimelineItem], skiDay: Bool) {
        is3D.toggle()
        lastFraming = nil
        if let id = selectedID, let item = items.first(where: { $0.id == id }) {
            move(to: cameraFraming(geometry(for: item), skiDay: skiDay))
        } else {
            frameDay(items)
        }
    }

    /// Animates the map to `target`. MapKit ignores a position equal to the one it already holds, even when an
    /// interrupted animation left the map somewhere else, so an unchanged target is nudged by a few centimetres.
    private func move(to target: MapCamera) {
        var target = target
        if camera.camera == target { target.distance += 0.05 }
        withAnimation(Theme.spring) { camera = .camera(target) }
    }

    func scrub(to index: Int?, in geometry: RouteGeometry) {
        guard let i = index, geometry.coordinates.indices.contains(i) else {
            scrubIndex = nil
            scrubCoordinate = nil
            return
        }
        scrubIndex = i
        scrubCoordinate = geometry.displayCoordinate(forIndex: i) ?? geometry.coordinates[i]
    }

    private func cameraFraming(_ g: RouteGeometry, skiDay: Bool) -> MapCamera {
        let sample = g.framingSamples()
        if g.isVisit {
            return cameraFitting(sample.points, altitudes: sample.altitudes, pitch: is3D ? 55 : 0, heading: 0,
                                 minimumSpan: max(380, g.radius * 6))
        }
        // Ski runs are seen from below, looking up the fall line, so the slope faces the camera instead of
        // hiding the run behind its own crest. Flat satellite imagery cannot be tilted at all.
        let ski = g.mode.isSki || skiDay
        guard is3D else {
            return cameraFitting(sample.points, pitch: 0, heading: 0, minimumSpan: ski ? 500 : 350)
        }
        return cameraFitting(sample.points, altitudes: sample.altitudes, pitch: ski ? 62 : 45,
                             heading: ski ? g.uphillBearing : 0, minimumSpan: ski ? 500 : 350)
    }

    /// The sheet's height at its detent, including the home indicator: the map's bottom safe area. MapKit keeps
    /// its logo and Legal link above it and centres the camera in what is left.
    var mapBottomInset: CGFloat {
        let height = screenSize.height > 0 ? screenSize.height : 874
        return SheetMetrics(container: height - topInset - bottomInset).height(detent) + bottomInset
    }

    /// A camera that shows `points` between the status chip and the sheet, centred there (see `CameraFraming`),
    /// with the pitch lowered to what MapKit allows at that height.
    func cameraFitting(_ points: [GeoPoint], altitudes: [Double]? = nil, pitch: Double, heading: Double,
                       minimumSpan: Double) -> MapCamera {
        let size = screenSize.height > 0 ? screenSize : CGSize(width: 402, height: 874)
        let sheet = Double(mapBottomInset)
        let window = CameraFraming.Window.screen(width: Double(size.width), height: Double(size.height),
                                                 sheetHeight: sheet, topInset: Double(topInset) + 50, padding: 22,
                                                 mapInsets: (0, sheet))
        // Heights only help where they describe the ground; a spread of kilometres means something else.
        var heights = altitudes
        if let h = heights, (h.max() ?? 0) - (h.min() ?? 0) >= 2_500 { heights = nil }
        guard let f = pitchLimit.fit(points, altitudes: heights, window: window,
                                     aspect: Double(size.width / size.height), pitch: pitch, heading: heading,
                                     minimumWidth: minimumSpan * 0.5, minimumHeight: minimumSpan * 0.6) else {
            return MapCamera(centerCoordinate: CLLocationCoordinate2D(), distance: 2_000)
        }
        let result = MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: f.center.latitude,
                                                                        longitude: f.center.longitude),
                               distance: f.distance, heading: f.heading, pitch: f.pitch)
        lastFraming = Framing(points: points, altitudes: heights, pitch: f.pitch, heading: heading,
                              minimumSpan: minimumSpan, camera: result, window: window, at: Date())
        return result
    }

    /// The map's camera stopped moving. If it is not the camera just asked for and nobody touched the map, either
    /// MapKit flattened the pitch (remember the limit and fit again with the pitch it allows, so the route still
    /// sits between the chip and the sheet) or the animation was cut short (ask again, at most twice).
    /// `project` gives a coordinate's place on the map view, for the screenshot runs' log.
    func cameraSettled(_ actual: MapCamera, project: (CLLocationCoordinate2D) -> CGPoint?) {
        guard var last = lastFraming else { return }
        if logsCameras { logSettled(actual, last, project) }
        guard !camera.positionedByUser, Date().timeIntervalSince(last.at) < 8 else {
            lastFraming = nil
            return
        }
        let asked = last.camera
        let altitude = actual.distance * cos(actual.pitch * .pi / 180)
        // A flat answer to a tilted request below 50 km is a style still switching, not a limit worth learning.
        let flattened = actual.pitch < last.pitch - 2 && (actual.pitch >= 1 || altitude > 50_000)
        if flattened, !last.corrected, abs(actual.distance / asked.distance - 1) < 0.35 {
            log.notice("pitch limited: asked \(last.pitch, format: .fixed(precision: 1)) got \(actual.pitch, format: .fixed(precision: 1)) at altitude \(Int(altitude)) m")
            pitchLimit.record(altitude: altitude, pitch: actual.pitch)
            move(to: cameraFitting(last.points, altitudes: last.altitudes, pitch: actual.pitch,
                                   heading: last.heading, minimumSpan: last.minimumSpan))
            // cameraFitting stored a new framing; mark it so the limit is applied at most once per request.
            lastFraming?.corrected = true
            return
        }
        let offset = Geo.distance(GeoPoint(actual.centerCoordinate.latitude, actual.centerCoordinate.longitude),
                                  GeoPoint(asked.centerCoordinate.latitude, asked.centerCoordinate.longitude))
        let missed = abs(actual.distance / asked.distance - 1) > 0.04 || offset > asked.distance * 0.03
        if missed, !flattened, last.retries < 2 {
            last.retries += 1
            last.at = Date()
            lastFraming = last
            move(to: asked)
            return
        }
        lastFraming = nil
    }

    /// Screenshot runs: the settled camera next to the asked one, where MapKit put the centre and the framed
    /// points on screen (map view points from the top), and the window they were fitted into.
    private func logSettled(_ actual: MapCamera, _ last: Framing,
                            _ project: (CLLocationCoordinate2D) -> CGPoint?) {
        let c = actual.centerCoordinate, a = last.camera.centerCoordinate
        let h = Double(screenSize.height > 0 ? screenSize.height : 874)
        func row(_ v: Double) -> Int { Int(((1 - v) * h / 2).rounded()) }
        let rows = last.points.compactMap { project(CLLocationCoordinate2D(latitude: $0.latitude,
                                                                           longitude: $0.longitude))?.y }
        let columns = last.points.compactMap { project(CLLocationCoordinate2D(latitude: $0.latitude,
                                                                              longitude: $0.longitude))?.x }
        let centre = project(c).map { Int($0.y.rounded()) } ?? -1
        let marker = scrubCoordinate.flatMap(project).map { "\(Int($0.x.rounded()))×\(Int($0.y.rounded()))" } ?? "none"
        log.notice("camera settled: center \(c.latitude, format: .fixed(precision: 5)),\(c.longitude, format: .fixed(precision: 5)) distance \(Int(actual.distance)) pitch \(actual.pitch, format: .fixed(precision: 1)) heading \(actual.heading, format: .fixed(precision: 1)); asked \(a.latitude, format: .fixed(precision: 5)),\(a.longitude, format: .fixed(precision: 5)) distance \(Int(last.camera.distance)) pitch \(last.pitch, format: .fixed(precision: 1)); sheet \(Int(self.mapBottomInset)) centre row \(centre) expected \(row(last.window.principal)); points rows \(Int(rows.min() ?? -1))...\(Int(rows.max() ?? -1)) cols \(Int(columns.min() ?? -1))...\(Int(columns.max() ?? -1)) of \(rows.count)/\(last.points.count); window rows \(row(last.window.top))...\(row(last.window.bottom)); marker \(marker, privacy: .public)")
    }
}
