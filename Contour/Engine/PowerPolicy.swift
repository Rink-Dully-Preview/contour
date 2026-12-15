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
    enum Accuracy: String, Sendable { case navigation, best, tenMeters, hundredMeters, kilometer, threeKilometers }

    var accuracy: Accuracy
    var distanceFilter: Double
    var standardUpdates: Bool
    /// Radius of the region that wakes the engine when left; nil when not sleeping.
    var wakeRegionRadius: Double?
}

/// The adaptive power engine's state machine.
///
/// Stay within 40 m for 2 minutes and it idles; stay 6 minutes (15 near a station, where people wait for trains)
/// and it sleeps: precise GPS off, but coarse cell/Wi-Fi updates keep running so the app is never suspended,
/// and CoreMotion, `CLVisit` departures, significant changes or leaving the wake region bring it straight back.
/// Moving more than 60 m from the anchor (more when the fix itself is vague, so indoor drift does not wake it),
/// or CoreMotion reporting steady movement, wakes it to active; sustained speed above 9 m/s goes to precision.
/// It does not sleep in a vehicle: never while CoreMotion says "automotive", and, because a train held at a signal
/// or a bus at a terminus is usually reported as "stationary", only after the longer station delay once a ride
/// was seen, unless the person has walked since.
struct PowerPolicy: Sendable {
    var idleAfter: TimeInterval = 120
    var sleepAfter: TimeInterval = 360
    var sleepAfterNearTransit: TimeInterval = 900
    var anchorRadius = 40.0
    var wakeDistance = 60.0
    var precisionSpeed = 9.0

    private(set) var state: PowerState = .active
    private(set) var anchor: GeoPoint?
    private(set) var anchorSince: Date?
    private var fastSince: Date?
    private var inVehicle = false
    /// The last sign of a ride (an automotive hint or vehicle speed) that no walking has followed yet.
    private var lastRide: Date?
    private var nearTransit = false

    init() {}

    static func config(for state: PowerState, lowPower: Bool) -> PowerConfig {
        switch state {
        case .sleeping:
            // Coarse updates stay on: they cost little, keep the app running in the background (so motion and
            // wake events are handled at once), and need no GPS.
            return PowerConfig(accuracy: .threeKilometers, distanceFilter: 1_000, standardUpdates: true,
                               wakeRegionRadius: 120)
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

    private static func isMovingHint(_ hint: MotionHint, _ confidence: Double) -> Bool {
        [.walking, .running, .cycling, .automotive].contains(hint) && confidence >= 0.5
    }

    /// Feeds one filtered fix. `nearTransit` says the fix is near a rail station or bus stop. Returns the new
    /// state when it changed.
    mutating func observe(_ sample: GeoSample, nearTransit: Bool = false) -> PowerState? {
        let previous = state
        let hinted = Self.isMovingHint(sample.motion, sample.motionConfidence)
        let moving = (sample.speed > 1.2 && sample.motion != .stationary) || hinted
        note(sample.motion, sample.motionConfidence, speed: sample.speed, at: sample.timestamp)
        if let a = anchor, anchorSince != nil {
            let d = Geo.distance(a, sample.point)
            // A vague fix has to land well outside its own error before it counts as having moved.
            let reach = max(wakeDistance, 1.5 * sample.horizontalAccuracy)
            if d > reach || (moving && d > anchorRadius) {
                reanchor(at: sample, nearTransit: nearTransit)
                state = .active
            } else {
                advance(to: sample.timestamp)
            }
        } else {
            reanchor(at: sample, nearTransit: nearTransit)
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

    /// The clock moved on without a fix (an idle phone's distance filter holds them back while still).
    mutating func tick(now: Date) -> PowerState? {
        let previous = state
        guard anchorSince != nil, state == .idle || state == .active else { return nil }
        advance(to: now)
        return state == previous ? nil : state
    }

    /// CoreMotion changed its mind. Steady movement wakes a sleeping or idle engine at once.
    mutating func motion(_ hint: MotionHint, confidence: Double, at date: Date) -> PowerState? {
        note(hint, confidence, speed: 0, at: date)
        guard (state == .sleeping || state == .idle), Self.isMovingHint(hint, confidence), confidence >= 0.7 else {
            return nil
        }
        let previous = state
        state = .active
        anchorSince = date
        return state == previous ? nil : state
    }

    /// A wake event (left the region, visit ended, significant change, motion started).
    mutating func wake(at sample: GeoSample?) -> PowerState? {
        let previous = state
        state = .active
        if let s = sample { reanchor(at: s, nearTransit: false) } else { anchorSince = nil; anchor = nil }
        return state == previous ? nil : state
    }

    /// Keeps track of riding: in a vehicle right now, and whether a ride was seen that no walking has followed.
    private mutating func note(_ hint: MotionHint, _ confidence: Double, speed: Double, at date: Date) {
        inVehicle = hint == .automotive && confidence >= 0.5
        if inVehicle || speed >= precisionSpeed {
            lastRide = date
        } else if (hint == .walking || hint == .running) && confidence >= 0.5 {
            lastRide = nil
        }
    }

    private mutating func advance(to now: Date) {
        guard let since = anchorSince else { return }
        let still = now.timeIntervalSince(since)
        // Probably still on board: wait as long as on a platform, so a hold does not cost the start of the ride.
        let sleepDelay = nearTransit || lastRide != nil ? sleepAfterNearTransit : sleepAfter
        if still >= sleepDelay && !inVehicle {
            state = .sleeping
            lastRide = nil
        } else if still >= idleAfter && state != .sleeping {
            state = .idle
        }
    }

    private mutating func reanchor(at sample: GeoSample, nearTransit: Bool) {
        anchor = sample.point
        anchorSince = sample.timestamp
        self.nearTransit = nearTransit
    }
}
