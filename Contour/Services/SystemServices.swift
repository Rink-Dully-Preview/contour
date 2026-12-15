import BackgroundTasks
import Foundation
import MapKit
import WidgetKit

/// UserDefaults keys and launch arguments.
enum AppSettings {
    static let trackingEnabled = "contour.tracking.enabled"
    static let demoMode = "ContourDemo"
    static let screen = "ContourScreen"
    static let exportFrequency = "contour.export.frequency"
    static let exportBookmark = "contour.export.bookmark"
    static let lastExport = "contour.export.last"
    static let healthRequested = "contour.health.requested"
    static let fogVisible = "contour.fog.visible"
    static let onboarded = "contour.onboarded"
}

/// Rail and subway stations near trip ends, from MapKit, cached by ~2.4 km tile. The classifier uses distance to the
/// nearest station to tell trains from cars.
@MainActor
final class TransitStationIndex {
    private var tiles: [UInt64: [GeoPoint]] = [:] {
        didSet { changed() }
    }
    private var inFlight = Set<UInt64>()
    var seeded: [GeoPoint] = [] {
        didSet { changed() }
    }
    /// Goes up whenever the known stations change, so anything built from them knows to renew.
    private(set) var revision = 0
    /// Every known station in one list, made once per change (HY-23: not on every location fix).
    private var flattened: [GeoPoint]?

    private func changed() {
        revision += 1
        flattened = nil
    }

    private var stations: [GeoPoint] {
        if let flattened { return flattened }
        let all = seeded + tiles.values.flatMap { $0 }
        flattened = all
        return all
    }

    /// Metres to the nearest station MapKit found, nil when none is known.
    func distance(to point: GeoPoint) -> Double? {
        TransitStationIndex.nearest(stations, to: point)
    }

    private nonisolated static func nearest(_ stations: [GeoPoint], to point: GeoPoint) -> Double? {
        var best: Double?
        for station in stations {
            let d = Geo.distance(station, point)
            if best.map({ d < $0 }) ?? true { best = d }
        }
        return best
    }

    /// A snapshot the pure classifier can use without touching the main actor.
    func classifierContext() -> ClassifierContext {
        let known = stations
        guard !known.isEmpty else { return ClassifierContext() }
        return ClassifierContext(stationDistance: { p in TransitStationIndex.nearest(known, to: p) })
    }

    func prefetch(around point: GeoPoint) async {
        let key = FogGrid.key(for: point, zoom: 14)
        guard tiles[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        let request = MKLocalPointsOfInterestRequest(
            center: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude), radius: 1_500)
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
        guard let response = try? await MKLocalSearch(request: request).start() else { return }
        tiles[key] = response.mapItems.map {
            GeoPoint($0.placemark.coordinate.latitude, $0.placemark.coordinate.longitude)
        }
    }
}

/// Publishes the current place and activity to the Home and Lock Screen widgets.
@MainActor
enum WidgetBridge {
    private static var last: WidgetSnapshot?
    private static var lastReload = Date.distantPast

    static func publish(_ snapshot: WidgetSnapshot) {
        if let l = last, l.sameContent(as: snapshot), Date().timeIntervalSince(lastReload) < 900 { return }
        let important = last.map { $0.placeName != snapshot.placeName || $0.modeRaw != snapshot.modeRaw } ?? true
        WidgetStore.save(snapshot)
        last = snapshot
        if important || Date().timeIntervalSince(lastReload) > 300 {
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetStore.widgetKind)
            lastReload = Date()
        }
    }
}

/// Background refresh: re-segments the tail, runs a due export and refreshes the widget even if no fix arrived.
enum BackgroundRefresh {
    static var identifier: String { (Bundle.main.bundleIdentifier ?? "app.contour.ios") + ".refresh" }

    @MainActor
    static func register(_ work: @escaping @MainActor () -> Void) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                work()
                schedule()
                task.setTaskCompleted(success: true)
            }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date().addingTimeInterval(2 * 3_600)
        try? BGTaskScheduler.shared.submit(request)
    }
}
