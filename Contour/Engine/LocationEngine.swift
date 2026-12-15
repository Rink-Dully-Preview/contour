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
    /// Held for the whole recording: it keeps the app eligible for location updates in the background, also
    /// with "While Using" permission, and lets a suspended app restart them.
    private var backgroundSession: CLBackgroundActivitySession?
    /// Moves the power engine on while no fixes arrive (an idle phone's distance filter holds them back).
    private var ticker: Timer?
    /// Whether a point is near a station or stop, where people wait (the engine sleeps later there).
    var isNearTransit: ((GeoPoint) -> Bool)?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .other
        manager.pausesLocationUpdatesAutomatically = false
    }

    var authorization: CLAuthorizationStatus { manager.authorizationStatus }
    var reducedAccuracy: Bool { manager.accuracyAuthorization == .reducedAccuracy }
    private var canRecord: Bool { isAuthorized && !reducedAccuracy }

    func requestPrecision() {
        guard isAuthorized, reducedAccuracy else { return }
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "TimelineRecording")
    }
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
        guard canRecord, !isRunning else { return }
        isRunning = true
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = false
        if backgroundSession == nil { backgroundSession = CLBackgroundActivitySession() }
        manager.startMonitoringVisits()
        manager.startMonitoringSignificantLocationChanges()
        apply(.active)
        startTicking()
        log.info("tracking started")
    }

    func stop() {
        wantsTracking = false
        suspend()
    }

    private func suspend() {
        isRunning = false
        manager.stopUpdatingLocation()
        manager.stopMonitoringVisits()
        manager.stopMonitoringSignificantLocationChanges()
        clearWakeRegion()
        backgroundSession?.invalidate()
        backgroundSession = nil
        ticker?.invalidate()
        ticker = nil
        log.info("tracking stopped")
    }

    /// The app came to the foreground (or was relaunched in the background): re-arm the session and the
    /// location settings for the current state. Safe to call any number of times.
    func resume() {
        guard wantsTracking else { return }
        guard canRecord else {
            if isRunning { suspend() }
            return
        }
        guard isRunning else { return start() }
        if backgroundSession == nil { backgroundSession = CLBackgroundActivitySession() }
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        apply(powerState)
        if ticker == nil { startTicking() }
    }

    /// Feed every filtered fix back so the power engine can decide how hard the GPS works.
    func observe(filtered sample: GeoSample) {
        let nearTransit = isNearTransit?(sample.point) ?? false
        guard isRunning, let next = policy.observe(sample, nearTransit: nearTransit) else { return }
        apply(next)
    }

    func wake(at sample: GeoSample? = nil) {
        guard isRunning else { return }
        if let next = policy.wake(at: sample) { apply(next) } else if powerState == .sleeping { apply(.active) }
    }

    /// CoreMotion changed its mind; steady movement wakes a sleeping engine at once.
    func motionChanged(_ hint: MotionHint, confidence: Double) {
        guard isRunning, let next = policy.motion(hint, confidence: confidence, at: Date()) else { return }
        apply(next)
    }

    private func startTicking() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, let next = self.policy.tick(now: Date()) else { return }
                self.apply(next)
            }
        }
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
        case .threeKilometers: return kCLLocationAccuracyThreeKilometers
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
            guard self.isRunning, self.canRecord else { return }
            self.onLocations?(locations)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        MainActor.assumeIsolated {
            guard self.isRunning, self.canRecord else { return }
            if visit.departureDate != .distantFuture { self.wake() }
            self.onVisit?(visit)
        }
    }

    nonisolated func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        // Pausing is switched off, but if iOS pauses anyway, start again rather than lose the rest of the trip.
        MainActor.assumeIsolated {
            self.log.notice("updates paused by the system; resuming")
            self.resume()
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
            self.resume()
            self.onAuthorizationChange?(status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            self.log.error("location error: \(error.localizedDescription, privacy: .public)")
        }
    }
}
