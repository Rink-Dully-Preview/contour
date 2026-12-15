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
        let a = S.park, b = Geo.destination(from: a, distance: length, bearing: 75)
        var rng = SeededRandom(seed: seed)
        var raw: [GeoSample] = []
        var s = 0.0, t = S.t0
        var nx = 0.0, ny = 0.0
        while s <= length {
            let p = Geo.interpolate(a, b, s / length)
            nx = 0.85 * nx + rng.gaussian() * 2
            ny = 0.85 * ny + rng.gaussian() * 2
            let q = LocalProjection(origin: p).unproject(x: nx, y: ny)
            raw.append(GeoSample(timestamp: t, latitude: q.latitude, longitude: q.longitude, altitude: 30,
                                 horizontalAccuracy: rng.uniform(5, 12), speed: max(0, speed + rng.gaussian() * 0.15),
                                 course: 75, motion: .walking, motionConfidence: 0.8))
            s += speed * 2
            t = t.addingTimeInterval(2)
        }
        return filtered(raw)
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
}
