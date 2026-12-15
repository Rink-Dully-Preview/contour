import Foundation
@testable import ContourCore

/// Composed stretches for the audit regression tests (wave 1). Every fix is synthetic, seeded and passed through
/// the Kalman filter the way the phone stores it; places are public landmarks or offsets from them.
enum EngineScenarios {
    typealias S = Scenario

    static func filtered(_ raw: [GeoSample]) -> [GeoSample] { SegmenterTests.filtered(raw) }

    /// Home, a walk to a station, a ride with no fixes to a station 5 km away, then either a walk to an office
    /// and a stay there, or a stay at the station itself. The context knows the two stations.
    static func subwayTrip(rideMinutes: Double, walkAfter: Bool, seed: UInt64 = 1)
        -> (samples: [GeoSample], context: ClassifierContext) {
        let home = S.park
        let stationA = Geo.destination(from: home, distance: 600, bearing: 40)
        let stationB = Geo.destination(from: stationA, distance: 5_000, bearing: 85)
        let office = Geo.destination(from: stationB, distance: 450, bearing: 120)
        let context = ClassifierContext(stationDistance: { p in
            min(Geo.distance(p, stationA), Geo.distance(p, stationB))
        })
        var t = TrackBuilder(seed: seed, start: S.t0, baseAltitude: 30)
        t.stay(at: home, minutes: 40, interval: 60)
        t.travel([home, stationA], style: .walk)
        t.silent(minutes: rideMinutes, thenAt: stationB)
        if walkAfter {
            t.travel([stationB, office], style: .walk)
            t.stay(at: office, minutes: 60, interval: 60)
        } else {
            t.stay(at: stationB, minutes: 60, interval: 30)
        }
        return (filtered(t.samples), context)
    }

    /// A stay, a ride along `path` in `style`, a stay.
    static func ride(_ style: TrackBuilder.Style, along path: [GeoPoint], seed: UInt64, stops: [Double] = [])
        -> [GeoSample] {
        var t = TrackBuilder(seed: seed, start: S.t0, baseAltitude: 30)
        t.stay(at: path[0], minutes: 8, interval: 20)
        t.travel(path, style: style, stopsAt: stops)
        t.stay(at: path[path.count - 1], minutes: 8, interval: 20)
        return filtered(t.samples)
    }

    /// A straight 3 km road from Yoyogi Park.
    static var road: [GeoPoint] { [S.park, Geo.destination(from: S.park, distance: 3_000, bearing: 70)] }

    /// A straight stroll of `length` metres at `speed`, one fix every 2 s with Doppler speed and course, and
    /// CoreMotion saying "walking".
    static func stroll(speed: Double, length: Double = 1_200, seed: UInt64 = 5) -> [GeoSample] {
        filtered(strollRaw(speed: speed, length: length, seed: seed))
    }

    /// The same stroll before the Kalman filter, to put between other stretches.
    static func strollRaw(speed: Double, length: Double = 1_200, seed: UInt64 = 5, from start: Date = S.t0,
                          origin: GeoPoint = S.park, bearing: Double = 75, motion: MotionHint = .walking,
                          confidence: Double = 0.8) -> [GeoSample] {
        let end = Geo.destination(from: origin, distance: length, bearing: bearing)
        var rng = SeededRandom(seed: seed)
        var raw: [GeoSample] = []
        var s = 0.0, t = start
        var nx = 0.0, ny = 0.0
        while s <= length {
            let p = Geo.interpolate(origin, end, s / length)
            nx = 0.85 * nx + rng.gaussian() * 2
            ny = 0.85 * ny + rng.gaussian() * 2
            let q = LocalProjection(origin: p).unproject(x: nx, y: ny)
            raw.append(GeoSample(timestamp: t, latitude: q.latitude, longitude: q.longitude, altitude: 30,
                                 horizontalAccuracy: rng.uniform(5, 12), speed: max(0, speed + rng.gaussian() * 0.15),
                                 course: bearing, motion: motion, motionConfidence: confidence))
            s += speed * 2
            t = t.addingTimeInterval(2)
        }
        return raw
    }

    /// The trips of a result as "mode" strings, for messages.
    static func modes(_ drafts: [SegmentDraft]) -> [TransportMode] {
        drafts.filter { $0.kind == .trip }.map(\.mode)
    }

