import Foundation

/// A rail, subway or bus line from the bundled, offline transit index (OpenStreetMap, ODbL).
struct TransitLine: Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case train, subway, tram, monorail, bus

        var mode: TransportMode {
            switch self {
            case .train, .tram, .monorail: return .train
            case .subway: return .subway
            case .bus: return .bus
            }
        }

        var isRail: Bool { self != .bus }
    }

    let id: Int
    /// English name ("Odakyu Line"); `localName` is the local one ("小田急小田原線") when known.
    let name: String
    let localName: String?
    let kind: Kind
    /// One or more polylines (branches, directions).
    let paths: [[GeoPoint]]
    let stations: [TransitStation]
    /// A route number for buses ("渋52").
    var ref: String? = nil
}

struct TransitStation: Sendable, Equatable {
    let name: String
    let localName: String?
    let point: GeoPoint
}

/// The line a trip most likely rode, with how sure the matcher is and the stations at its ends.
struct TransitMatch: Sendable, Equatable {
    var lineID: Int
    var name: String
    var kind: TransitLine.Kind
    var confidence: Double
    var from: String?
    var to: String?
}

/// The bundled transit network: lines with their geometry and stations, indexed by ~500 m tiles so a corridor
/// query only looks at nearby segments. Immutable after `init`, so it is safe to share between threads.
final class TransitNetwork: @unchecked Sendable {
    let lines: [TransitLine]

    private struct Segment {
        let line: Int
        let a: GeoPoint
        let b: GeoPoint
    }

    private static let tile = 500.0
    private var segments: [Segment] = []
    private var segmentTiles: [Int64: [Int]] = [:]
    private var stationTiles: [Int64: [(line: Int, station: Int)]] = [:]

    init(lines: [TransitLine]) {
        self.lines = lines
        for (li, line) in lines.enumerated() {
            for path in line.paths where path.count >= 2 {
                for k in 1..<path.count {
                    let index = segments.count
                    segments.append(Segment(line: li, a: path[k - 1], b: path[k]))
                    for key in Self.tiles(covering: path[k - 1], path[k]) { segmentTiles[key, default: []].append(index) }
                }
            }
            for (si, s) in line.stations.enumerated() {
                stationTiles[Self.key(s.point), default: []].append((li, si))
            }
        }
    }

    var isEmpty: Bool { lines.isEmpty }

    // MARK: Tiles

    private static func cell(_ p: GeoPoint) -> (Int64, Int64) {
        (Int64((p.latitude * Geo.metersPerDegreeLatitude / tile).rounded(.down)),
         Int64((p.longitude * Geo.metersPerDegreeLongitude(at: 35.7) / tile).rounded(.down)))
    }

    private static func key(_ c: (Int64, Int64)) -> Int64 { c.0 &* 1_000_003 &+ c.1 }
    private static func key(_ p: GeoPoint) -> Int64 { key(cell(p)) }

    private static func tiles(covering a: GeoPoint, _ b: GeoPoint) -> [Int64] {
        let ca = cell(a), cb = cell(b)
        var out: [Int64] = []
        for y in min(ca.0, cb.0)...max(ca.0, cb.0) {
            for x in min(ca.1, cb.1)...max(ca.1, cb.1) { out.append(key((y, x))) }
        }
        return out
    }

    /// Keys of the tiles within `radius` (≤ 500 m) of a point.
    private static func neighbourhood(_ p: GeoPoint, radius: Double) -> [Int64] {
        let c = cell(p)
        let r = Int64((radius / tile).rounded(.up))
        var out: [Int64] = []
        for dy in -r...r { for dx in -r...r { out.append(key((c.0 + dy, c.1 + dx))) } }
        return out
    }

    // MARK: Queries

    /// Distance from `p` to segment `s` in metres, and the segment's bearing.
    private func measure(_ p: GeoPoint, _ s: Segment) -> (distance: Double, bearing: Double) {
        let proj = LocalProjection(origin: p)
        let a = proj.project(s.a), b = proj.project(s.b)
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? Stats.clamp((-a.x * dx - a.y * dy) / len2, 0, 1) : 0
        let d = hypot(a.x + t * dx, a.y + t * dy)
        return (d, Geo.bearing(s.a, s.b))
    }

