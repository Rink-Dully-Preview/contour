import XCTest
@testable import ContourCore

/// Issue #4: station-to-station rail rides are trains, long trips are never left as "Trip ?", speeds rule out
/// impossible modes, and one correction teaches the route in both directions.
final class ModeDecoderTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var rail: [GeoPoint] { DemoRoutes.yamanote }
    private var stations: [Double] {
        [DemoScenario.fraction(of: GeoPoint(35.6702, 139.7027), along: rail),
         DemoScenario.fraction(of: GeoPoint(35.6830, 139.7020), along: rail)]
    }

    private var railLine: TransitLine {
        TransitLine(id: 7, name: "Yamanote Line", localName: "山手線", kind: .train, paths: [rail],
                    stations: DemoScenario.stations.prefix(4).map {
                        TransitStation(name: "Station", localName: nil, point: $0)
                    })
    }

    private func pocketRide(_ path: [GeoPoint], seed: UInt64, reverse: Bool = false) -> [GeoSample] {
        Self.pocketRide(path, stations: stations, seed: seed, reverse: reverse, start: t0)
    }

    /// A ride as a phone in a pocket records it: GPS speed noisy, fixes every few seconds, CoreMotion mostly
    /// unsure or "stationary" on smooth track.
    static func pocketRide(_ path: [GeoPoint], stations: [Double], seed: UInt64, reverse: Bool = false,
                           start t0: Date) -> [GeoSample] {
        var b = TrackBuilder(seed: seed, start: t0, baseAltitude: 30)
        b.stay(at: reverse ? path.last! : path.first!, minutes: 5, interval: 20)
        let route = reverse ? Array(path.reversed()) : path
        let stops = stations.map { reverse ? 1 - $0 : $0 }.sorted()
        b.travel(route, style: .train, stopsAt: stops)
        b.stay(at: route.last!, minutes: 5, interval: 20)
        var rng = SeededRandom(seed: seed &+ 99)
        return b.samples.enumerated().compactMap { i, s in
            guard i % 3 == 0 || s.speed < 0.5 else { return nil }
            var s = s
            if s.speed > 0.5 {
                s.speed = max(0, s.speed + rng.gaussian() * 2.2)
                s.horizontalAccuracy = rng.uniform(15, 55)
                let roll = rng.uniform()
                s.motion = roll < 0.45 ? .unknown : roll < 0.75 ? .stationary : .automotive
                s.motionConfidence = s.motion == .unknown ? 0 : rng.uniform(0.4, 0.8)
            }
            return s
        }
    }

    private func trips(_ drafts: [SegmentDraft]) -> [SegmentDraft] { drafts.filter { $0.kind == .trip } }

    func testStationToStationRailIsTrain() {
        var b = TrackBuilder(seed: 5, start: t0, baseAltitude: 30)
        b.stay(at: rail.first!, minutes: 6, interval: 20)
        b.travel(rail, style: .train, stopsAt: stations)
        b.stay(at: rail.last!, minutes: 6, interval: 20)
        let samples = SegmenterTests.filtered(b.samples)
        for (name, context) in [("stations", DemoScenario.context), ("none", ClassifierContext()),
                                ("network", ClassifierContext(transit: TransitNetwork(lines: [railLine])))] {
            let drafts = TimelineSegmenter.segment(samples, context: context)
            print("RAIL \(name): " + trips(drafts).map(\.mode.rawValue).joined(separator: ","))
            if name != "none" {
                XCTAssertEqual(trips(drafts).map(\.mode), [.train], "\(name)\n" + TraceReplay.describe(drafts))
            } else {
                // Without stations or a corridor it may be a car or a bus, but it is one motorised ride.
                XCTAssertEqual(trips(drafts).count, 1, TraceReplay.describe(drafts))
                XCTAssertTrue(trips(drafts).allSatisfy { $0.mode.isMotorised }, TraceReplay.describe(drafts))
            }
        }
    }

    func testPocketRideAlongARailCorridorIsTrain() {
        let network = TransitNetwork(lines: [railLine])
        for seed: UInt64 in [1, 2, 3] {
            for reverse in [false, true] {
                let ride = pocketRide(rail, seed: seed, reverse: reverse)
                let drafts = TimelineSegmenter.segment(ride, context: ClassifierContext(transit: network))
                let train = Scenario.time(in: .train, drafts)
                let moving = trips(drafts).reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
                XCTAssertGreaterThan(train / moving, 0.9, "seed \(seed) reverse \(reverse)\n\(TraceReplay.describe(drafts))")
            }
        }
    }

    func testOneCorrectionTeachesTheRouteBothWays() {
        // Without station or corridor data, a noisy ride can come out as a car or a bus.
        let first = pocketRide(rail, seed: 11)
        let before = TimelineSegmenter.segment(first)
        print("ROUTE MEMORY before: " + trips(before).map(\.mode.rawValue).joined(separator: ", "))
        // The person fixes it once...
        guard let leg = trips(before).max(by: { $0.stats.distance < $1.stats.distance }),
              let learned = RouteMemory.learn([], path: leg.samples.map(\.point), mode: .train,
                                              duration: leg.end.timeIntervalSince(leg.start), now: t0)
        else { return XCTFail("nothing to learn") }
        let memory = RouteMemory(entries: learned.entries)
        // ...and later rides, either way, are trains with no further taps.
        for (seed, reverse) in [(UInt64(12), false), (13, true), (14, true)] {
            let ride = pocketRide(rail, seed: seed, reverse: reverse)
            let drafts = TimelineSegmenter.segment(ride, context: ClassifierContext().with(memory: memory, now: t0))
            let train = Scenario.time(in: .train, drafts)
            let moving = trips(drafts).reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
            XCTAssertGreaterThan(train / moving, 0.9, "seed \(seed) reverse \(reverse)\n\(TraceReplay.describe(drafts))")
        }
    }

    func testRouteMemoryNeverMakesAWalkATrain() {
        guard let learned = RouteMemory.learn([], path: rail, mode: .train, duration: 600, now: t0) else {
            return XCTFail("nothing learned")
        }
        let memory = RouteMemory(entries: learned.entries)
        let walk = Scenario.walk(Array(rail.prefix(12)), from: t0, seed: 3)
        let drafts = TimelineSegmenter.segment(walk, context: ClassifierContext().with(memory: memory, now: t0))
        XCTAssertEqual(trips(drafts).map(\.mode), [.walking], TraceReplay.describe(drafts))
    }

    func testRouteMemoryFadesAndMerges() {
        let path = rail
        var entries = RouteMemory.learn([], path: path, mode: .train, duration: 600, now: t0)!.entries
        // The same leg the other way is the same entry, one more hit.
        entries = RouteMemory.learn(entries, path: path.reversed(), mode: .train, duration: 640, now: t0)!.entries
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].hitCount, 2)
        let mid = Geo.point(along: path, at: 0.5)!
        let fresh = RouteMemory(entries: entries).prior(at: mid, speed: 15, now: t0)[.train] ?? 0
        let year = RouteMemory(entries: entries).prior(at: mid, speed: 15, now: t0.addingTimeInterval(365 * 86_400))[.train] ?? 0
        XCTAssertGreaterThan(fresh, 1)
        XCTAssertLessThan(year, fresh / 3)
        XCTAssertLessThanOrEqual(fresh, RouteMemory.maximumPrior)
        // Walking pace and off-route points get nothing.
        XCTAssertNil(RouteMemory(entries: entries).prior(at: mid, speed: 1.3, now: t0)[.train])
        XCTAssertNil(RouteMemory(entries: entries).prior(at: Geo.destination(from: mid, distance: 400, bearing: 90),
                                                         speed: 15, now: t0)[.train])
        // Another mode for the same leg is remembered beside it, and the first counts one hit less.
        entries = RouteMemory.learn(entries, path: path, mode: .subway, duration: 600, now: t0)!.entries
        XCTAssertEqual(entries.map(\.mode), [.train, .subway])
        XCTAssertEqual(entries.map(\.hitCount), [1, 1])
        entries = RouteMemory.learn(entries, path: path, mode: .subway, duration: 600, now: t0)!.entries
        XCTAssertEqual(entries.map(\.mode), [.train, .subway])
        entries = RouteMemory.learn(entries, path: path.reversed(), mode: .driving, duration: 600, now: t0)!.entries
        XCTAssertEqual(entries.map(\.mode), [.subway, .driving])
        XCTAssertEqual(entries.map(\.hitCount), [1, 1])
    }

    func testLongSparseTripIsNeverLeftUnknown() {
        var unknown = 0.0, total = 0.0
        for route in SyntheticTrack.Route.allCases where route != .flight {
            for seed: UInt64 in [14, 62, 117] {
                let track = SyntheticTrack.generate([route], seed: seed, cadence: nil)
                for d in trips(TimelineSegmenter.segment(track.samples, context: track.context)) {
                    let t = d.end.timeIntervalSince(d.start)
                    total += t
                    if d.mode == .unknown && d.stats.distance >= 200 { unknown += t }
                    if d.mode != .unknown && d.confidence > 0.45 {
                        XCTAssertEqual(d.mode, route.mode, "a confident guess must be right")
                    }
                }
            }
        }
        print(String(format: "MODES sparse unknown share %.1f%%", 100 * unknown / max(1, total)))
        XCTAssertLessThan(unknown / total, 0.05)
    }

    func testWalkingIsRuledOutAtVehicleSpeed() {
        // CoreMotion insists on "walking" but the fixes cover 300 m a minute.
        let path = [GeoPoint(35.66, 139.70), Geo.destination(from: GeoPoint(35.66, 139.70), distance: 1_500, bearing: 80)]
        let fast = Scenario.walk(path, from: t0, speed: 5, every: 2, seed: 8).map { s -> GeoSample in
            var s = s
            s.speed = -1
            s.motion = .walking
            s.motionConfidence = 0.9
            return s
        }
        let legs = ModeDecoder.decode(fast, context: ClassifierContext())
        XCTAssertFalse(legs.contains { $0.mode == .walking }, legs.map(\.mode.rawValue).joined(separator: ","))
    }

    func testCandidatesRankTheAlternatives() {
        let bike = SyntheticTrack.generate([.streetBike], seed: 209, cadence: 1)
        let legs = ModeDecoder.decode(bike.samples, context: bike.context)
        XCTAssertEqual(legs.first?.mode, .cycling)
        XCTAssertEqual(legs.first?.candidates.first, .cycling)
        XCTAssertFalse(legs.first?.candidates.contains(.unknown) ?? true)
        XCTAssertGreaterThanOrEqual(legs.first?.candidates.count ?? 0, 3)
        let picks = TransportMode.quickPicks(current: .cycling, candidates: legs.first?.candidates ?? [])
        XCTAssertEqual(picks.first, .cycling)
        XCTAssertEqual(picks.last, .unknown)
        XCTAssertEqual(picks.count, 6)
        XCTAssertEqual(Set(picks).count, 6)
    }

    /// The accuracy report the issue asks for: share of time right per true mode, dense and sparse.
    func testAccuracyPerClass() {
        for cadence: Int? in [1, nil] {
            var right: [TransportMode: Double] = [:], all: [TransportMode: Double] = [:]
            for route in SyntheticTrack.Route.allCases {
                for seed: UInt64 in [14, 62, 117] {
                    let track = SyntheticTrack.generate([.walk, route, .walk], seed: seed, cadence: cadence)
                    let drafts = TimelineSegmenter.segment(track.samples, context: track.context)
                    for truth in track.truth {
                        all[truth.mode, default: 0] += truth.end.timeIntervalSince(truth.start)
                        for d in drafts where d.kind == .trip && d.mode == truth.mode {
                            right[truth.mode, default: 0] += max(0, min(truth.end, d.end).timeIntervalSince(max(truth.start, d.start)))
                        }
                    }
                }
            }
            let rows = all.keys.sorted { $0.rawValue < $1.rawValue }.map { mode in
                String(format: "%@ %.0f%%", mode.rawValue, 100 * (right[mode] ?? 0) / all[mode]!)
            }
            print("MODES per class \(cadence.map { "\($0)s" } ?? "sparse"): " + rows.joined(separator: ", "))
            if cadence != nil {
                for (mode, t) in all where mode != .airplane {
                    XCTAssertGreaterThan((right[mode] ?? 0) / t, 0.85, "\(mode.rawValue) dense accuracy")
                }
            } else {
                // Sparse fixes cannot tell most modes apart; walking and flying must still come out right.
                for mode in [TransportMode.walking, .airplane] {
                    XCTAssertGreaterThan((right[mode] ?? 0) / (all[mode] ?? 1), 0.7, "\(mode.rawValue) sparse accuracy")
                }
            }
        }
    }
}
