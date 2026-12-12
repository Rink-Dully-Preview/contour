import Foundation

/// How hard the GPS works. The engine moves between these on its own.
enum PowerState: String, Codable, CaseIterable, Sendable {
    /// Stationary: GPS off. Woken by a visit departure, a significant change or leaving the stay's region.
    case sleeping
    /// Probably stationary: coarse fixes only, ready to fall asleep or wake up.
    case idle
    /// Moving: precise fixes.
    case active
    /// Moving fast or on a mountain: the most precise fixes, smallest distance filter.
    case precision

    var title: String {
        switch self {
        case .sleeping: return "Asleep"
        case .idle: return "Idle"
        case .active: return "Active"
        case .precision: return "Precision"
        }
    }
}

/// Location-manager settings for a power state, without CoreLocation types so it stays testable.
struct PowerConfig: Equatable, Sendable {
    enum Accuracy: String, Sendable { case navigation, best, tenMeters, hundredMeters, kilometer }

    var accuracy: Accuracy
    var distanceFilter: Double
    var standardUpdates: Bool
    /// Radius of the region that wakes the engine when left; nil when not sleeping.
    var wakeRegionRadius: Double?
}

/// The adaptive power engine's state machine.
///
/// Stay within 40 m for 2 minutes and it idles; stay 6 minutes and it sleeps (GPS off, relying on CLVisit,
/// significant changes and a wake region). Moving more than 60 m from the anchor, or CoreMotion reporting
/// steady movement, wakes it straight to active; sustained speed above 9 m/s (or a ski run) goes to precision.
struct PowerPolicy: Sendable {
    var idleAfter: TimeInterval = 120
    var sleepAfter: TimeInterval = 360
    var anchorRadius = 40.0
    var wakeDistance = 60.0
    var precisionSpeed = 9.0

    private(set) var state: PowerState = .active
    private(set) var anchor: GeoPoint?
    private(set) var anchorSince: Date?
    private var fastSince: Date?

    init() {}

    static func config(for state: PowerState, lowPower: Bool) -> PowerConfig {
        switch state {
        case .sleeping:
            return PowerConfig(accuracy: .kilometer, distanceFilter: 500, standardUpdates: false, wakeRegionRadius: 120)
        case .idle:
            return PowerConfig(accuracy: .hundredMeters, distanceFilter: 40, standardUpdates: true, wakeRegionRadius: nil)
        case .active:
            return lowPower
                ? PowerConfig(accuracy: .tenMeters, distanceFilter: 20, standardUpdates: true, wakeRegionRadius: nil)
                : PowerConfig(accuracy: .best, distanceFilter: 8, standardUpdates: true, wakeRegionRadius: nil)
        case .precision:
            return lowPower
                ? PowerConfig(accuracy: .best, distanceFilter: 10, standardUpdates: true, wakeRegionRadius: nil)
                : PowerConfig(accuracy: .navigation, distanceFilter: 5, standardUpdates: true, wakeRegionRadius: nil)
        }
    }

    /// Feeds one filtered fix. Returns the new state when it changed.
    mutating func observe(_ sample: GeoSample) -> PowerState? {
        let previous = state
        let moving = sample.speed > 1.2
            || ([.walking, .running, .cycling, .automotive].contains(sample.motion) && sample.motionConfidence >= 0.5)
        if let a = anchor, let since = anchorSince {
            let d = Geo.distance(a, sample.point)
            if d > max(wakeDistance, sample.horizontalAccuracy) || (moving && d > anchorRadius) {
                reanchor(at: sample)
                state = .active
            } else if !moving || d <= anchorRadius {
                let still = sample.timestamp.timeIntervalSince(since)
                if still >= sleepAfter {
                    state = .sleeping
                } else if still >= idleAfter {
                    state = .idle
                }
            }
        } else {
            reanchor(at: sample)
        }

        if state == .active || state == .precision {
            if sample.speed >= precisionSpeed {
                if fastSince == nil { fastSince = sample.timestamp }
                if let f = fastSince, sample.timestamp.timeIntervalSince(f) >= 20 { state = .precision }
            } else {
                fastSince = nil
                if state == .precision && sample.speed < precisionSpeed * 0.6 { state = .active }
            }
        }
        return state == previous ? nil : state
    }

    /// A wake event (left the region, visit ended, significant change, motion started).
    mutating func wake(at sample: GeoSample?) -> PowerState? {
        let previous = state
        state = .active
        if let s = sample { reanchor(at: s) } else { anchorSince = nil; anchor = nil }
        return state == previous ? nil : state
    }

    private mutating func reanchor(at sample: GeoSample) {
        anchor = sample.point
        anchorSince = sample.timestamp
    }
}
