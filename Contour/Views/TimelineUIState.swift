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
    /// The drawn line split into measured stretches and estimated ones (a silence with no fixes between two real
    /// points), in order. The map draws estimated runs dashed; together they are `display`.
    let runs: [Run]
    var hasEstimatedRuns: Bool { runs.contains(where: \.isEstimated) }

    struct Run {
        let coordinates: [CLLocationCoordinate2D]
        let isEstimated: Bool
    }

    var length: Double { cumulative.last ?? 0 }

    /// The trip's own distance (`ItemStats`, from speed and time), which every readout shows. The drawn line runs
    /// through each fix and reads a few percent longer, so a position along it is scaled to this.
    let reportedDistance: Double

    /// How far along the trip fix `i` is, on the scale of `reportedDistance`.
    func distanceAlong(_ i: Int) -> Double {
        guard length > 0, cumulative.indices.contains(i) else { return 0 }
        return cumulative[i] / length * reportedDistance
    }

    init(item: TimelineItem) {
        id = item.id
        mode = item.mode
        isVisit = item.isVisit
        center = item.center
        radius = item.radius
        var pts: [GeoPoint] = [], alts: [Double] = [], spds: [Double] = [], ts: [Date] = []
        var raw: [Double] = [], accs: [Double] = []
        let samples = item.sortedSamples
        if item.isTrip, let lead = item.leadIn {
            pts.append(lead)
            alts.append(samples.first?.altitude ?? 0)
            spds.append(0)
            raw.append(samples.first?.speed ?? -1)
            accs.append(10)
            ts.append(item.startDate)
        }
        for s in samples {
            pts.append(s.point)
            alts.append(s.altitude)
            spds.append(max(0, s.speed))
            raw.append(s.speed)
            accs.append(s.horizontalAccuracy)
            ts.append(s.timestamp)
        }
        if item.isTrip, let out = item.leadOut {
            pts.append(out)
            alts.append(alts.last ?? 0)
            spds.append(0)
            raw.append(samples.last?.speed ?? -1)
            accs.append(10)
            ts.append(item.endDate)
        }
        if pts.isEmpty { pts = [item.center]; alts = [0]; spds = [0]; ts = [item.startDate] }
        points = pts
        coordinates = pts.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        cumulative = Geo.cumulativeDistances(pts)
        let drawn = cumulative.last ?? 0
        reportedDistance = item.isTrip && item.distance.isFinite && item.distance > 0 ? item.distance : drawn
        altitudes = alts
        speeds = spds
        let length = cumulative.last ?? 0
        displayAltitudes = ProfileSmoothing.smooth(alts, cumulative: cumulative,
                                                   halfWindow: ProfileSmoothing.halfWindow(forLength: length))
        displaySpeeds = ProfileSmoothing.smoothSpeeds(spds, cumulative: cumulative,
                                                halfWindow: ProfileSmoothing.halfWindow(forLength: length, minimum: 8) / 2)
        times = ts
        func coordinate(_ p: GeoPoint) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)
        }
        if item.isVisit {
            displayPoints = [item.center]
            runs = [Run(coordinates: [coordinate(item.center)], isEstimated: false)]
        } else {
            // Measured stretches are smoothed on their own; a silence stays a plain (dashed) connector between
            // its two real ends, so the spline never invents a curve where nothing was recorded.
            var curve: [GeoPoint] = []
            var built: [Run] = []
            let stretches = EstimatedGaps.runs(points: pts, times: ts, hasLeadIn: item.leadIn != nil,
                                               hasLeadOut: item.leadOut != nil && !samples.isEmpty,
                                               allEstimated: samples.isEmpty)
            let track = RouteGeometry.track(for: item, points: pts, accuracies: accs, runs: stretches,
                                            hasSamples: !samples.isEmpty)
            for (k, run) in stretches.enumerated() {
                let piece = Array(pts[run.range])
                // A train on a known line follows its track; otherwise speed-aware smoothing: slow, vague
                // stretches are smoothed much more than a train's (issue #5).
                let drawn = track.map { Geo.smoothPath($0[k], tolerance: 3, spacing: 8) } ?? (run.isEstimated ? piece
                    : Geo.smoothPath(piece, speeds: Array(raw[run.range]), accuracies: Array(accs[run.range]),
                                     times: Array(ts[run.range]), tolerance: 3, spacing: 8))
                built.append(Run(coordinates: drawn.map(coordinate), isEstimated: run.isEstimated))
                curve += curve.last == drawn.first ? Array(drawn.dropFirst()) : drawn
            }
            displayPoints = curve.isEmpty ? pts : curve
            runs = built
        }
        display = displayPoints.map(coordinate)
        displayCumulative = Geo.cumulativeDistances(displayPoints)
    }

    /// A rail trip on a named line, drawn along the line's track (display only): one piece per run, or nil when
    /// the line is unknown or the fixes leave its track. A silent leg follows the track between its ends.
    private static func track(for item: TimelineItem, points: [GeoPoint], accuracies: [Double],
                              runs: [EstimatedGaps.Run], hasSamples: Bool) -> [[GeoPoint]]? {
        guard item.isTrip, item.mode == .train || item.mode == .subway,
              let name = item.routeName, !name.isEmpty else { return nil }
        let network = TransitNetwork.bundled
        if !hasSamples {
            guard runs.count == 1, let a = item.leadIn, let b = item.leadOut,
                  let path = network.track(from: a, to: b, line: name) else { return nil }
            return [path]
        }
        let pieces = network.trackRuns(points: points, accuracies: accuracies, runs: runs,
                                       leadIn: item.leadIn != nil, leadOut: item.leadOut != nil,
                                       line: name, mode: item.mode)
        return pieces?.count == runs.count ? pieces : nil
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
    /// 0: every route one blue (zoomed out); 1: transport colours (zoomed in). See `ContourMapView.colorAmount`.
    var routeColorAmount: Double = 0
    var showSettings = false
    var showCalendar = false
    var profileMetric: ProfileMetric = .elevation
    /// The place screen (issue #8): set with `showPlace(_:)`, presented as a sheet by `MapTimelineView`.
    var placeDetail: Place?
    /// The last one-tap mode change, for the "Changed to Cycle · Undo" toast (issue #4).
    var modeUndo: ModeChange?
    /// The last merge, split or conversion, for the "Merged with Walk · Undo" bar. Only one undo bar shows at a time.
    var editUndo: EditUndoNotice?
    /// Visit/travel density over the map, beside the fog layer (issue #7).
    var showHeatmap = false
    /// An item to expand once its day's items have loaded (opening a visit from the place screen).
    /// `DayScene` consumes it: when `items` contains it, it calls `expand` and clears it.
    var pendingExpandID: UUID?
    /// Built geometry per item. Bounded (HY-7): browsing many days must not keep every route's points in memory.
    @ObservationIgnored private var cache: [UUID: (key: String, geometry: RouteGeometry)] = [:]
    private static let cacheLimit = 400
    /// What MapKit has shown it allows for pitch (see `PitchLimit`), and the last framing, to correct it once.
    @ObservationIgnored private var pitchLimit = PitchLimit()
    @ObservationIgnored private var lastFraming: Framing?
    /// The last framing asked for, kept for the screenshot runs' final log.
    @ObservationIgnored private var lastRequest: Framing?
    /// The camera as MapKit last reported it while moving, and the map's proxy, for `cameraSettled`.
    @ObservationIgnored private var liveCamera: MapCamera?
    @ObservationIgnored private var mapProxy: MapProxy?
    @ObservationIgnored private var lastMove = Date.distantPast
    @ObservationIgnored private var settleWatch: Task<Void, Never>?

    /// A programmatic camera move: the map flies to `target` with keyframes whenever `id` changes.
    /// MapKit anchors its own animated camera to the ground height under the camera it starts from, so a flight
    /// from a valley-level overview to a ski run 560 m higher landed with the run 170 pt too high (run 9).
    /// Keyframes set the camera frame by frame, each frame anchored where it is (about 50 pt left in run 10).
    struct Flight: Equatable {
        var id = 0
        var target: MapCamera?
    }
    var flight = Flight()
    @ObservationIgnored private var flightEnds = Date.distantPast
    nonisolated static let flightDuration = 0.9
    /// Screenshot runs log every settled camera next to the one that was asked for.
    @ObservationIgnored var logsCameras = false
    private let log = Logger(subsystem: "app.contour", category: "camera")

    private struct Framing {
        let points: [GeoPoint]
        let altitudes: [Double]?
        let pitch: Double
        let heading: Double
        let minimumSpan: Double
        let fit: CameraFraming
        let camera: MapCamera
        let window: CameraFraming.Window
        let aspect: Double
        var at: Date
        var corrected = false
        var retries = 0
    }
    private let animator = ProgressAnimator()

    init(day: Date) {
        self.day = day
    }

    func geometry(for item: TimelineItem) -> RouteGeometry {
        // Everything the geometry reads: an edit that moves a lead-in, the centre or the distance redraws it.
        let ends: [Double?] = [item.leadInLatitude, item.leadInLongitude, item.leadOutLatitude, item.leadOutLongitude]
        let lead: String = ends.map { (v: Double?) -> String in v.map { String($0) } ?? "-" }.joined(separator: ",")
        let shape = "\(item.latitude),\(item.longitude),\(item.radius),\(item.distance)"
        let times = "\(item.startDate.timeIntervalSince1970)|\(item.endDate.timeIntervalSince1970)"
        let key = "\(item.samples.count)|\(times)|\(item.modeRaw)|\(item.routeName ?? "")|\(lead)|\(shape)"
        if let hit = cache[item.id], hit.key == key { return hit.geometry }
        let g = RouteGeometry(item: item)
        if cache.count >= Self.cacheLimit { cache.removeAll(keepingCapacity: true) }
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
        if item.isTrip && isNew && !Theme.reduceMotion {
            animator.run(duration: 0.9) { [weak self] p in self?.drawProgress = p }
        } else if !item.isTrip || Theme.reduceMotion {
            // With Reduce Motion the route is simply there; it is not drawn in.
            animator.stop()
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

    /// Frames a set of places (the Places tab), flat enough to read their names.
    func framePlaces(_ points: [GeoPoint]) {
        guard !points.isEmpty else { return }
        move(to: cameraFitting(points, pitch: is3D ? 25 : 0, heading: 0, minimumSpan: 900))
    }

    /// Opens the place screen for a visit's place (does nothing for an unnamed visit without a place).
    func showPlace(_ place: Place?) {
        guard let place else { return }
        placeDetail = place
    }

    /// Closes the place screen and opens an item on its own day's timeline.
    func showOnTimeline(_ item: TimelineItem) {
        placeDetail = nil
        tab = .timeline
        pendingExpandID = item.id
        let start = Calendar.current.startOfDay(for: item.startDate)
        if start != day { day = start }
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

    /// Flies the map to `target` (see `Flight`).
    private func move(to target: MapCamera) {
        flightEnds = Date().addingTimeInterval(Self.flightDuration)
        // Still framing itself automatically (the first framing after launch): take over without a flight,
        // or MapKit would frame its content again whenever it changes.
        if camera.camera == nil, !camera.positionedByUser {
            camera = .camera(target)
            return
        }
        flight = Flight(id: flight.id + 1, target: target)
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
        return cameraFitting(sample.points, altitudes: sample.altitudes, pitch: ski ? 55 : 45,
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
                              minimumSpan: minimumSpan, fit: f, camera: result, window: window,
                              aspect: Double(size.width / size.height), at: Date())
        lastRequest = lastFraming
        return result
    }

    /// Every camera change, while it happens. MapKit's own "ended" events also arrive in the middle of an
    /// animation (with a stale camera) or not at all, so a camera counts as settled once it has not moved for 0.4 s.
    func cameraMoved(_ camera: MapCamera, proxy: MapProxy) {
        liveCamera = camera
        mapProxy = proxy
        lastMove = Date()
        guard settleWatch == nil else { return }
        settleWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self else { return }
                if Date().timeIntervalSince(self.lastMove) >= 0.4 {
                    self.settleWatch = nil
                    self.cameraSettled()
                    return
                }
            }
        }
    }

    /// The map's camera stopped moving. If it is not the camera just asked for and nobody touched the map, either
    /// MapKit flattened the pitch (remember the limit and fit again with the pitch it allows, so the route still
    /// sits between the chip and the sheet) or the animation was cut short (ask again, at most twice).
    private func cameraSettled() {
        guard let actual = liveCamera, let proxy = mapProxy, var last = lastFraming else { return }
        // Only a camera that moved after the request can answer it.
        guard lastMove > last.at else { return }
        // While the map is still being set up MapKit cannot place even its own centre: nothing to learn from that.
        guard proxy.convert(actual.centerCoordinate, to: .local) != nil else { return }
        if logsCameras { logCamera("camera settled", actual, last, proxy) }
        // Moved again well after the flight (a gesture), or too long ago: no longer ours to correct.
        guard lastMove <= flightEnds.addingTimeInterval(1), Date().timeIntervalSince(last.at) < 8 else {
            lastFraming = nil
            return
        }
        let asked = last.camera
        let altitude = actual.distance * cos(actual.pitch * .pi / 180)
        let offset = Geo.distance(GeoPoint(actual.centerCoordinate.latitude, actual.centerCoordinate.longitude),
                                  GeoPoint(asked.centerCoordinate.latitude, asked.centerCoordinate.longitude))
        // MapKit lowers a pitch it does not allow and keeps the rest; a flat camera elsewhere is something else
        // (its own automatic framing at launch), not a limit.
        let flattened = actual.pitch < last.pitch - 2 && actual.pitch >= 10
            && abs(actual.distance / asked.distance - 1) < 0.05 && offset < asked.distance * 0.05
        if flattened, !last.corrected {
            log.notice("pitch limited: asked \(last.pitch, format: .fixed(precision: 1)) got \(actual.pitch, format: .fixed(precision: 1)) at altitude \(Int(altitude)) m")
            pitchLimit.record(altitude: altitude, pitch: actual.pitch)
            move(to: cameraFitting(last.points, altitudes: last.altitudes, pitch: actual.pitch,
                                   heading: last.heading, minimumSpan: last.minimumSpan))
            // cameraFitting stored a new framing; mark it so the limit is applied at most once per request.
            lastFraming?.corrected = true
            return
        }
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

    /// Screenshot runs: the camera and where the last framing's points landed, once the screen is ready.
    func logScreenState(_ label: String) {
        guard logsCameras, let actual = liveCamera, let proxy = mapProxy, let last = lastRequest else { return }
        logCamera(label, actual, last, proxy)
    }

    /// The camera next to the asked one, where MapKit put the centre, the framed points (map view points from the
    /// top) against the window they were fitted into, and how far they landed from where the model put them.
    private func logCamera(_ label: String, _ actual: MapCamera, _ last: Framing, _ proxy: MapProxy) {
        let c = actual.centerCoordinate, a = last.camera.centerCoordinate
        let h = Double(screenSize.height > 0 ? screenSize.height : 874)
        func row(_ v: Double) -> Int { Int(((1 - v) * h / 2).rounded()) }
        var rows: [Double] = [], gaps: [Double] = []
        // The heights the fit used (it ignores a list that does not match the points).
        let heights = last.altitudes?.count == last.points.count ? last.altitudes : nil
        for (i, p) in last.points.enumerated() {
            guard let s = proxy.convert(CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude),
                                        to: .local) else { continue }
            let z = (heights?[i] ?? 0) - last.fit.centerHeight
            let planned = (1 - last.fit.screenPosition(of: p, aspect: last.aspect, height: z,
                                                       principal: last.window.principal).v) * h / 2
            rows.append(Double(s.y))
            gaps.append(Double(s.y) - planned)
        }
        let centre = proxy.convert(c, to: .local).map { Int($0.y.rounded()) } ?? -1
        let marker = scrubCoordinate.flatMap { proxy.convert($0, to: .local) }
            .map { "\(Int($0.x.rounded()))×\(Int($0.y.rounded()))" } ?? "none"
        func n(_ x: Double?) -> Int { x.map { $0.isFinite ? Int($0.rounded()) : -9_999 } ?? -1 }
        let median = n(gaps.isEmpty ? nil : Stats.median(gaps)), first = n(gaps.first), lastGap = n(gaps.last)
        log.notice("\(label, privacy: .public): center \(c.latitude, format: .fixed(precision: 5)),\(c.longitude, format: .fixed(precision: 5)) distance \(Int(actual.distance)) pitch \(actual.pitch, format: .fixed(precision: 1)) heading \(actual.heading, format: .fixed(precision: 1)); asked \(a.latitude, format: .fixed(precision: 5)),\(a.longitude, format: .fixed(precision: 5)) distance \(Int(last.camera.distance)) pitch \(last.pitch, format: .fixed(precision: 1)); sheet \(Int(self.mapBottomInset)) centre row \(centre) expected \(row(last.window.principal)); rows \(n(rows.min()))...\(n(rows.max())) of \(rows.count)/\(last.points.count) window \(row(last.window.top))...\(row(last.window.bottom)); off plan median \(median) first \(first) last \(lastGap); marker \(marker, privacy: .public)")
    }
}

/// A structural edit that can still be taken back, with what the undo bar says about it.
@MainActor
struct EditUndoNotice {
    let id: UUID
    let undo: ItemEditUndo
    /// "Merged with Walk", "Split at 09:47", "Changed to a visit".
    let message: String
    let symbol: String

    init(undo: ItemEditUndo, message: String, symbol: String) {
        id = undo.id
        self.undo = undo
        self.message = message
        self.symbol = symbol
    }
}
