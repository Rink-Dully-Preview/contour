import MapKit
import Observation
import QuartzCore
import SwiftUI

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
    let times: [Date]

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
        times = ts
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
    var sheetHeight: CGFloat = 380
    var screenSize: CGSize = .zero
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
    @ObservationIgnored private let animator = ProgressAnimator()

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

    /// Share of the screen height not covered by the sheet.
    var visibleFraction: Double {
        guard screenSize.height > 0 else { return 0.55 }
        return Stats.clamp(Double((screenSize.height - sheetHeight) / screenSize.height), 0.22, 1)
    }

    // MARK: Choreography

    /// Fly the camera to the item and draw its route in.
    func select(_ item: TimelineItem, skiDay: Bool) {
        let g = geometry(for: item)
        let isNew = selectedID != item.id
        selectedID = item.id
        scrubIndex = nil
        scrubCoordinate = nil
        withAnimation(Theme.spring) {
            camera = .camera(cameraFraming(g, skiDay: skiDay))
        }
        if item.isTrip && isNew {
            animator.run(duration: 0.9) { [weak self] p in self?.drawProgress = p }
        } else if !item.isTrip {
            drawProgress = 1
        }
    }

    func expand(_ item: TimelineItem, skiDay: Bool) {
        if selectedID != item.id { select(item, skiDay: skiDay) }
        withAnimation(Theme.spring) {
            expandedID = item.id
            if detent == .peek { detent = .half }
        }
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
        var pts: [GeoPoint] = []
        for item in items {
            let g = geometry(for: item)
            pts += g.isVisit ? [g.center] : Geo.simplify(g.points, tolerance: 25)
        }
        guard !pts.isEmpty else { return }
        withAnimation(Theme.spring) {
            camera = .camera(Self.camera(fitting: pts, visibleFraction: visibleFraction, aspect: aspect,
                                         pitch: is3D ? 35 : 0, heading: 0, minimumSpan: 600))
        }
    }

    func fly(to point: GeoPoint, span: Double = 700) {
        withAnimation(Theme.spring) {
            camera = .camera(Self.camera(fitting: [point], visibleFraction: visibleFraction, aspect: aspect,
                                         pitch: is3D ? 50 : 0, heading: 0, minimumSpan: span))
        }
    }

    func scrub(to index: Int?, in geometry: RouteGeometry) {
        guard let i = index, geometry.coordinates.indices.contains(i) else {
            scrubIndex = nil
            scrubCoordinate = nil
            return
        }
        scrubIndex = i
        scrubCoordinate = geometry.coordinates[i]
    }

    private var aspect: Double {
        guard screenSize.height > 0 else { return 0.46 }
        return Double(screenSize.width / screenSize.height)
    }

    private func cameraFraming(_ g: RouteGeometry, skiDay: Bool) -> MapCamera {
        if g.isVisit {
            return Self.camera(fitting: [g.center], visibleFraction: visibleFraction, aspect: aspect,
                               pitch: is3D ? 55 : 0, heading: 0, minimumSpan: max(380, g.radius * 6))
        }
        let pts = Geo.simplify(g.points, tolerance: 8)
        let ski = g.mode.isSki || skiDay
        return Self.camera(fitting: pts, visibleFraction: visibleFraction, aspect: aspect,
                           pitch: ski ? 62 : (is3D ? 45 : 0), heading: ski ? g.bearing : 0,
                           minimumSpan: ski ? 500 : 350)
    }

    /// A camera that shows `points` inside the part of the screen above the sheet.
    static func camera(fitting points: [GeoPoint], visibleFraction: Double, aspect: Double, pitch: Double,
                       heading: Double, minimumSpan: Double) -> MapCamera {
        guard let b = Geo.bounds(points) else {
            return MapCamera(centerCoordinate: CLLocationCoordinate2D(), distance: 2_000)
        }
        // Rotate the box into the camera's heading so width and height are measured on screen axes.
        let proj = LocalProjection(origin: b.center)
        let h = heading * .pi / 180
        var minX = 0.0, maxX = 0.0, minY = 0.0, maxY = 0.0
        for p in points {
            let (x, y) = proj.project(p)
            let rx = x * cos(h) - y * sin(h), ry = x * sin(h) + y * cos(h)
            minX = min(minX, rx); maxX = max(maxX, rx)
            minY = min(minY, ry); maxY = max(maxY, ry)
        }
        let width = max(maxX - minX, minimumSpan * aspect)
        let height = max(maxY - minY, minimumSpan * 0.6)
        let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
        let cx = midX * cos(-h) - midY * sin(-h), cy = midX * sin(-h) + midY * cos(-h)
        let mid = proj.unproject(x: cx, y: cy)
        // Ground height the whole screen must show so the box fits the visible part, with margins.
        let screenGround = max(height / visibleFraction, width / max(0.3, aspect)) * 1.35
        let tilt = cos(min(70, pitch) * .pi / 180)
        let distance = screenGround * (0.9 + 0.35 * (1 - tilt))
        // Push the centre towards the sheet so the box sits in the middle of the visible part.
        let offset = (0.5 - visibleFraction / 2) * screenGround * (0.75 + 0.25 * tilt)
        let center = Geo.destination(from: mid, distance: offset, bearing: heading + 180)
        return MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
                         distance: distance, heading: heading, pitch: pitch)
    }
}
