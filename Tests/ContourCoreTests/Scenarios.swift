import Foundation
@testable import ContourCore

/// Hand-built stretches for the engine harness: indoor drift, silences, errands, rail rides. Public landmarks
/// only; every fix is simulated and deterministic (seeded), so a run takes seconds and never changes.
enum Scenario {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// Tokyo Metropolitan Government Building, a large public building.
    static let building = GeoPoint(35.6896, 139.6917)
    static let park = DemoScenario.yoyogiPark.point

    static func minutes(_ m: Double, after date: Date) -> Date { date.addingTimeInterval(m * 60) }

    /// Indoor GPS as an idle iPhone delivers it: a slow, mean-reverting wander (σ about `sigma` m) with
    /// accuracies of 25–65 m, a fix only when the position moved `filter` m (and at least every 5 minutes), no
    /// Doppler speed, CoreMotion stationary. With `excursions`, multipath now and then throws the fixes 90–160 m
    /// away for one to three minutes.
    static func indoor(at center: GeoPoint, from start: Date, hours: Double, seed: UInt64, sigma: Double = 26,
                       filter: Double = 25, excursions: Bool = true) -> [GeoSample] {
        var rng = SeededRandom(seed: seed)
        let proj = LocalProjection(origin: center)
        var x = 0.0, y = 0.0
        var out: [GeoSample] = []
        var last: (x: Double, y: Double, t: Date)?
        var excursion: (until: Date, x: Double, y: Double)?
        var t = start
        let end = start.addingTimeInterval(hours * 3_600)
        while t <= end {
            // Ornstein–Uhlenbeck step per 10 s.
            x = 0.97 * x + rng.gaussian() * sigma * 0.24
            y = 0.97 * y + rng.gaussian() * sigma * 0.24
            if excursions, excursion == nil, rng.uniform() < 0.0035 {
                let bearing = rng.uniform(0, 2 * .pi), r = rng.uniform(90, 160)
                excursion = (t.addingTimeInterval(rng.uniform(60, 180)), r * cos(bearing), r * sin(bearing))
            }
            var px = x, py = y
            if let e = excursion {
                if t >= e.until { excursion = nil } else { px = e.x + x * 0.3; py = e.y + y * 0.3 }
            }
            let moved = last.map { hypot(px - $0.x, py - $0.y) } ?? .infinity
            let waited = last.map { t.timeIntervalSince($0.t) } ?? .infinity
            if moved >= filter || waited >= 300 {
                let p = proj.unproject(x: px, y: py)
                out.append(GeoSample(timestamp: t, latitude: p.latitude, longitude: p.longitude, altitude: 40,
                                     horizontalAccuracy: rng.uniform(25, 65), verticalAccuracy: 10,
                                     speed: rng.uniform() < 0.5 ? -1 : 0, course: -1, motion: .stationary,
                                     motionConfidence: 0.9))
                last = (px, py, t)
            }
            t = t.addingTimeInterval(10)
        }
        return out
    }

    /// Issue #1's endurance case: fixes alternating 40 m either side of the centre, one a minute.
    static func alternating(at center: GeoPoint, from start: Date, hours: Double, every: TimeInterval = 60,
                            offset: Double = 40) -> [GeoSample] {
        let count = Int(hours * 3_600 / every)
        return (0...count).map { i in
            let p = Geo.destination(from: center, distance: offset, bearing: i.isMultiple(of: 2) ? 90 : 270)
            return GeoSample(timestamp: start.addingTimeInterval(Double(i) * every), latitude: p.latitude,
                             longitude: p.longitude, altitude: 40, horizontalAccuracy: 35, speed: 0,
                             motion: .stationary, motionConfidence: 0.8)
        }
    }

    /// A walk along `path` at `speed`, one fix every `every` seconds, with light correlated GPS noise.
    static func walk(_ path: [GeoPoint], from start: Date, speed: Double = 1.35, every: TimeInterval = 1,
                     seed: UInt64, motion: MotionHint = .walking) -> [GeoSample] {
        var rng = SeededRandom(seed: seed)
        let cum = Geo.cumulativeDistances(path)
        guard let total = cum.last, total > 0 else { return [] }
        var out: [GeoSample] = []
        var nx = 0.0, ny = 0.0
        var s = 0.0, t = start
        while s <= total {
            let p = Geo.point(along: path, cumulative: cum, at: s / total)!
            nx = 0.8 * nx + rng.gaussian() * 1.6
            ny = 0.8 * ny + rng.gaussian() * 1.6
            let q = LocalProjection(origin: p).unproject(x: nx, y: ny)
            out.append(GeoSample(timestamp: t, latitude: q.latitude, longitude: q.longitude, altitude: 40,
                                 horizontalAccuracy: rng.uniform(4, 10), verticalAccuracy: 4,
                                 speed: max(0, speed + rng.gaussian() * 0.12), course: -1, motion: motion,
                                 motionConfidence: 0.85))
            s += speed * every
            t = t.addingTimeInterval(every)
        }
        return out
    }

    /// A stay with good outdoor fixes (accuracy 5–15 m), one every `every` seconds.
    static func still(at center: GeoPoint, from start: Date, minutes: Double, every: TimeInterval = 20,
                      seed: UInt64) -> [GeoSample] {
        var b = TrackBuilder(seed: seed, start: start, baseAltitude: 40)
        b.stay(at: center, minutes: minutes, interval: every, spread: 6)
        return b.samples
    }

    /// Time the result spends in trips of `mode`.
    static func time(in mode: TransportMode, _ drafts: [SegmentDraft]) -> TimeInterval {
        drafts.filter { $0.kind == .trip && $0.mode == mode }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }

    static func distance(in mode: TransportMode, _ drafts: [SegmentDraft]) -> Double {
        drafts.filter { $0.kind == .trip && $0.mode == mode }.reduce(0) { $0 + $1.stats.distance - $1.estimatedDistance }
    }

    /// The structural guarantees every result must keep: continuous, every fix owned exactly once, in order.
    static func checkInvariants(_ drafts: [SegmentDraft], _ input: [GeoSample]) -> [String] {
        var problems: [String] = []
        for (a, b) in zip(drafts, drafts.dropFirst()) where a.end != b.start {
            problems.append("gap or overlap between \(a.kind.rawValue) \(RawTrace.format(a.end)) and \(b.kind.rawValue) \(RawTrace.format(b.start))")
        }
        for d in drafts where d.end < d.start { problems.append("\(d.kind.rawValue) ends before it starts") }
        let owned = drafts.flatMap(\.samples).map(\.timestamp)
        let all = input.sorted(by: { $0.timestamp < $1.timestamp }).map(\.timestamp)
        // The live recorder never stores two fixes with the same timestamp; a single pass keeps both.
        let unique = all.enumerated().filter { $0.offset == 0 || all[$0.offset - 1] != $0.element }.map(\.element)
        if owned != all && owned != unique {
            let missing = Set(all).subtracting(owned).sorted().prefix(3).map { RawTrace.format($0) }
            problems.append("fixes not owned exactly once (\(owned.count) of \(input.count)); missing \(missing)")
        }
        return problems
    }
}
