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

/// Route memory: a mode the person picked for a leg becomes a strong prior for frames that later move along the
/// same path, in either direction, at a speed that mode allows.
///
/// The prior is capped and fades with age, so it tips close calls (train vs. car, train vs. bicycle) without
/// overruling evidence that clearly says otherwise: a remembered train leg never makes a walk a train, because
/// frames at walking pace are not eligible for a train prior.
struct RouteMemory: Sendable {
    /// Maximum points kept per path.
    static let signaturePoints = 160
    /// A frame this close to a remembered path is on it (metres).
    static let corridor = 60.0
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

    /// Records a correction. An existing entry for the same leg (either direction) takes the new mode and one
    /// more hit; otherwise a new entry is added. Returns the new list and the entry that changed.
    static func learn(_ entries: [RouteMemoryEntry], path raw: [GeoPoint], mode: TransportMode,
                      duration: TimeInterval, now: Date, label: String? = nil)
        -> (entries: [RouteMemoryEntry], entry: RouteMemoryEntry)? {
        let path = signature(raw)
        let length = Geo.pathLength(path)
        guard path.count >= 2, length >= 150, mode != .unknown else { return nil }
        var out = entries
        let speed = duration > 0 ? length / duration : 0
        if let i = out.firstIndex(where: { e in
            let ratio = e.distance > 0 ? length / e.distance : 0
            return ratio > 0.65 && ratio < 1.55 && pathDistance(e.path, path) <= sameLegDistance
        }) {
            var e = out[i]
            // A new mode resets the count: the person changed their mind about this leg.
            e.hitCount = e.mode == mode ? e.hitCount + 1 : 1
            e.mode = mode
            e.lastUsed = now
            e.typicalDuration = (e.typicalDuration + duration) / 2
            e.typicalSpeed = (e.typicalSpeed + speed) / 2
            if let label { e.label = label }
            out[i] = e
            return (out, e)
        }
        let e = RouteMemoryEntry(id: UUID(), mode: mode, path: path, distance: length, typicalDuration: duration,
                                 typicalSpeed: speed, hitCount: 1, createdAt: now, lastUsed: now, label: label)
        out.append(e)
        return (out, e)
    }

    /// Whether a frame moving at `speed` (m/s, a high percentile) can belong to `mode` at all.
    static func plausible(_ mode: TransportMode, speed v: Double) -> Bool {
        switch mode {
        case .walking: return v <= 2.7
        case .running: return v >= 1.6 && v <= 6.8
        case .cycling: return v >= 1.4 && v <= 14
        case .driving, .bus: return v >= 2.5 && v <= 50
        case .train, .subway: return v >= 3 && v <= 95
        case .airplane: return v >= 35
        case .skiing, .lift, .unknown: return false
        }
    }

    /// Extra support per mode for a decoder frame at `point` moving at `speed`.
    func prior(at point: GeoPoint, speed: Double, now: Date) -> [TransportMode: Double] {
        guard !indexed.isEmpty else { return [:] }
        var out: [TransportMode: Double] = [:]
        for item in indexed where Self.plausible(item.entry.mode, speed: speed) {
            let p = item.projection.project(point)
            guard p.x >= item.minX, p.x <= item.maxX, p.y >= item.minY, p.y <= item.maxY else { continue }
            guard Self.distance(p, to: item.xy) <= Self.corridor else { continue }
            let e = item.entry
            let age = max(0, now.timeIntervalSince(e.lastUsed))
            let fade = pow(0.5, age / Self.halfLife)
            let weight = min(Self.maximumPrior, 0.9 * (1 + log(Double(max(1, e.hitCount))))) * fade
            out[e.mode] = max(out[e.mode] ?? 0, weight)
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
