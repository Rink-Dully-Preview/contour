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

    /// Issue #5: a ride on a known line is drawn along its track (display only), in both directions, with the
    /// dashed stretch of a tunnel following the track too; fixes beside the track are never snapped to it.
    func testRideIsDrawnAlongTheTrack() throws {
        let network = TransitNetwork(lines: [line(1, "Test Line"), line(2, "Far Line", offset: 900)])
        let track = network.lines[0].paths[0]
        for reverse in [false, true] {
            let path = reverse ? Array(track.reversed()) : track
            var fixes = ride(along: path, seed: 11)
            // A tunnel: no fixes over the middle fifth, so that step is an estimated (dashed) run.
            let n = fixes.count
            fixes.removeSubrange((2 * n / 5)..<(3 * n / 5))
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            var times: [Date] = []
            for i in fixes.indices { times.append(start.addingTimeInterval(Double(i) * 4 + (i >= 2 * n / 5 ? 150 : 0))) }
            let lead = Geo.destination(from: fixes[0], distance: 80, bearing: 200)
            let out = Geo.destination(from: fixes.last!, distance: 70, bearing: 20)
            let points = [lead] + fixes + [out]
            let times2 = [start.addingTimeInterval(-60)] + times + [times.last!.addingTimeInterval(60)]
            let runs = EstimatedGaps.runs(points: points, times: times2, hasLeadIn: true, hasLeadOut: true)
            XCTAssertTrue(runs.contains(where: \.isEstimated))
            let drawn = try XCTUnwrap(network.trackRuns(points: points, accuracies: points.map { _ in 10 }, runs: runs,
                                                        leadIn: true, leadOut: true, line: "Test Line", mode: .train))
            XCTAssertEqual(drawn.count, runs.count)
            let all = drawn.flatMap { $0 }
            XCTAssertEqual(all.first, lead)
            XCTAssertEqual(all.last, out)
            // Everything but the two short connectors lies on the track.
            let onTrack = all.dropFirst().dropLast().filter { network.linesNear($0, within: 1, rail: true)[0] != nil }
            XCTAssertEqual(onTrack.count, all.count - 2, "reverse \(reverse)")
            // The tunnel follows the track's vertices instead of one straight chord.
            let tunnel = try XCTUnwrap(zip(runs, drawn).first { $0.0.isEstimated && $0.0.range.lowerBound > 0 }?.1)
            XCTAssertGreaterThan(tunnel.count, 4)
            // Drawn in the direction travelled, never doubling back.
            let positions: [Int] = all.dropFirst().dropLast().map { (p: GeoPoint) -> Int in
                var best = 0
                for k in track.indices where Geo.distance(track[k], p) < Geo.distance(track[best], p) { best = k }
                return best
            }
            for k in positions.indices.dropFirst() {
                let step: Int = reverse ? positions[k - 1] - positions[k] : positions[k] - positions[k - 1]
                XCTAssertGreaterThanOrEqual(step, -1, "reverse \(reverse) at \(k)")
            }
        }
        // Fixes 200 m beside the track: not this line's route, so nothing is snapped.
        let road = line(9, "Road", offset: 200).paths[0]
        let beside = ride(along: road, seed: 12)
        let times = beside.indices.map { Date(timeIntervalSince1970: 1_800_000_000 + Double($0) * 4) }
        let runs = EstimatedGaps.runs(points: beside, times: times)
        XCTAssertNil(network.trackRuns(points: beside, accuracies: beside.map { _ in 10 }, runs: runs,
                                       leadIn: false, leadOut: false, line: "Test Line", mode: .train))
        // A bus is never drawn on a rail track, and an unknown name finds nothing.
        let fixes = ride(along: track, seed: 13)
        let r = EstimatedGaps.runs(points: fixes, times: fixes.indices.map { Date(timeIntervalSince1970: Double($0) * 4) })
        XCTAssertNil(network.trackRuns(points: fixes, accuracies: fixes.map { _ in 10 }, runs: r, leadIn: false,
                                       leadOut: false, line: "Test Line", mode: .bus))
        XCTAssertNil(network.trackRuns(points: fixes, accuracies: fixes.map { _ in 10 }, runs: r, leadIn: false,
                                       leadOut: false, line: "Other Line", mode: .train))
    }

    /// A silent leg between two stations is drawn along the track between them, ends included.
    func testSilentLegTrackBetweenStations() throws {
        let network = TransitNetwork(lines: [line(1, "Test Line")])
        let l = network.lines[0]
        let a = Geo.destination(from: l.stations[1].point, distance: 60, bearing: 90)
        let b = Geo.destination(from: l.stations[3].point, distance: 60, bearing: 270)
        let path = try XCTUnwrap(network.track(from: a, to: b, line: "Test Line"))
        XCTAssertEqual(path.first, a)
        XCTAssertEqual(path.last, b)
        XCTAssertTrue(path.dropFirst().dropLast().allSatisfy { network.linesNear($0, within: 1)[0] != nil })
        XCTAssertGreaterThan(Geo.pathLength(path), Geo.distance(a, b))
        XCTAssertNil(network.track(from: a, to: Geo.destination(from: b, distance: 2_000, bearing: 345), line: "Test Line"))
    }

    func testPlaceWordsDoNotIdentifyALine() {
        for pair in [["Seibu Shinjuku Line", "Shonan-Shinjuku Line"],
                     ["Seibu Yurakucho Line", "Tokyo Metro Yurakucho Line"],
                     ["Shonan Monorail Enoshima Line", "Shonan-Shinjuku Line"],
                     ["Sotetsu Shin-Yokohama Line", "Tokyu Shin-Yokohama Line"]] {
            XCTAssertNil(TransitNetwork.commonName(pair))
            XCTAssertNil(TransitNetwork.commonName(Array(pair.reversed())))
        }
    }

    /// Names that mean one line fold into the shortest; parallel tracks are told apart by where the ride stopped.
    func testCommonNamesAndStopsSettleParallelTracks() {
        XCTAssertEqual(TransitNetwork.commonName(["JR Chuo Line", "JR Chuo Rapid Line", "JR Chuo JC Section Line"]),
                       "JR Chuo Line")
        XCTAssertEqual(TransitNetwork.commonName(["Test Line", "Test & Branch Lines"]), "Test Line")
        XCTAssertNil(TransitNetwork.commonName(["JR Yamanote Line", "JR Saikyo Line"]))
        XCTAssertEqual(TransitNetwork.commonName(["JR East Tokaido Line", "JR Tokaido Main Line"]), "JR Tokaido Line")
        // Sharing only the operator is not one line.
        XCTAssertNil(TransitNetwork.commonName(["Tokyu Toyoko Line", "Tokyu Meguro Line"]))
        XCTAssertNil(TransitNetwork.commonName(["Tokyo Metro Ginza Line", "Tokyo Metro Hanzomon Line"]))

        // Two lines on tracks 12 m apart: the loop line stops at all five stations, the rapid line at three.
        let loop = line(1, "Loop Line")
        let rapid = TransitLine(id: 2, name: "Rapid Line", localName: nil, kind: .train,
                                paths: line(2, "x", offset: 12).paths,
                                stations: [loop.stations[0], loop.stations[2], loop.stations[4]])
        let context = ClassifierContext(transit: TransitNetwork(lines: [loop, rapid]))
        func ride(stoppingAt stops: [Double], seed: UInt64) -> SegmentDraft? {
            var b = TrackBuilder(seed: seed, start: Date(timeIntervalSince1970: 1_800_000_000), baseAltitude: 20)
            b.stay(at: loop.stations[0].point, minutes: 6, interval: 20)
            b.travel(loop.paths[0], style: .train, stopsAt: stops)
            b.stay(at: loop.stations[4].point, minutes: 6, interval: 20)
            return TimelineSegmenter.segment(b.samples, context: context).first { $0.kind == .trip }
        }
        // It stopped where only the loop line stops: the loop line.
        XCTAssertEqual(ride(stoppingAt: [0.25, 0.5, 0.75], seed: 21)?.routeName, "Loop Line")
        // It stopped only where both stop: no way to tell, so no name.
        let unsure = ride(stoppingAt: [0.5], seed: 22)
        XCTAssertNotNil(unsure)
        XCTAssertNil(unsure?.routeName)
    }

    /// The bundled index names a ride on a public line it covers (Tokyo Metro Ginza Line, Shibuya–Asakusa).
    func testBundledNetworkNamesARide() throws {
        let network = TransitNetwork.bundled
        let ginza = try XCTUnwrap(network.lines.first { $0.name == "Tokyo Metro Ginza Line" })
        let path = try XCTUnwrap(ginza.paths.max { Geo.pathLength($0) < Geo.pathLength($1) })
        let cum = Geo.cumulativeDistances(path)
        let stretch = stride(from: 0.2, through: 0.8, by: 0.01).compactMap { Geo.point(along: path, cumulative: cum, at: $0) }
        var b = TrackBuilder(seed: 31, start: Date(timeIntervalSince1970: 1_800_000_000), baseAltitude: 20)
        b.stay(at: stretch[0], minutes: 6, interval: 20)
        b.travel(stretch, style: .train, stopsAt: [0.3, 0.6])
        b.stay(at: stretch[stretch.count - 1], minutes: 6, interval: 20)
        let drafts = TimelineSegmenter.segment(b.samples, context: ClassifierContext(transit: network))
        let trip = drafts.first { $0.kind == .trip }
        XCTAssertEqual(trip?.routeName, "Tokyo Metro Ginza Line", TraceReplay.describe(drafts))
        XCTAssertEqual(trip?.mode, .subway, TraceReplay.describe(drafts))
    }

    /// The rail index must stay cheap: the live recorder re-segments its tail every 45 s with it. A demo day with
    /// the bundled network may cost at most three times as much as without (it cost nine times before fixes were
    /// cached, and about 1.2 times since). Measured in CPU time, the best of five runs each, so a busy runner
    /// stretches neither side of the ratio.
    func testBundledNetworkKeepsSegmentingCheap() throws {
        let network = TransitNetwork.bundled
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let samples = DemoScenario.cityDay(on: calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000)),
                                           calendar: calendar)
        let plain = TestSupport.cost { _ = TimelineSegmenter.segment(samples, context: ClassifierContext()) }
        let bundled = TestSupport.cost {
            _ = TimelineSegmenter.segment(samples, context: ClassifierContext(transit: network))
        }
        XCTAssertGreaterThan(plain, 0)
        XCTAssertLessThan(bundled, 3 * plain, "plain \(plain) s, bundled \(bundled) s of CPU")
    }

    func testBundledNetworkLoads() throws {
        let lines = TransitNetwork.bundled.lines
        XCTAssertGreaterThanOrEqual(lines.count, 120)
        XCTAssertGreaterThanOrEqual(lines.reduce(0) { $0 + $1.stations.count }, 2_400)
        let yamanote = try XCTUnwrap(lines.first { $0.name == "JR Yamanote Line" })
        XCTAssertGreaterThanOrEqual(yamanote.stations.count, 25)
        XCTAssertTrue(yamanote.stations.contains { $0.name == "Shibuya" || $0.localName == "渋谷" })

        func valid(_ p: GeoPoint) -> Bool {
            (-90...90).contains(p.latitude) && (-180...180).contains(p.longitude)
        }
        for line in lines {
            XCTAssertFalse(line.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(line.paths.isEmpty, line.name)
            for path in line.paths {
                XCTAssertGreaterThanOrEqual(path.count, 2, line.name)
                XCTAssertTrue(path.allSatisfy(valid), line.name)
                XCTAssertGreaterThan(Geo.pathLength(path), 0, line.name)
            }
            XCTAssertFalse(line.stations.isEmpty, line.name)
            for station in line.stations {
                XCTAssertTrue(valid(station.point), line.name)
                XCTAssertFalse(station.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, line.name)
            }
        }
    }
}
