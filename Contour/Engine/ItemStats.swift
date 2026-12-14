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
    static func compute(samples: [GeoSample], start: Date, end: Date, leadIn: GeoPoint? = nil,
                        leadOut: GeoPoint? = nil) -> ItemStats {
        var s = ItemStats()
        s.duration = max(0, end.timeIntervalSince(start))
        var points = samples.map(\.point)
        if let lead = leadIn { points.insert(lead, at: 0) }
        if let out = leadOut { points.append(out) }
        s.distance = Geo.pathLength(points)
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

        let alts = samples.map(\.altitude)
        s.minAltitude = alts.min() ?? 0
        s.maxAltitude = alts.max() ?? 0
        let (gain, loss) = elevationChange(alts, threshold: 3)
        s.elevationGain = gain
        s.elevationLoss = loss
        return s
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
enum Format {
    static func distance(_ meters: Double) -> String {
        if meters < 1_000 { return "\(Int(meters.rounded())) m" }
        if meters < 100_000 { return String(format: "%.1f km", meters / 1_000) }
        return "\(Int((meters / 1_000).rounded())) km"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3_600, m = (total % 3_600) / 60
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        if m > 0 { return "\(m) min" }
        return "\(max(0, total)) s"
    }

    static func speedKmh(_ metersPerSecond: Double) -> String {
        String(format: "%.1f km/h", max(0, metersPerSecond) * 3.6)
    }

    static func elevation(_ meters: Double) -> String { "\(Int(meters.rounded())) m" }

    static func coordinate(_ p: GeoPoint) -> String {
        String(format: "%.5f, %.5f", p.latitude, p.longitude)
    }
}
