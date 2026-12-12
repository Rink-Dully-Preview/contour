import CoreLocation
import Foundation
import os

/// Always-on location with an adaptive power engine.
///
/// Moving: precise GPS (`kCLLocationAccuracyBest`, or best-for-navigation when fast) with a small distance filter.
/// Still for a couple of minutes: coarse fixes. Still for longer: "sleep mode", standard updates off, woken by
/// `CLVisit` departures, significant location changes or leaving a 120 m region around the stay.
@MainActor
final class LocationEngine: NSObject, CLLocationManagerDelegate {
    static let wakeRegionID = "contour.wake"

    var onLocations: (@MainActor ([CLLocation]) -> Void)?
    var onVisit: (@MainActor (CLVisit) -> Void)?
    var onAuthorizationChange: (@MainActor (CLAuthorizationStatus) -> Void)?
    var onPowerStateChange: (@MainActor (PowerState) -> Void)?

    private let manager = CLLocationManager()
    private let log = Logger(subsystem: "app.contour", category: "location")
    private(set) var policy = PowerPolicy()
    private(set) var isRunning = false
    private(set) var powerState: PowerState = .active
    /// Set when tracking is wanted; authorization changes resume it.
    private var wantsTracking = false

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .other
        manager.pausesLocationUpdatesAutomatically = false
    }

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }
    var hasAlways: Bool { manager.authorizationStatus == .authorizedAlways }
    var isAuthorized: Bool {
        manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
    }

    /// When In Use first, then the upgrade to Always (iOS asks for them in that order).
    func requestAuthorization() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    func start() {
        wantsTracking = true
        guard isAuthorized else {
            requestAuthorization()
            return
        }
        guard !isRunning else { return }
        isRunning = true
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = false
        manager.startMonitoringVisits()
        manager.startMonitoringSignificantLocationChanges()
        apply(.active)
        log.info("tracking started")
    }

    func stop() {
        wantsTracking = false
        isRunning = false
        manager.stopUpdatingLocation()
        manager.stopMonitoringVisits()
        manager.stopMonitoringSignificantLocationChanges()
        clearWakeRegion()
        log.info("tracking stopped")
    }

    /// Feed every filtered fix back so the power engine can decide how hard the GPS works.
    func observe(filtered sample: GeoSample) {
        guard isRunning, let next = policy.observe(sample) else { return }
        apply(next)
    }

    func wake(at sample: GeoSample? = nil) {
        guard isRunning else { return }
        if let next = policy.wake(at: sample) { apply(next) } else if powerState == .sleeping { apply(.active) }
    }

    private func apply(_ state: PowerState) {
        powerState = state
        let config = PowerPolicy.config(for: state, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        manager.desiredAccuracy = accuracy(config.accuracy)
        manager.distanceFilter = config.distanceFilter
        if config.standardUpdates {
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
        }
        if let radius = config.wakeRegionRadius, let anchor = policy.anchor {
            monitorWakeRegion(center: anchor, radius: radius)
        } else {
            clearWakeRegion()
        }
        log.info("power state \(state.rawValue, privacy: .public)")
        onPowerStateChange?(state)
    }

    private func accuracy(_ a: PowerConfig.Accuracy) -> CLLocationAccuracy {
        switch a {
        case .navigation: return kCLLocationAccuracyBestForNavigation
        case .best: return kCLLocationAccuracyBest
        case .tenMeters: return kCLLocationAccuracyNearestTenMeters
        case .hundredMeters: return kCLLocationAccuracyHundredMeters
        case .kilometer: return kCLLocationAccuracyKilometer
        }
    }

    private func monitorWakeRegion(center: GeoPoint, radius: Double) {
        clearWakeRegion()
        guard CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else { return }
        let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
                                      radius: min(radius, manager.maximumRegionMonitoringDistance),
                                      identifier: Self.wakeRegionID)
        region.notifyOnEntry = false
        region.notifyOnExit = true
        manager.startMonitoring(for: region)
    }

    private func clearWakeRegion() {
        for region in manager.monitoredRegions where region.identifier == Self.wakeRegionID {
            manager.stopMonitoring(for: region)
        }
    }

    // MARK: CLLocationManagerDelegate (delivered on the main thread, where the manager was made)

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            self.onLocations?(locations)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        MainActor.assumeIsolated {
            if visit.departureDate != .distantFuture { self.wake() }
            self.onVisit?(visit)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        MainActor.assumeIsolated {
            if region.identifier == Self.wakeRegionID { self.wake() }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            let status = manager.authorizationStatus
            self.onAuthorizationChange?(status)
            if self.wantsTracking && !self.isRunning && self.isAuthorized { self.start() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            self.log.error("location error: \(error.localizedDescription, privacy: .public)")
        }
    }
}
