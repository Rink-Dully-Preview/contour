import Foundation

/// Summary numbers for one visit or trip.
struct ItemStats: Codable, Equatable, Sendable {
    var distance: Double = 0
    var duration: TimeInterval = 0
    var elevationGain: Double = 0
    var elevationLoss: Double = 0
    var maxSpeed: Double = 0
    var averageSpeed: Double = 0
    var minAltitude: Double = 0
    var maxAltitude: Double = 0

    /// - Parameter leadIn: where the item started from (the previous item's last fix), so a trip's distance
    ///   includes the stretch from the visit it left, and a silent subway leg still has its length.
    ///   `leadOut` is where the line ends when that is not its last fix: where a leg without fixes came back
    ///   up, or the place an unrecorded arrival ended at.
    ///   `isVisit`: a visit has no distance. Its fixes drift around one spot, and their path (kilometres over
    ///   a day indoors) is noise, not movement.
    static func compute(samples: [GeoSample], start: Date, end: Date, leadIn: GeoPoint? = nil,
                        leadOut: GeoPoint? = nil, isVisit: Bool = false) -> ItemStats {
        var s = ItemStats()
        s.duration = max(0, end.timeIntervalSince(start))
        if !isVisit {
            if let first = samples.first, let last = samples.last {
                s.distance = travelled(samples)
                if let lead = leadIn { s.distance += Geo.distance(lead, first.point) }
                if let out = leadOut { s.distance += Geo.distance(last.point, out) }
            } else if let lead = leadIn, let out = leadOut {
                s.distance = Geo.distance(lead, out)
            }
        }
        s.averageSpeed = s.duration > 0 ? s.distance / s.duration : 0

        let speeds = samples.map { max(0, $0.speed) }
        if speeds.count >= 3 {
            // A three-point median removes single-fix spikes before taking the maximum.
            var filtered: [Double] = []
            for i in 1..<(speeds.count - 1) {
                filtered.append([speeds[i - 1], speeds[i], speeds[i + 1]].sorted()[1])
            }
            s.maxSpeed = filtered.max() ?? 0
        } else {
            s.maxSpeed = speeds.max() ?? 0
        }

        // Fixes without a measured altitude (AP-14) would read as sea level: a phantom climb and "0 m".
        let alts = samples.filter(\.hasAltitude).map(\.altitude)
        s.minAltitude = alts.min() ?? 0
        s.maxAltitude = alts.max() ?? 0
        let (gain, loss) = elevationChange(alts, threshold: 3)
        s.elevationGain = gain
        s.elevationLoss = loss
        return s
    }

    /// Metres travelled along the fixes, as an odometer would count them: speed times time between fixes that
    /// both have a speed (the filter's, fused from Doppler), the straight hop across silences and fixes without
    /// one. The path through the fixes themselves also measures their jitter: with no course to fuse it reads
    /// 20 % long on a street and more than double between tall buildings.
    static func travelled(_ samples: [GeoSample]) -> Double {
        guard samples.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<samples.count {
            let a = samples[i - 1], b = samples[i]
            let dt = b.timestamp.timeIntervalSince(a.timestamp)
            let hop = Geo.distance(a, b)
            guard a.speed >= 0, b.speed >= 0, a.speed.isFinite, b.speed.isFinite, dt > 0, dt <= 30 else {
                total += hop
                continue
            }
            // Never less than the fixes moved beyond their own error: a speed stuck at zero must not hide a ride.
            let beyondError = hop - max(0, a.horizontalAccuracy) - max(0, b.horizontalAccuracy)
            total += max((a.speed + b.speed) / 2 * dt, beyondError)
        }
        return total
    }

    /// Climb and descent with hysteresis, so sensor noise does not add up to phantom metres.
    static func elevationChange(_ altitudes: [Double], threshold: Double) -> (gain: Double, loss: Double) {
        guard var reference = altitudes.first else { return (0, 0) }
        var gain = 0.0, loss = 0.0
        for a in altitudes.dropFirst() {
            let d = a - reference
            if d >= threshold {
                gain += d
                reference = a
            } else if d <= -threshold {
                loss += -d
                reference = a
            }
        }
        return (gain, loss)
    }
}

/// Display formatting shared by the app and the widget. Numbers are meant for SF Mono.
///
/// The numbers come from stored items, some of them imported: a broken one (NaN, infinite, 1e30 m) shows as
/// `Format.missing` and never traps in an integer conversion, so the timeline always opens.
enum Format {
    static let missing = "—"

    /// The value rounded to a whole number, when it is one an `Int` can hold.
    private static func whole(_ value: Double) -> Int? { Int(exactly: value.rounded()) }

    static func distance(_ meters: Double) -> String {
        guard meters.isFinite else { return missing }
        if meters < 1_000 { return whole(meters).map { "\($0) m" } ?? missing }
        // One decimal up to 1,000 km, so a month's total reads the same in a headline and in a list.
        if meters < 1_000_000 { return String(format: "%.1f km", meters / 1_000) }
        return whole(meters / 1_000).map { "\($0) km" } ?? missing
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard let total = whole(seconds) else { return missing }
        let h = total / 3_600, m = (total % 3_600) / 60
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        if m > 0 { return "\(m) min" }
        return "\(max(0, total)) s"
    }

    static func speedKmh(_ metersPerSecond: Double) -> String {
        guard metersPerSecond.isFinite else { return missing }
        return String(format: "%.1f km/h", max(0, metersPerSecond) * 3.6)
    }

    static func elevation(_ meters: Double) -> String { whole(meters).map { "\($0) m" } ?? missing }

    /// A whole number (counts, beats per minute, kilocalories).
    static func count(_ value: Double) -> String { whole(value).map { "\($0)" } ?? missing }

    static func coordinate(_ p: GeoPoint) -> String {
        String(format: "%.5f, %.5f", p.latitude, p.longitude)
    }
}
