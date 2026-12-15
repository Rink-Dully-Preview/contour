import Foundation

/// One remembered correction: "this leg, in either direction, is a train".
struct RouteMemoryEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var mode: TransportMode
    /// The leg's simplified path (`RouteMemory.signature`).
    var path: [GeoPoint]
    var distance: Double
    var typicalDuration: TimeInterval
    var typicalSpeed: Double
    var hitCount: Int
    var createdAt: Date
    var lastUsed: Date
    var label: String?
}

/// Route memory: a mode the person picked for a leg becomes a prior for frames that later move along the same
/// path, in either direction, at a speed that mode and that leg allow.
///
/// The prior is bounded and fades with age. It multiplies the remembered mode's own evidence, so it tips close
/// calls and cannot relabel a ride whose speed or behaviour does not fit: a bicycle, a run or a car on a road
/// where a bus ride was remembered stays what it is. Only a remembered train leg can overrule the car and the
/// bus along its own track (`ModeDecoder`), because nothing else runs on rails.
struct RouteMemory: Sendable {
    /// Maximum points kept per path.
    static let signaturePoints = 160
    /// A frame this close to a remembered path is on it (metres). Narrow on purpose: the street beside a
    /// remembered track is not the track.
    static let corridor = 35.0
    /// A silence is a remembered leg again when its two ends are this close to the leg's ends (metres): station
    /// exits differ, and the first fix above ground is vague.
    static let endTolerance = 150.0
    /// Two corrections are the same leg when their paths stay this close on average (metres).
    static let sameLegDistance = 110.0
    static let halfLife: TimeInterval = 180 * 86_400
    static let maximumPrior = 1.6
    /// Quantised start and end cells (~100 m), for a quick key and for display.
    static let cellSize = 100.0

    private struct Indexed: Sendable {
        let entry: RouteMemoryEntry
        let projection: LocalProjection
        let xy: [(x: Double, y: Double)]
        let minX: Double, maxX: Double, minY: Double, maxY: Double
    }

    let entries: [RouteMemoryEntry]
    private let indexed: [Indexed]

    init(entries: [RouteMemoryEntry]) {
        self.entries = entries
        indexed = entries.compactMap { e in
            guard e.path.count >= 2, e.mode != .unknown else { return nil }
            let proj = LocalProjection(origin: e.path[0])
            let xy = e.path.map { proj.project($0) }
            return Indexed(entry: e, projection: proj, xy: xy,
                           minX: xy.map(\.x).min()! - Self.corridor, maxX: xy.map(\.x).max()! + Self.corridor,
                           minY: xy.map(\.y).min()! - Self.corridor, maxY: xy.map(\.y).max()! + Self.corridor)
        }
    }

    var isEmpty: Bool { indexed.isEmpty }

    static func cell(_ p: GeoPoint) -> String {
        let lat = Int((p.latitude * Geo.metersPerDegreeLatitude / cellSize).rounded(.down))
        let lon = Int((p.longitude * Geo.metersPerDegreeLongitude(at: p.latitude) / cellSize).rounded(.down))
        return "\(lat):\(lon)"
    }

    /// The path kept for a leg: Douglas–Peucker at 12 m (more if needed to stay under `signaturePoints`).
    static func signature(_ points: [GeoPoint]) -> [GeoPoint] {
        guard points.count > 2 else { return points }
        var tolerance = 12.0
        var out = Geo.simplify(points, tolerance: tolerance)
        while out.count > signaturePoints {
            tolerance *= 1.6
            out = Geo.simplify(points, tolerance: tolerance)
        }
        return out
    }

    /// Mean distance between two paths sampled at the same 32 fractions of their length, whichever direction
    /// matches better. Small when two legs follow the same route.
    static func pathDistance(_ a: [GeoPoint], _ b: [GeoPoint]) -> Double {
        guard a.count >= 2, b.count >= 2 else { return .infinity }
        let ca = Geo.cumulativeDistances(a), cb = Geo.cumulativeDistances(b)
        let n = 32
        let pa = (0...n).compactMap { Geo.point(along: a, cumulative: ca, at: Double($0) / Double(n)) }
        let pb = (0...n).compactMap { Geo.point(along: b, cumulative: cb, at: Double($0) / Double(n)) }
        guard pa.count == pb.count, !pa.isEmpty else { return .infinity }
        let forward = zip(pa, pb).map { Geo.distance($0, $1) }.reduce(0, +) / Double(pa.count)
        let backward = zip(pa, pb.reversed()).map { Geo.distance($0, $1) }.reduce(0, +) / Double(pa.count)
        return min(forward, backward)
    }