    /// A 3 km street that runs `offset` metres beside a line of the bundled network, from 40 % along its
    /// longest track. Nil when the bundled table does not hold the line.
    static func street(beside name: String, offset: Double, network: TransitNetwork = .bundled) -> [GeoPoint]? {
        guard let line = network.lines.first(where: { $0.name == name }),
              let path = line.paths.max(by: { $0.count < $1.count }) else { return nil }
        let cum = Geo.cumulativeDistances(path)
        guard let total = cum.last, total > 4_000 else { return nil }
        var track: [GeoPoint] = []
        var d = total * 0.4
        while d <= min(total, total * 0.4 + 3_000) {
            if let p = Geo.point(along: path, cumulative: cum, at: d / total) { track.append(p) }
            d += 50
        }
        return track.indices.map { i in
            let bearing = Geo.bearing(track[max(0, i - 1)], track[min(track.count - 1, i + 1)])
            return Geo.destination(from: track[i], distance: offset, bearing: bearing + 90)
        }
    }

    /// GPS near a window for six hours: a fix every 10 s wandering about 14 m, Doppler noise up to 1 m/s and no
    /// CoreMotion, through the Kalman filter.
    static func nearWindow(seed: UInt64) -> [GeoSample] {
        var rng = SeededRandom(seed: seed)
        var x = 0.0, y = 0.0
        var raw: [GeoSample] = []
        for i in 0..<(6 * 360) {
            x = 0.9 * x + rng.gaussian() * 6
            y = 0.9 * y + rng.gaussian() * 6
            let p = LocalProjection(origin: S.building).unproject(x: x, y: y)
            raw.append(GeoSample(timestamp: S.t0.addingTimeInterval(Double(i) * 10), latitude: p.latitude,
                                 longitude: p.longitude, horizontalAccuracy: rng.uniform(15, 40),
                                 speed: abs(rng.gaussian()) * 0.4, course: -1, motion: .unknown, motionConfidence: 0))
        }
        return filtered(raw)
    }

    /// A 1.5 km climb up switchbacks (legs of 120 m, 60 m apart) at 0.5 m/s with CoreMotion "walking", between
    /// a stay at the trailhead and one at the hut.
    static func switchbackHike(seed: UInt64 = 7) -> [GeoSample] {
        var corners = [S.park]
        for k in 0..<12 {
            let side = Geo.destination(from: S.park, distance: Double(k + 1) * 60, bearing: 0)
            corners.append(Geo.destination(from: side, distance: k.isMultiple(of: 2) ? 120 : 0, bearing: 90))
        }
        var t = TrackBuilder(seed: seed, start: S.t0, baseAltitude: 900)
        t.stay(at: corners[0], minutes: 15, interval: 30)
        var raw = t.samples
        for (a, b) in zip(corners, corners.dropFirst()) {
            raw += strollRaw(speed: 0.5, length: Geo.distance(a, b), seed: seed &+ UInt64(raw.count),
                             from: raw[raw.count - 1].timestamp.addingTimeInterval(2), origin: a,
                             bearing: Geo.bearing(a, b), confidence: 0.9)
        }
        var hut = TrackBuilder(seed: seed &+ 1, start: raw[raw.count - 1].timestamp.addingTimeInterval(2), baseAltitude: 1_100)
        hut.stay(at: corners[corners.count - 1], minutes: 20, interval: 30)
        return filtered(raw + hut.samples)
    }

    /// A drive of 7 km, a 12-minute crawl of 360 m at 0.5 m/s in a jam (CoreMotion "automotive"), 7 km more.
    static func driveWithJam() -> [GeoSample] {
        let home = S.park
        let far = Geo.destination(from: home, distance: 14_000, bearing: 80)
        let mid = Geo.interpolate(home, far, 0.5)
        var t = TrackBuilder(seed: 15, start: S.t0, baseAltitude: 30)
        t.stay(at: home, minutes: 20, interval: 60)
        t.travel([home, mid], style: .car, stopsAt: [0.5])
        var raw = t.samples
        raw += strollRaw(speed: 0.5, length: 360, seed: 16, from: raw[raw.count - 1].timestamp.addingTimeInterval(2),
                         origin: mid, bearing: 80, motion: .automotive)
        var onward = TrackBuilder(seed: 16, start: raw[raw.count - 1].timestamp.addingTimeInterval(1), baseAltitude: 30)
        onward.travel([raw[raw.count - 1].point, far], style: .car, stopsAt: [0.5])
        onward.stay(at: far, minutes: 30, interval: 60)
        return filtered(raw + onward.samples)
    }
}
