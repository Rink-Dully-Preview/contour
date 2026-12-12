import CoreMotion
import Foundation

/// CoreMotion's activity guess and barometric altitude.
///
/// The barometer is far steadier than GPS altitude, which is what makes ski vertical and elevation profiles usable.
/// Absolute altitude (already anchored by the system) is used when the phone has it; otherwise relative altitude is
/// anchored to good GPS fixes with a slow complementary filter.
@MainActor
final class MotionEngine {
    private let activityManager = CMMotionActivityManager()
    private let altimeter = CMAltimeter()
    private(set) var current: MotionHint = .unknown
    private(set) var confidence: Double = 0
    private(set) var isRunning = false
    private var relativeAltitude: Double?
    private var absoluteAltitude: Double?
    private var altitudeOffset: Double?

    var onActivityChange: (@MainActor (MotionHint) -> Void)?

    static var isActivityAvailable: Bool { CMMotionActivityManager.isActivityAvailable() }
    static var authorization: CMAuthorizationStatus { CMMotionActivityManager.authorizationStatus() }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        if CMMotionActivityManager.isActivityAvailable() {
            activityManager.startActivityUpdates(to: .main) { [weak self] activity in
                guard let activity else { return }
                MainActor.assumeIsolated { self?.update(activity) }
            }
        }
        if CMAltimeter.isAbsoluteAltitudeAvailable() {
            altimeter.startAbsoluteAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let altitude = data?.altitude else { return }
                MainActor.assumeIsolated { self?.absoluteAltitude = altitude }
            }
        } else if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
                guard let relative = data?.relativeAltitude.doubleValue else { return }
                MainActor.assumeIsolated { self?.relativeAltitude = relative }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        activityManager.stopActivityUpdates()
        altimeter.stopAbsoluteAltitudeUpdates()
        altimeter.stopRelativeAltitudeUpdates()
    }

    /// The best altitude to store with a GPS fix.
    func fusedAltitude(gpsAltitude: Double, verticalAccuracy: Double) -> Double {
        if let absolute = absoluteAltitude { return absolute }
        guard let relative = relativeAltitude else { return gpsAltitude }
        if verticalAccuracy > 0 && verticalAccuracy < 20 {
            let target = gpsAltitude - relative
            if let offset = altitudeOffset {
                altitudeOffset = offset + (target - offset) * 0.02
            } else {
                altitudeOffset = target
            }
        }
        return relative + (altitudeOffset ?? (gpsAltitude - relative))
    }

    private func update(_ a: CMMotionActivity) {
        let hint: MotionHint
        if a.automotive {
            hint = .automotive
        } else if a.cycling {
            hint = .cycling
        } else if a.running {
            hint = .running
        } else if a.walking {
            hint = .walking
        } else if a.stationary {
            hint = .stationary
        } else {
            hint = .unknown
        }
        switch a.confidence {
        case .high: confidence = 0.95
        case .medium: confidence = 0.7
        default: confidence = 0.4
        }
        if hint != current {
            current = hint
            onActivityChange?(hint)
        }
    }
}