    /// Records a correction. An existing entry for the same leg (either direction) and mode gets one more hit;
    /// otherwise a new entry is added, and an entry for the same leg with another mode loses a hit (it goes
    /// when it has none left), so a leg can be remembered both ways (a train line beside a road) and the
    /// evidence decides between them. Returns the new list and the entry that changed.
    static func learn(_ entries: [RouteMemoryEntry], path raw: [GeoPoint], mode: TransportMode,
                      duration: TimeInterval, now: Date, label: String? = nil)
        -> (entries: [RouteMemoryEntry], entry: RouteMemoryEntry)? {
        let path = signature(raw)
        let length = Geo.pathLength(path)
        guard path.count >= 2, length >= 150, mode != .unknown else { return nil }
        var out = entries
        let speed = duration > 0 ? length / duration : 0
        func sameLeg(_ e: RouteMemoryEntry) -> Bool {
            let ratio = e.distance > 0 ? length / e.distance : 0
            return ratio > 0.65 && ratio < 1.55 && pathDistance(e.path, path) <= sameLegDistance
        }
        if let i = out.firstIndex(where: { $0.mode == mode && sameLeg($0) }) {
            var e = out[i]
            e.hitCount += 1
            e.lastUsed = now
            e.typicalDuration = (e.typicalDuration + duration) / 2
            e.typicalSpeed = (e.typicalSpeed + speed) / 2
            if let label { e.label = label }
            out[i] = e
            return (out, e)
        }
        // The person changed their mind about this leg: the other mode counts for less.
        for i in out.indices.reversed() where out[i].mode != mode && sameLeg(out[i]) {
            out[i].hitCount -= 1
            if out[i].hitCount <= 0 { out.remove(at: i) }
        }
        let e = RouteMemoryEntry(id: UUID(), mode: mode, path: path, distance: length, typicalDuration: duration,
                                 typicalSpeed: speed, hitCount: 1, createdAt: now, lastUsed: now, label: label)
        out.append(e)
        return (out, e)
    }

    /// How much of the prior a frame moving at `speed` (m/s, a high percentile) gets for `mode`: none when the
    /// speed rules the mode out, and a little less while stopped (a train at a station, but also a person on the
    /// platform). Walking pace never gets a vehicle prior, so a remembered train leg never makes a walk a train,
    /// and running pace never gets a bus or a car prior.
    static func eligibility(_ mode: TransportMode, speed v: Double) -> Double {
        switch mode {
        case .walking: return v <= 2.7 ? 1 : 0
        case .running: return v >= 1.6 && v <= 6.8 ? 1 : 0
        case .cycling: return v >= 2.5 && v <= 14 ? 1 : 0
        case .driving, .bus: return v < 0.6 ? 0.6 : v >= 4 && v <= 50 ? 1 : 0
        case .train, .subway: return v < 0.6 ? 0.6 : v >= 4 && v <= 95 ? 1 : 0
        case .airplane: return v >= 35 ? 1 : 0
        case .skiing, .lift, .unknown: return 0
        }
    }

    /// Whether a frame's speed fits the remembered leg's own pace (its average, stops included): between half
    /// and three times it, or standing still. A bicycle does not ride a remembered train leg at train pace.
    static func fits(_ entry: RouteMemoryEntry, speed v: Double) -> Bool {
        guard entry.typicalSpeed > 0, v >= 0.6 else { return true }
        return v >= 0.5 * entry.typicalSpeed && v <= 3 * entry.typicalSpeed
    }

    private func weight(_ e: RouteMemoryEntry, now: Date) -> Double {
        let age = max(0, now.timeIntervalSince(e.lastUsed))
        let fade = pow(0.5, age / Self.halfLife)
        return min(Self.maximumPrior, 0.9 * (1 + log(Double(max(1, e.hitCount))))) * fade
    }

    /// Extra support per mode for a decoder frame at `point` moving at `speed`.
    func prior(at point: GeoPoint, speed: Double, now: Date) -> [TransportMode: Double] {
        guard !indexed.isEmpty else { return [:] }
        var out: [TransportMode: Double] = [:]
        for item in indexed {
            let e = item.entry
            let eligible = Self.eligibility(e.mode, speed: speed)
            guard eligible > 0, Self.fits(e, speed: speed) else { continue }
            let p = item.projection.project(point)
            guard p.x >= item.minX, p.x <= item.maxX, p.y >= item.minY, p.y <= item.maxY else { continue }
            guard Self.distance(p, to: item.xy) <= Self.corridor else { continue }
            out[e.mode] = max(out[e.mode] ?? 0, weight(e, now: now) * eligible)
        }
        return out
    }

    /// Support per mode for a silence (no fixes) from `a` to `b` covered at `speed`: a remembered leg whose two
    /// ends are the silence's ends, in either direction, at a pace that leg allows. This is how a commute fixed
    /// once to "subway" is a subway again the next day.
    func prior(silentFrom a: GeoPoint, to b: GeoPoint, speed: Double, now: Date) -> [TransportMode: Double] {
        var out: [TransportMode: Double] = [:]
        for item in indexed {
            let e = item.entry
            guard let first = e.path.first, let last = e.path.last else { continue }
            guard Self.eligibility(e.mode, speed: speed) > 0, Self.fits(e, speed: speed) else { continue }
            let forward = max(Geo.distance(a, first), Geo.distance(b, last))
            let backward = max(Geo.distance(a, last), Geo.distance(b, first))
            guard min(forward, backward) <= Self.endTolerance else { continue }
            out[e.mode] = max(out[e.mode] ?? 0, weight(e, now: now))
        }
        return out
    }

    private static func distance(_ p: (x: Double, y: Double), to path: [(x: Double, y: Double)]) -> Double {
        var best = Double.infinity
        for i in 1..<path.count {
            let a = path[i - 1], b = path[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? Stats.clamp(((p.x - a.x) * dx + (p.y - a.y) * dy) / len2, 0, 1) : 0
            best = min(best, hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy)))
        }
        return best
    }
}
