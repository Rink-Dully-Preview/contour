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
        /// Which of the line's paths, and the index of `a` in it.
        var path = 0
        var index = 0
        var isRail = true
    }

    private static let tile = 500.0
    private var segments: [Segment] = []
    private var segmentTiles: [Int64: [Int]] = [:]
    private var stationTiles: [Int64: [(line: Int, station: Int)]] = [:]
    /// Rail stations by tile, for the nearest-station distance (asked for many fixes).
    private var railStations: [Int64: [GeoPoint]] = [:]
    /// Metres along each path of each line, by vertex.
    private var cumulative: [[[Double]]] = []

    init(lines: [TransitLine]) {
        self.lines = lines
        for (li, line) in lines.enumerated() {
            cumulative.append(line.paths.map(Geo.cumulativeDistances))
            for (pi, path) in line.paths.enumerated() where path.count >= 2 {
                for k in 1..<path.count {
                    let index = segments.count
                    segments.append(Segment(line: li, a: path[k - 1], b: path[k], path: pi, index: k - 1,
                                            isRail: line.kind.isRail))
                    for key in Self.tiles(covering: path[k - 1], path[k]) { segmentTiles[key, default: []].append(index) }
                }
            }
            for (si, s) in line.stations.enumerated() {
                stationTiles[Self.key(s.point), default: []].append((li, si))
                if line.kind.isRail { railStations[Self.key(s.point), default: []].append(s.point) }
            }
        }
    }

    var isEmpty: Bool { lines.isEmpty }

    /// Where a ride stood still for 15 s or more (Doppler speed under 0.8 m/s): stations it stopped at, or signals.
    static func stops(in samples: [GeoSample]) -> [GeoPoint] {
        var out: [GeoPoint] = []
        var run: [GeoSample] = []
        func close() {
            if let f = run.first, let l = run.last, l.timestamp.timeIntervalSince(f.timestamp) >= 15 {
                out.append(Geo.centroid(run.map(\.point)))
            }
            run = []
        }
        for s in samples {
            if s.speed >= 0 && s.speed < 0.8 { run.append(s) } else { close() }
        }
        close()
        return out
    }

    /// One name for several that mean the same line: the shortest, when its words appear in every other name
    /// ("JR Chuo Line", "JR Chuo Rapid Line"); otherwise shared words only for the same known operator
    /// ("JR East Tokaido Line", "JR Tokaido Main Line" → "JR Tokaido Line"), when those still name a line rather
    /// than just an operator. Nil when the names are different lines ("JR Yamanote Line", "JR Saikyo Line").
    static func commonName(_ names: [String]) -> String? {
        guard let shortest = names.min(by: { $0.count < $1.count }) else { return nil }
        let sets = names.map(words)
        let core = words(shortest)
        if sets.allSatisfy({ $0.isSuperset(of: core) }) { return shortest }
        // A shared place (Shinjuku, Yurakucho, Shin-Yokohama) does not identify an operator.
        guard let first = names.first, let operatorName = operatorPrefix(first),
              names.dropFirst().allSatisfy({ operatorPrefix($0) == operatorName }) else { return nil }
        let shared = sets.dropFirst().reduce(sets[0]) { $0.intersection($1) }
        let kept = tokens(shortest).filter { shared.contains(normal($0)) }
        guard kept.contains(where: { normal($0) == "line" }),
              kept.contains(where: { !genericWords.contains(normal($0)) }) else { return nil }
        return kept.joined(separator: " ")
    }

    private static func operatorPrefix(_ name: String) -> String? {
        let words = tokens(name).map(normal)
        if words.starts(with: ["tokyo", "metro"]) { return "tokyo metro" }
        guard let first = words.first,
              ["jr", "toei", "keio", "odakyu", "tokyu", "seibu", "tobu", "keisei", "keikyu", "sotetsu"]
                .contains(first) else { return nil }
        return first
    }

    /// Words that say who runs a line or what kind it is, not which line it is.
    private static let genericWords: Set<String> = [
        "jr", "east", "west", "central", "line", "main", "rapid", "local", "express", "tokyo", "metro", "subway",
        "toei", "railway", "electric", "new", "section", "branch", "keio", "odakyu", "tokyu", "seibu", "tobu",
        "keisei", "keikyu", "sotetsu", "tx", "monorail",
    ]

    private static func tokens(_ name: String) -> [String] {
        let separators: Set<Character> = [" ", "-", "・", "&", "/"]
        return name.split(whereSeparator: { separators.contains($0) }).map(String.init)
    }

    private static func normal(_ word: String) -> String {
        let w = word.lowercased()
        return w == "lines" ? "line" : w
    }

    private static func words(_ name: String) -> Set<String> {
        Set(tokens(name).map(normal))
    }

    /// The lines a stored route name stands for: that name, or longer names containing its words.
    private func lineIndices(named name: String) -> [Int] {
        let core = Self.words(name)
        return lines.indices.filter { lines[$0].name == name || Self.words(lines[$0].name).isSuperset(of: core) }
    }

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
        // Rings of tiles outward; a station in ring r is at least (r - 1) tiles away, so the search stops as soon
        // as the nearest one found is closer than that.
        let c = Self.cell(p)
        let kx = Geo.metersPerDegreeLongitude(at: p.latitude), ky = Geo.metersPerDegreeLatitude
        var best = Double.infinity
        for r in Int64(0)...Int64(4) {
            let inner: Double = Double(max(0, r - 1)) * Self.tile
            if r >= 2 && best <= inner * inner { break }
            for dy in -r...r {
                for dx in -r...r where max(abs(dy), abs(dx)) == r {
                    guard let points = railStations[Self.key((c.0 + dy, c.1 + dx))] else { continue }
                    for q in points {
                        let x: Double = (q.longitude - p.longitude) * kx, y: Double = (q.latitude - p.latitude) * ky
                        best = min(best, x * x + y * y)
                    }
                }
            }
        }
        let d = best.squareRoot()
        return d <= 2_000 ? d : nil
    }

    /// The station of `line` nearest to `p`, within `within` metres.
    func station(on line: Int, near p: GeoPoint, within: Double) -> TransitStation? {
        lines[line].stations.map { ($0, Geo.distance($0.point, p)) }.filter { $0.1 <= within }.min { $0.1 < $1.1 }?.0
    }

    /// Whether a ride behaved like a train of this line: at least half of the places it stood still at are the
    /// line's stations, or, when it never stood still, it ran from one of them to another. A car on the road
    /// beside the track stops at lights and starts wherever it was parked.
    func serves(lineID: Int, stops: [GeoPoint], from start: GeoPoint, to end: GeoPoint, within: Double = 200) -> Bool {
        guard let line = lines.firstIndex(where: { $0.id == lineID }) else { return false }
        func atStation(_ p: GeoPoint) -> Bool { station(on: line, near: p, within: within) != nil }
        guard !stops.isEmpty else { return atStation(start) && atStation(end) }
        return 2 * stops.filter(atStation).count >= stops.count
    }

    /// The rail line a silence between `a` and `b` can have been ridden on: its track passes within `within`
    /// metres of both points and it has a station that close to each of them, two different ones (nearest track
    /// first). A train is boarded and left at stations; a hole in a bike ride along the track is not a train.
    func line(connecting a: GeoPoint, _ b: GeoPoint, within: Double) -> TransitLine? {
        let na = linesNear(a, within: within, rail: true), nb = linesNear(b, within: within, rail: true)
        let shared = Set(na.keys).intersection(nb.keys).filter { line in
            guard let from = station(on: line, near: a, within: within),
                  let to = station(on: line, near: b, within: within) else { return false }
            return from != to
        }
        let nearest = shared.min { (na[$0]!.distance + nb[$0]!.distance) < (na[$1]!.distance + nb[$1]!.distance) }
        return nearest.map { lines[$0] }
    }

    /// Share of the points (at most 40, spread evenly) within `within` metres of any rail line.
    func corridorShare(_ points: [GeoPoint], within: Double) -> Double {
        guard !points.isEmpty, !segments.isEmpty else { return 0 }
        let step = max(1, points.count / 40)
        let picks = stride(from: 0, to: points.count, by: step).map { points[$0] }
        let on = picks.filter { isNearRail($0, within: within) }.count
        return Double(on) / Double(picks.count)
    }

    /// Whether any rail track runs within `radius` metres (at most 500) of `p`. The cheap test behind corridor
    /// evidence: it stops at the first segment in reach and needs no bearings.
    func isNearRail(_ p: GeoPoint, within radius: Double) -> Bool {
        let kx = Geo.metersPerDegreeLongitude(at: p.latitude), ky = Geo.metersPerDegreeLatitude
        let limit = radius * radius
        for key in Self.neighbourhood(p, radius: radius) {
            guard let list = segmentTiles[key] else { continue }
            for index in list {
                let seg = segments[index]
                guard seg.isRail else { continue }
                let ax: Double = (seg.a.longitude - p.longitude) * kx, ay: Double = (seg.a.latitude - p.latitude) * ky
                let dx: Double = (seg.b.longitude - p.longitude) * kx - ax
                let dy: Double = (seg.b.latitude - p.latitude) * ky - ay
                let length: Double = dx * dx + dy * dy
                let t: Double = length > 0 ? min(1, max(0, -(ax * dx + ay * dy) / length)) : 0
                let x: Double = ax + t * dx, y: Double = ay + t * dy
                if x * x + y * y <= limit { return true }
            }
        }
        return false
    }

    // MARK: Matching a trip to a line (issue #9)

    /// The line a transit trip rode. Rail: the middle of the path (the walk to and from the platform is left
    /// out) must run along one line, in its direction, with the ends near that line's stations. Bus: at least two
    /// of the route's stops near the path, in order, and the ends near stops. Nil when nothing fits well enough
    /// or two lines fit equally well (shared track), so a wrong name is never shown.
    /// `stops` are where the ride stood still: a stop at a station only some of the fitting lines serve settles
    /// parallel tracks (Yamanote against Saikyo at Harajuku, a local against a rapid).
    func match(points: [GeoPoint], mode: TransportMode, tolerance: Double = 40, stops: [GeoPoint] = []) -> TransitMatch? {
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
        // Lines that fit about as well: one name, a name the others contain, or what the stops settle; else none.
        var close = ranked.filter { $0.score >= best.score - 0.08 }
        if Set(close.map { lines[$0.line].name }).count > 1 {
            let atStations = stops.filter { stop in
                close.contains { station(on: $0.line, near: stop, within: 200) != nil }
            }
            let served = close.filter { c in
                atStations.allSatisfy { station(on: c.line, near: $0, within: 200) != nil }
            }
            if !served.isEmpty { close = served }
        }
        guard let name = Self.commonName(close.map { lines[$0.line].name }) else { return nil }
        let chosen = close.first { lines[$0.line].name == name } ?? best
        // How far ahead of the best line with another name it is.
        let rival = ranked.first { Self.commonName([lines[$0.line].name, name]) == nil && !close.map(\.line).contains($0.line) }
        let margin: Double = rival.map { chosen.score - $0.score } ?? chosen.score
        let confidence = Stats.clamp(chosen.score * (0.75 + min(0.25, max(0, margin))), 0, 1)
        let line = lines[chosen.line]
        return TransitMatch(lineID: line.id, name: line.ref.map { "\(line.name) \($0)" } ?? line.name,
                            kind: line.kind, confidence: confidence, from: chosen.from?.name, to: chosen.to?.name)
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
        guard let name = Self.commonName(candidates.map { lines[$0.0].name }) else { return nil }
        let named = candidates.filter { lines[$0.0].name == name }
        let best = named.min { (na[$0.0]!.distance + nb[$0.0]!.distance) < (na[$1.0]!.distance + nb[$1.0]!.distance) }!
        let line = lines[best.0]
        return TransitMatch(lineID: line.id, name: line.name, kind: line.kind, confidence: 0.65,
                            from: best.1.name, to: best.2.name)
    }

    /// The stretch of `line` between where `a` and `b` fall on its track (each within `within` of it), with `a` and
    /// `b` at the ends: a silent leg drawn and measured along the track instead of a straight line.
    func path(on lineID: Int, from a: GeoPoint, to b: GeoPoint, within: Double = 400) -> [GeoPoint]? {
        guard let li = lines.firstIndex(where: { $0.id == lineID }) else { return nil }
        let la = locate(a, line: li, within: within), lb = locate(b, line: li, within: within)
        let best = Set(la.keys).intersection(lb.keys)
            .filter { abs(la[$0]!.along - lb[$0]!.along) > 1 }
            .min { la[$0]!.distance + lb[$0]!.distance < la[$1]!.distance + lb[$1]!.distance }
        guard let pi = best else { return nil }
        return [a] + stretch(line: li, path: pi, from: la[pi]!.along, to: lb[pi]!.along) + [b]
    }

    // MARK: Drawing along the track (issue #5, display only)

    /// Where `p` falls on each path of line `li` that passes within `radius` (at most 500 m): metres along the
    /// path, the nearest point on it and how far that is.
    private func locate(_ p: GeoPoint, line li: Int, within radius: Double) -> [Int: (along: Double, point: GeoPoint, distance: Double)] {
        var best: [Int: (along: Double, point: GeoPoint, distance: Double)] = [:]
        var seen = Set<Int>()
        let proj = LocalProjection(origin: p)
        for key in Self.neighbourhood(p, radius: min(radius, Self.tile)) {
            for index in segmentTiles[key] ?? [] where segments[index].line == li && seen.insert(index).inserted {
                let seg = segments[index]
                let a = proj.project(seg.a), b = proj.project(seg.b)
                let dx = b.x - a.x, dy = b.y - a.y
                let len2 = dx * dx + dy * dy
                let t = len2 > 0 ? Stats.clamp((-a.x * dx - a.y * dy) / len2, 0, 1) : 0
                let d = hypot(a.x + t * dx, a.y + t * dy)
                guard d <= radius, d < (best[seg.path]?.distance ?? .infinity) else { continue }
                let cum = cumulative[li][seg.path]
                best[seg.path] = (cum[seg.index] + t * (cum[seg.index + 1] - cum[seg.index]),
                                  Geo.interpolate(seg.a, seg.b, t), d)
            }
        }
        return best
    }

    /// The track of one path between two positions along it (metres), in the order given, ends included.
    private func stretch(line li: Int, path pi: Int, from s0: Double, to s1: Double) -> [GeoPoint] {
        let path = lines[li].paths[pi], cum = cumulative[li][pi]
        func at(_ s: Double) -> GeoPoint {
            let x = Stats.clamp(s, 0, cum.last ?? 0)
            var i = 0
            while i < cum.count - 2 && cum[i + 1] < x { i += 1 }
            let span = cum[i + 1] - cum[i]
            return Geo.interpolate(path[i], path[i + 1], span > 0 ? (x - cum[i]) / span : 0)
        }
        let lo = min(s0, s1), hi = max(s0, s1)
        guard hi - lo > 0.01 else { return [at(lo)] }
        var out = [at(lo)]
        for i in cum.indices where cum[i] > lo && cum[i] < hi { out.append(path[i]) }
        out.append(at(hi))
        return s0 <= s1 ? out : out.reversed()
    }

    /// A rail trip's line drawn along the track it rode. `points` is the drawn line (with the lead-in and lead-out
    /// at its ends when `leadIn` / `leadOut`), cut into `runs`. Every fix must lie within its accuracy (at least
    /// 30 m) of one path of the named line, in one direction along it (90 % of them; the rest are treated as
    /// glitches); then each run becomes the stretch of track between where its ends fall, and the lead-in and
    /// lead-out join the track with a straight piece. Nil when the line is unknown or the fixes leave it, so a
    /// route is never invented.
    func trackRuns(points: [GeoPoint], accuracies: [Double], runs: [EstimatedGaps.Run], leadIn: Bool, leadOut: Bool,
                   line name: String, mode: TransportMode) -> [[GeoPoint]]? {
        guard mode == .train || mode == .subway, points.count == accuracies.count else { return nil }
        let first = leadIn ? 1 : 0, last = points.count - (leadOut ? 2 : 1)
        guard last - first >= 1 else { return nil }
        let candidates = lineIndices(named: name).filter { lines[$0].kind.isRail }
        var chosen: (line: Int, path: Int, along: [Double?], share: Double, offset: Double)?
        for li in candidates {
            var located: [Int: [Double?]] = [:], offsets: [Int: Double] = [:]
            for i in first...last {
                let hits = locate(points[i], line: li, within: max(30, accuracies[i]))
                for pi in lines[li].paths.indices {
                    located[pi, default: Array(repeating: nil, count: last - first + 1)][i - first] = hits[pi]?.along
                    offsets[pi, default: 0] += hits[pi]?.distance ?? 0
                }
            }
            for (pi, along) in located {
                let found = along.compactMap { $0 }
                let share = Double(found.count) / Double(along.count)
                guard share >= 0.9, found.count >= 2 else { continue }
                // One direction: no step back by more than GPS jitter.
                let forward: Bool = found[found.count - 1] >= found[0]
                var backwards = false
                for k in 1..<found.count {
                    let step: Double = forward ? found[k] - found[k - 1] : found[k - 1] - found[k]
                    if step < -40 { backwards = true }
                }
                guard !backwards else { continue }
                let offset = offsets[pi, default: 0] / Double(found.count)
                if chosen == nil || share > chosen!.share || (share == chosen!.share && offset < chosen!.offset) {
                    chosen = (li, pi, along, share, offset)
                }
            }
        }
        guard let c = chosen else { return nil }
        // Positions along the track for every fix, never stepping back; a glitch takes its predecessor's.
        let found: [Double] = c.along.compactMap { $0 }
        let forward: Bool = found[found.count - 1] >= found[0]
        var positions: [Double?] = Array(repeating: nil, count: points.count)
        var previous = found.first!
        for i in first...last {
            let s = c.along[i - first] ?? previous
            previous = forward ? max(previous, s) : min(previous, s)
            positions[i] = previous
        }
        func piece(_ i: Int) -> [GeoPoint] {
            switch (positions[i], positions[i + 1]) {
            case let (a?, b?): return stretch(line: c.line, path: c.path, from: a, to: b)
            case let (nil, b?): return [points[i]] + stretch(line: c.line, path: c.path, from: b, to: b)
            case let (a?, nil): return stretch(line: c.line, path: c.path, from: a, to: a) + [points[i + 1]]
            case (nil, nil): return [points[i], points[i + 1]]
            }
        }
        return runs.map { run in
            var out: [GeoPoint] = []
            for i in run.range.lowerBound..<max(run.range.lowerBound, run.range.upperBound) {
                let p = piece(i)
                out += out.last.map { Geo.distance($0, p[0]) < 0.5 } == true ? Array(p.dropFirst()) : p
            }
            return out.isEmpty ? [points[run.range.lowerBound]] : out
        }
    }

    /// A silent rail leg drawn along the named line's track between its two ends, when both are near it.
    func track(from a: GeoPoint, to b: GeoPoint, line name: String, within: Double = 400) -> [GeoPoint]? {
        for li in lineIndices(named: name) where lines[li].kind.isRail {
            if let p = path(on: lines[li].id, from: a, to: b, within: within) { return p }
        }
        return nil
    }
}

extension TransitNetwork {
    /// The network bundled with the app (`TransitData`), decoded once on first use.
    static let bundled: TransitNetwork = TransitNetwork(lines: TransitData.lines())
}
