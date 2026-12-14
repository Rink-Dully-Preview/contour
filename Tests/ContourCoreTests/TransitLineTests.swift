import XCTest
@testable import ContourCore

/// Issue #9: naming the line a transit trip rode from a bundled corridor, never with a wrong name.
final class TransitLineTests: XCTestCase {
    private let west = GeoPoint(35.6812, 139.7671) // Tokyo Station
    private var east: GeoPoint { Geo.destination(from: west, distance: 6_000, bearing: 75) }

    /// A gently curving line from `west` to `east` with stations every 1.5 km.
    private func line(_ id: Int, _ name: String, kind: TransitLine.Kind = .train, offset: Double = 0) -> TransitLine {
        let path = (0...30).map { i -> GeoPoint in
            let f = Double(i) / 30
            let p = Geo.interpolate(west, east, f)
            return Geo.destination(from: p, distance: 120 * sin(f * .pi) + offset, bearing: 345)
        }
        let cum = Geo.cumulativeDistances(path)
        let stations = (0...4).map { k in
            TransitStation(name: "\(name) \(k)", localName: nil,
                           point: Geo.point(along: path, cumulative: cum, at: Double(k) / 4)!)
        }
        return TransitLine(id: id, name: name, localName: nil, kind: kind, paths: [path], stations: stations)
    }

    /// A ride along `path` from 5 % to 95 % of it, a fix every 50 m with a little noise.
    private func ride(along path: [GeoPoint], seed: UInt64) -> [GeoPoint] {
        var rng = SeededRandom(seed: seed)
        let cum = Geo.cumulativeDistances(path)
        return stride(from: 0.05, through: 0.95, by: 50 / cum.last!).map { f in
            let p = Geo.point(along: path, cumulative: cum, at: f)!
            return LocalProjection(origin: p).unproject(x: rng.gaussian() * 6, y: rng.gaussian() * 6)
        }
    }

    func testRightLineIsNamed() {
        let network = TransitNetwork(lines: [line(1, "Test Line"), line(2, "Far Line", offset: 900)])
        let path = network.lines[0].paths[0]
        for seed: UInt64 in [1, 2, 3] {
            for points in [ride(along: path, seed: seed), ride(along: path.reversed(), seed: seed)] {
                let m = network.match(points: points, mode: .train)
                XCTAssertEqual(m?.name, "Test Line")
                XCTAssertGreaterThan(m?.confidence ?? 0, 0.6)
                XCTAssertNotNil(m?.from)
                XCTAssertNotNil(m?.to)
            }
        }
    }

    func testCrossingPathIsNotNamed() {
        // Crossing the line at right angles: near it only briefly, and in the wrong direction.
        let network = TransitNetwork(lines: [line(1, "Test Line")])
        let mid = Geo.point(along: network.lines[0].paths[0], at: 0.5)!
        let a = Geo.destination(from: mid, distance: 2_000, bearing: 165)
        let b = Geo.destination(from: mid, distance: 2_000, bearing: 345)
        XCTAssertNil(network.match(points: ride(along: [a, b], seed: 4), mode: .train))
    }

    func testParallelRoadIsNotNamed() {
        // A road 200 m beside the track: never within the corridor.
        let network = TransitNetwork(lines: [line(1, "Test Line")])
        let road = line(9, "Road", offset: 200).paths[0]
        XCTAssertNil(network.match(points: ride(along: road, seed: 5), mode: .train))
        XCTAssertEqual(network.corridorShare(ride(along: road, seed: 5), within: 30), 0)
    }

    func testSharedTrackIsNotGuessed() {
        // Two different lines on the same track: no name rather than a coin toss.
        let network = TransitNetwork(lines: [line(1, "North Line"), line(2, "Through Line")])
        XCTAssertNil(network.match(points: ride(along: network.lines[0].paths[0], seed: 6), mode: .train))
    }

    func testSegmenterNamesTheTripAndSilentLegFollowsTheTrack() {
        let l = line(1, "Test Line")
        let network = TransitNetwork(lines: [l])
        let context = ClassifierContext(transit: network)
        // A ride along the line, recorded at 1 Hz, between two stays at its end stations.
        var b = TrackBuilder(seed: 7, start: Date(timeIntervalSince1970: 1_800_000_000), baseAltitude: 20)
        b.stay(at: l.stations[0].point, minutes: 6, interval: 20)
        b.travel(l.paths[0], style: .train, stopsAt: [0.25, 0.5, 0.75])
        b.stay(at: l.stations[4].point, minutes: 6, interval: 20)
        let drafts = TimelineSegmenter.segment(b.samples, context: context)
        let trip = drafts.first { $0.kind == .trip }
        XCTAssertEqual(trip?.mode, .train, TraceReplay.describe(drafts))
        XCTAssertEqual(trip?.routeName, "Test Line", TraceReplay.describe(drafts))

        // The same ride with the app suspended: one silent leg, drawn and measured along the track.
        var s = TrackBuilder(seed: 8, start: Date(timeIntervalSince1970: 1_800_000_000), baseAltitude: 20)
        s.stay(at: l.stations[0].point, minutes: 12, interval: 2)
        let a = s.samples.last!.timestamp
        var t = TrackBuilder(seed: 9, start: a.addingTimeInterval(14 * 60), baseAltitude: 20)
        t.stay(at: l.stations[4].point, minutes: 12, interval: 2)
        let silent = TimelineSegmenter.segment(s.samples + t.samples, context: context)
        let leg = silent.first { $0.kind == .trip }
        XCTAssertEqual(leg?.mode, .train, TraceReplay.describe(silent))
        XCTAssertEqual(leg?.routeName, "Test Line", TraceReplay.describe(silent))
        XCTAssertEqual(leg?.stats.distance ?? 0, Geo.pathLength(l.paths[0]), accuracy: 400)
        XCTAssertGreaterThan(leg?.stats.distance ?? 0, Geo.distance(l.stations[0].point, l.stations[4].point))
    }

    func testBundledNetworkLoads() {
        let network = TransitNetwork.bundled
        // Empty until scripts/build_transit_index.py has run; then every line has track and a name.
        for line in network.lines.prefix(50) {
            XCTAssertFalse(line.name.isEmpty)
            XCTAssertFalse(line.paths.isEmpty)
        }
        print("TRANSIT bundled lines \(network.lines.count), stations \(network.lines.reduce(0) { $0 + $1.stations.count })")
    }
}
