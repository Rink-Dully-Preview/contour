import XCTest
@testable import ContourCore

/// Audit A6 and A8 (EP-6, EP-11): being near a track is not riding it. A car on the road beside a line stays a
/// car and gets no line name, and a silence is only a train ride between two stations.
final class RailCorridorTests: XCTestCase {
    private typealias S = Scenario
    private let west = GeoPoint(35.6812, 139.7671) // Tokyo Station
    private var east: GeoPoint { Geo.destination(from: west, distance: 6_000, bearing: 75) }

    /// A straight line from `west` to `east` with five stations 1.5 km apart.
    private var line: TransitLine {
        let stations = (0...4).map { k in
            TransitStation(name: "Station \(k)", localName: nil, point: Geo.interpolate(west, east, Double(k) / 4))
        }
        return TransitLine(id: 1, name: "Test Line", localName: nil, kind: .train, paths: [[west, east]],
                           stations: stations)
    }

    private var context: ClassifierContext { ClassifierContext(transit: TransitNetwork(lines: [line])) }

    private func trips(_ samples: [GeoSample], _ context: ClassifierContext) -> [SegmentDraft] {
        TimelineSegmenter.segment(samples, context: context).filter { $0.kind == .trip }
    }

    // MARK: A6 (EP-6)

    func testACarOnTheRoadBesideTheTrackStaysACarWithoutALineName() {
        // 25 m beside the track for its whole length, stopping at lights between the stations.
        let road = [west, east].map { Geo.destination(from: $0, distance: 25, bearing: 165) }
        for seed: UInt64 in [1, 2, 3] {
            for stops in [[0.12, 0.4, 0.63, 0.88], [0.3, 0.62], []] {
                let car = EngineScenarios.ride(.car, along: road, seed: seed, stops: stops)
                let found = trips(car, context)
                let text = "seed \(seed), stops \(stops): \(found.map { "\($0.mode.rawValue) \($0.routeName ?? "-")" })"
                XCTAssertEqual(found.map(\.mode), [.driving], text)
                XCTAssertNil(found.first?.routeName, text)
            }
        }
    }

    func testATrainThatStopsAtTheStationsIsStillATrainWithItsName() {
        // The same geometry on the track, stopping where the stations are: with poor fixes too.
        for seed: UInt64 in [1, 2, 3] {
            let train = EngineScenarios.ride(.train, along: [west, east], seed: seed, stops: [0.25, 0.5, 0.75])
            let found = trips(train, context)
            XCTAssertEqual(found.map(\.mode), [.train], "seed \(seed)")
            XCTAssertEqual(found.first?.routeName, "Test Line", "seed \(seed)")
            let pocket = ModeDecoderTests.pocketRide([west, east], stations: [0.25, 0.5, 0.75], seed: seed, start: S.t0)
            let noisy = trips(pocket, context)
            XCTAssertEqual(noisy.map(\.mode), [.train], "pocket, seed \(seed)")
            XCTAssertEqual(noisy.first?.routeName, "Test Line", "pocket, seed \(seed)")
        }
    }

    func testCarsBesideBundledLinesAreNotNamedAfterThem() throws {
        let network = TransitNetwork.bundled
        try XCTSkipIf(network.isEmpty, "TransitData not generated")
        let bundled = ClassifierContext(transit: network)
        for name in ["Odakyu Odawara Line", "JR Chuo Rapid Line", "Keio Railway Keio Line"] {
            for offset in [0.0, 25] {
                let street = try XCTUnwrap(EngineScenarios.street(beside: name, offset: offset, network: network), name)
                for stops in [[0.25, 0.5, 0.8], []] {
                    let car = EngineScenarios.ride(.car, along: street, seed: 9, stops: stops)
                    let found = trips(car, bundled)
                    let text = "\(Int(offset)) m beside \(name), stops \(stops): "
                        + found.map { "\($0.mode.rawValue) \($0.routeName ?? "-")" }.joined(separator: ", ")
                    XCTAssertEqual(found.map(\.mode), [.driving], text)
                    XCTAssertNil(found.first?.routeName, text)
                }
            }
        }
    }

    func testRailBehaviourComesFromWhereTheRideStopped() {
        let station = west
        func window(stops: [GeoPoint], speed: Double = 12) -> SegmentFeatures {
            var f = SegmentFeatures()
            f.stopPoints = stops
            f.p85Speed = speed
            return f
        }
        let isStation: (GeoPoint) -> Bool = { Geo.distance($0, station) <= 200 }
        let light = Geo.destination(from: station, distance: 600, bearing: 75)
        XCTAssertEqual(ModeDecoder.railBehaviour(window(stops: [station, station]), isStation: isStation), 1)
        XCTAssertEqual(ModeDecoder.railBehaviour(window(stops: [light, light]), isStation: isStation), 0)
        XCTAssertEqual(ModeDecoder.railBehaviour(window(stops: [station, light]), isStation: isStation), 0.25)
        // No stop in the window: only a pace above street traffic counts.
        XCTAssertEqual(ModeDecoder.railBehaviour(window(stops: [], speed: 14), isStation: isStation), 0)
        XCTAssertEqual(ModeDecoder.railBehaviour(window(stops: [], speed: 22), isStation: isStation), 1)

        // The corridor boost follows it: no behaviour, no boost.
        var evidence: [TransportMode: Double] = [.train: 0.3, .driving: 1]
        ModeDecoder.applyCorridor(&evidence, share: 1, speed: 12, behaviour: 0)
        XCTAssertEqual(evidence, [.train: 0.3, .driving: 1])
        ModeDecoder.applyCorridor(&evidence, share: 1, speed: 12, behaviour: 1)
        XCTAssertGreaterThan(evidence[.train]!, evidence[.driving]!)
    }

    func testGeometryAloneDoesNotNameARide() {
        let network = TransitNetwork(lines: [line])
        let onTrack = EngineScenarios.ride(.car, along: [west, east], seed: 4, stops: [0.12, 0.4, 0.63, 0.88])
        let moving = onTrack.filter { $0.speed > 0.5 || Geo.distance($0.point, west) > 300 && Geo.distance($0.point, east) > 300 }
        // A leg someone (or weak evidence) called a train, along the track, stopping between the stations.
        var draft = TimelineSegmenter.tripDraft(moving, mode: .train, confidence: 0.2)
        XCTAssertNil(TimelineSegmenter.nameLines([draft], context: context)[0].routeName)
        // A confident mode is enough...
        draft.confidence = 0.6
        XCTAssertEqual(TimelineSegmenter.nameLines([draft], context: context)[0].routeName, "Test Line")
        // ...and so are stops at the line's stations.
        let stations = line.stations.map(\.point)
        XCTAssertTrue(network.serves(lineID: 1, stops: [stations[1], stations[2]], from: stations[0], to: stations[4]))
        XCTAssertTrue(network.serves(lineID: 1, stops: [], from: stations[0], to: stations[3]))
        let light = Geo.interpolate(stations[1], stations[2], 0.5)
        XCTAssertFalse(network.serves(lineID: 1, stops: [light, light, stations[2]], from: stations[0], to: stations[4]))
        XCTAssertFalse(network.serves(lineID: 1, stops: [], from: light, to: stations[4]))
        XCTAssertFalse(network.serves(lineID: 99, stops: [stations[1]], from: stations[0], to: stations[4]))
    }
}