    /// The nearest distance from `p` to each line within `radius`, with that line's bearing there.
    func linesNear(_ p: GeoPoint, within radius: Double, rail: Bool? = nil) -> [Int: (distance: Double, bearing: Double)] {
        var best: [Int: (distance: Double, bearing: Double)] = [:]
        var seen = Set<Int>()
        for key in Self.neighbourhood(p, radius: radius) {
            for index in segmentTiles[key] ?? [] where seen.insert(index).inserted {
                let s = segments[index]
                if let rail, lines[s.line].kind.isRail != rail { continue }
                let m = measure(p, s)
                guard m.distance <= radius else { continue }
                if m.distance < (best[s.line]?.distance ?? .infinity) { best[s.line] = m }
            }
        }
        return best
    }

    /// Metres to the nearest rail station, when one is within 2 km.
    func stationDistance(_ p: GeoPoint) -> Double? {
        var best: Double?
        for key in Self.neighbourhood(p, radius: 2_000) {
            for (li, si) in stationTiles[key] ?? [] where lines[li].kind.isRail {
                let d = Geo.distance(lines[li].stations[si].point, p)
                if d < (best ?? .infinity) { best = d }
            }
        }
        return best.flatMap { $0 <= 2_000 ? $0 : nil }
    }

    /// The station of `line` nearest to `p`, within `within` metres.
    func station(on line: Int, near p: GeoPoint, within: Double) -> TransitStation? {
        lines[line].stations.map { ($0, Geo.distance($0.point, p)) }.filter { $0.1 <= within }.min { $0.1 < $1.1 }?.0
    }

    /// The rail line that passes within `within` metres of both points (nearest first), for silent legs.
    func line(connecting a: GeoPoint, _ b: GeoPoint, within: Double) -> TransitLine? {
        let na = linesNear(a, within: within, rail: true), nb = linesNear(b, within: within, rail: true)
        let shared = Set(na.keys).intersection(nb.keys)
        guard let best = shared.min(by: { (na[$0]!.distance + nb[$0]!.distance) < (na[$1]!.distance + nb[$1]!.distance) })
        else { return nil }
        return lines[best]
    }

    /// Share of the points (at most 40, spread evenly) within `within` metres of any rail line.
    func corridorShare(_ points: [GeoPoint], within: Double) -> Double {
        guard !points.isEmpty, !segments.isEmpty else { return 0 }
        let step = max(1, points.count / 40)
        let picks = stride(from: 0, to: points.count, by: step).map { points[$0] }
        let on = picks.filter { !linesNear($0, within: within, rail: true).isEmpty }.count
        return Double(on) / Double(picks.count)
    }

    // MARK: Matching a trip to a line (issue #9)

    /// The line a transit trip rode. Rail: the middle of the path (the walk to and from the platform is left
    /// out) must run along one line, in its direction, with the ends near that line's stations. Bus: at least two
    /// of the route's stops near the path, in order, and the ends near stops. Nil when nothing fits well enough
    /// or two lines fit equally well (shared track), so a wrong name is never shown.
    func match(points: [GeoPoint], mode: TransportMode, tolerance: Double = 40) -> TransitMatch? {
        guard points.count >= 2, mode.isTransit else { return nil }
        let length = Geo.pathLength(points)
        guard length >= 300 else { return nil }
        let rail = mode != .bus
        let cum = Geo.cumulativeDistances(points)
        // Evenly spaced probes over the middle 80 % of the path, each with the local path bearing.
        let probes: [(p: GeoPoint, bearing: Double)] = (0..<24).compactMap { i in
            let f = 0.1 + 0.8 * Double(i) / 23
            guard let p = Geo.point(along: points, cumulative: cum, at: f),
                  let q = Geo.point(along: points, cumulative: cum, at: min(1, f + 0.03)) else { return nil }
            return (p, Geo.bearing(p, q))
        }
        var hits: [Int: (count: Double, aligned: Double)] = [:]
        for probe in probes {
            for (line, m) in linesNear(probe.p, within: tolerance, rail: rail) {
                let agreement = abs(cos((m.bearing - probe.bearing) * .pi / 180))
                var h = hits[line] ?? (0, 0)
                h.count += 1
                h.aligned += agreement >= 0.8 ? 1 : 0
                hits[line] = h
            }
        }
        let n = Double(probes.count)
        let ends = (points.first!, points.last!)
        let scored: [(line: Int, score: Double, from: TransitStation?, to: TransitStation?)] = hits.compactMap { line, h in
            let share = h.count / n, aligned = h.aligned / max(1, h.count)
            guard share >= (rail ? 0.6 : 0.5) else { return nil }
            let from = station(on: line, near: ends.0, within: rail ? 450 : 250)
            let to = station(on: line, near: ends.1, within: rail ? 450 : 250)
            if !rail {
                // A bus route needs stops along the way, not just a shared road.
                let stops = lines[line].stations.filter { s in probes.contains { Geo.distance($0.p, s.point) <= 60 } }
                guard stops.count >= 2, from != nil || to != nil else { return nil }
            }
            let stationBonus = (from != nil ? 0.5 : 0) + (to != nil ? 0.5 : 0)
            let score = share * (0.55 + 0.45 * aligned) * (0.7 + 0.3 * stationBonus)
            return (line, score, from, to)
        }
        let ranked = scored.sorted { $0.score > $1.score }
        guard let best = ranked.first, best.score >= 0.55 else { return nil }
        if let second = ranked.dropFirst().first, lines[second.line].name != lines[best.line].name,
           second.score >= best.score - 0.08 {
            return nil
        }
        let margin = ranked.dropFirst().first.map { best.score - $0.score } ?? best.score
        let confidence = Stats.clamp(best.score * (0.75 + min(0.25, margin)), 0, 1)
        let line = lines[best.line]
        return TransitMatch(lineID: line.id, name: line.ref.map { "\(line.name) \($0)" } ?? line.name,
                            kind: line.kind, confidence: confidence, from: best.from?.name, to: best.to?.name)
    }

    /// The line a silent leg (no fixes between its ends) rode: the one line with stations near both ends.
    /// Nil when none or several different lines do.
    func match(silentFrom a: GeoPoint, to b: GeoPoint, within: Double = 350) -> TransitMatch? {
        guard Geo.distance(a, b) >= 500 else { return nil }
        let na = linesNear(a, within: within, rail: true), nb = linesNear(b, within: within, rail: true)
        let candidates = Set(na.keys).intersection(nb.keys).compactMap { line -> (Int, TransitStation, TransitStation)? in
            guard let from = station(on: line, near: a, within: within),
                  let to = station(on: line, near: b, within: within), from != to else { return nil }
            return (line, from, to)
        }
        guard let first = candidates.first,
              candidates.allSatisfy({ lines[$0.0].name == lines[first.0].name }) else { return nil }
        let best = candidates.min { (na[$0.0]!.distance + nb[$0.0]!.distance) < (na[$1.0]!.distance + nb[$1.0]!.distance) }!
        let line = lines[best.0]
        return TransitMatch(lineID: line.id, name: line.name, kind: line.kind, confidence: 0.65,
                            from: best.1.name, to: best.2.name)
    }

    /// The stretch of `line` between the points nearest to `a` and `b`, to draw a silent leg along the track.
    func path(on lineID: Int, from a: GeoPoint, to b: GeoPoint, within: Double = 400) -> [GeoPoint]? {
        guard let line = lines.first(where: { $0.id == lineID }) else { return nil }
        var best: (path: [GeoPoint], cost: Double)?
        for path in line.paths where path.count >= 2 {
            let ia = path.indices.min { Geo.distance(path[$0], a) < Geo.distance(path[$1], a) }!
            let ib = path.indices.min { Geo.distance(path[$0], b) < Geo.distance(path[$1], b) }!
            let cost = Geo.distance(path[ia], a) + Geo.distance(path[ib], b)
            guard Geo.distance(path[ia], a) <= within, Geo.distance(path[ib], b) <= within, ia != ib else { continue }
            if cost < (best?.cost ?? .infinity) {
                let piece = ia < ib ? Array(path[ia...ib]) : Array(path[ib...ia].reversed())
                best = (piece, cost)
            }
        }
        guard let piece = best?.path else { return nil }
        return [a] + piece + [b]
    }
}

extension TransitNetwork {
    /// The network bundled with the app (`TransitData`), decoded once on first use.
    static let bundled: TransitNetwork = TransitNetwork(lines: TransitData.lines())
}
