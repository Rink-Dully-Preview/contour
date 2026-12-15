import XCTest
@testable import ContourCore

/// Audit A4 (EP-4): a remembered correction tips close calls on its own route, and never relabels a ride whose
/// speed or behaviour does not fit the remembered mode.
final class RouteMemoryTests: XCTestCase {
    private typealias S = Scenario
    private let road = EngineScenarios.road

    private func memory(_ mode: TransportMode, hits: Int = 1, duration: TimeInterval, path: [GeoPoint]? = nil)
        -> ClassifierContext {
        var entries: [RouteMemoryEntry] = []
        for _ in 0..<hits {
            entries = RouteMemory.learn(entries, path: path ?? road, mode: mode, duration: duration, now: S.t0)!.entries
        }
        return ClassifierContext().with(memory: RouteMemory(entries: entries), now: S.t0)
    }

    /// The modes a ride gets without memory and with it.
    private func modes(_ style: TrackBuilder.Style, seed: UInt64, stops: [Double] = [], path: [GeoPoint]? = nil,
                       with context: ClassifierContext) -> (plain: [TransportMode], remembered: [TransportMode]) {
        let samples = EngineScenarios.ride(style, along: path ?? road, seed: seed, stops: stops)
        return (EngineScenarios.modes(TimelineSegmenter.segment(samples)),
                EngineScenarios.modes(TimelineSegmenter.segment(samples, context: context)))
    }

    func testARememberedBusRideDoesNotRelabelOtherModesOnThatRoad() {
        for hits in [1, 3] {
            let bus = memory(.bus, hits: hits, duration: 400)
            for seed: UInt64 in [1, 2, 3] {
                XCTAssertEqual(modes(.cycle, seed: seed, with: bus).remembered, [.cycling], "bus ×\(hits), seed \(seed)")
                XCTAssertEqual(modes(.run, seed: seed, with: bus).remembered, [.running], "bus ×\(hits), seed \(seed)")
                XCTAssertEqual(modes(.walk, seed: seed, with: bus).remembered, [.walking], "bus ×\(hits), seed \(seed)")
                XCTAssertEqual(modes(.car, seed: seed, stops: [0.3, 0.7], with: bus).remembered, [.driving],
                               "bus ×\(hits), seed \(seed)")
                // And the bus itself is still a bus.
                XCTAssertEqual(modes(.bus, seed: seed, stops: [0.2, 0.4, 0.6, 0.8], with: bus).remembered, [.bus],
                               "bus ×\(hits), seed \(seed)")
            }
        }
    }

    func testARememberedDriveDoesNotRelabelABicycleOrARun() {
        for hits in [1, 3] {
            let drive = memory(.driving, hits: hits, duration: 300)
            for seed: UInt64 in [1, 2, 3] {
                XCTAssertEqual(modes(.cycle, seed: seed, with: drive).remembered, [.cycling], "seed \(seed)")
                XCTAssertEqual(modes(.run, seed: seed, with: drive).remembered, [.running], "seed \(seed)")
                XCTAssertEqual(modes(.walk, seed: seed, with: drive).remembered, [.walking], "seed \(seed)")
            }
        }
    }

    func testARememberedBikeRideDoesNotRelabelARunOrChopAWalk() {
        let bike = memory(.cycling, hits: 3, duration: 650)
        for seed: UInt64 in [1, 2, 3] {
            XCTAssertEqual(modes(.run, seed: seed, with: bike).remembered, [.running], "seed \(seed)")
            XCTAssertEqual(modes(.walk, seed: seed, with: bike).remembered, [.walking], "seed \(seed)")
            XCTAssertEqual(modes(.car, seed: seed, stops: [0.3, 0.7], with: bike).remembered, [.driving], "seed \(seed)")
        }
    }

    func testARememberedTrainLegLeavesTheStreetBesideItAlone() {
        let train = memory(.train, duration: 300)
        // 45 m to the side: a car, a bus and a bicycle on the street next to the track.
        let street = road.map { Geo.destination(from: $0, distance: 45, bearing: 160) }
        for seed: UInt64 in [4, 5] {
            let car = modes(.car, seed: seed, stops: [0.3, 0.6], path: street, with: train)
            XCTAssertEqual(car.remembered, car.plain, "car, seed \(seed)")
            XCTAssertEqual(car.remembered, [.driving])
            let bus = modes(.bus, seed: seed, stops: [0.3, 0.6], path: street, with: train)
            XCTAssertEqual(bus.remembered, bus.plain, "bus, seed \(seed)")
            XCTAssertEqual(modes(.cycle, seed: seed, path: street, with: train).remembered, [.cycling])
        }
        // On the track itself a bicycle and a runner are still not trains: only the car and the bus give way.
        for seed: UInt64 in [1, 2, 3] {
            XCTAssertEqual(modes(.cycle, seed: seed, with: train).remembered, [.cycling], "seed \(seed)")
            XCTAssertEqual(modes(.run, seed: seed, with: train).remembered, [.running], "seed \(seed)")
        }
    }

    func testWhereStationsAreKnownADriveThatStopsAtLightsIsNotARememberedTrain() {
        // The app always has station data. A car on the remembered track's own line, stopping at three lights
        // between the stations.
        let stations = [0.0, 0.5, 1.0].map { Geo.interpolate(road[0], road[1], $0) }
        var context = memory(.train, duration: 300)
        context.stationDistance = { p in stations.map { Geo.distance($0, p) }.min() }
        for seed: UInt64 in [1, 2, 3] {
            let car = EngineScenarios.ride(.car, along: road, seed: seed, stops: [0.2, 0.35, 0.8])
            XCTAssertEqual(EngineScenarios.modes(TimelineSegmenter.segment(car, context: context)), [.driving],
                           "seed \(seed)")
        }
    }

    func testThePriorOnlyMultipliesARoadModeAndLiftsATrainPastRoadVehicles() {
        // A close call tips: a bus that had 60 % of the car's evidence wins with one fresh correction...
        var score: [TransportMode: Double] = [.bus: 0.6, .driving: 1.0, .cycling: 0.1]
        ModeDecoder.applyRoutePrior(&score, [.bus: 0.9])
        XCTAssertGreaterThan(score[.bus]!, score[.driving]!)
        XCTAssertEqual(score[.driving], 1.0)
        // ...but a car that only looks 13 % like a bus stays a car, however often the bus was confirmed.
        score = [.bus: 0.13, .driving: 1.0]
        ModeDecoder.applyRoutePrior(&score, [.bus: RouteMemory.maximumPrior])
        XCTAssertLessThan(score[.bus]!, 0.5 * score[.driving]!)
        // No evidence, no prior: nothing is made up for a mode the frame does not support at all.
        score = [.bus: 0, .cycling: 1.0]
        ModeDecoder.applyRoutePrior(&score, [.bus: RouteMemory.maximumPrior])
        XCTAssertEqual(score[.bus], 0)

        // A remembered train beats the car on its own track even from weak evidence (noisy fixes)...
        score = [.train: 0.15, .driving: 1.0, .cycling: 0.2]
        ModeDecoder.applyRoutePrior(&score, [.train: 0.9])
        XCTAssertGreaterThan(score[.train]!, score[.driving]!)
        // ...never a bicycle, whose evidence the car's does not reach...
        score = [.train: 0.01, .driving: 0.2, .cycling: 1.0]
        ModeDecoder.applyRoutePrior(&score, [.train: RouteMemory.maximumPrior])
        XCTAssertLessThan(score[.train]!, score[.cycling]!)
        // ...not once it has faded, and not when the ride stopped where no station is.
        score = [.train: 0.15, .driving: 1.0]
        ModeDecoder.applyRoutePrior(&score, [.train: 0.3])
        XCTAssertLessThan(score[.train]!, score[.driving]!)
        score = [.train: 0.15, .driving: 1.0]
        ModeDecoder.applyRoutePrior(&score, [.train: 0.9], railBehaviour: 0.25)
        XCTAssertLessThan(score[.train]!, score[.driving]!)
        // Two remembered modes: the evidence decides between them.
        score = [.train: 0.15, .driving: 1.0]
        ModeDecoder.applyRoutePrior(&score, [.train: 0.9, .driving: 0.9])
        XCTAssertLessThan(score[.train]!, score[.driving]!)
    }

    func testSpeedBandsAndTheLegsOwnPace() {
        // Running pace gets no bus or car prior, a slow bicycle no cycling prior.
        XCTAssertEqual(RouteMemory.eligibility(.bus, speed: 3), 0)
        XCTAssertEqual(RouteMemory.eligibility(.driving, speed: 3), 0)
        XCTAssertEqual(RouteMemory.eligibility(.cycling, speed: 2), 0)
        XCTAssertEqual(RouteMemory.eligibility(.bus, speed: 8), 1)
        XCTAssertEqual(RouteMemory.eligibility(.train, speed: 0.2), 0.6)
        // A leg remembered at 10 m/s on average: a bicycle at 4.6 m/s is not on that train.
        let train = RouteMemory.learn([], path: road, mode: .train, duration: 300, now: S.t0)!.entry
        XCTAssertFalse(RouteMemory.fits(train, speed: 4.6))
        XCTAssertTrue(RouteMemory.fits(train, speed: 16))
        XCTAssertTrue(RouteMemory.fits(train, speed: 0.2))
        XCTAssertFalse(RouteMemory.fits(train, speed: 40))
        let mid = Geo.interpolate(road[0], road[1], 0.5)
        let memory = RouteMemory(entries: [train])
        XCTAssertNotNil(memory.prior(at: mid, speed: 16, now: S.t0)[.train])
        XCTAssertNil(memory.prior(at: mid, speed: 4.6, now: S.t0)[.train])
        // The corridor is the track, not the street 45 m beside it.
        let beside = Geo.destination(from: mid, distance: 45, bearing: 160)
        XCTAssertNil(memory.prior(at: beside, speed: 16, now: S.t0)[.train])
        XCTAssertNotNil(memory.prior(at: Geo.destination(from: mid, distance: 20, bearing: 160), speed: 16, now: S.t0)[.train])
    }

    func testASilentRideFixedOnceIsRecognisedTheNextDay() {
        // No station data: the commute's silent ride is an unexplained "Trip" until the person names it.
        let monday = EngineScenarios.subwayTrip(rideMinutes: 13, walkAfter: true, seed: 1)
        let first = TimelineSegmenter.segment(monday.samples)
        guard let hop = first.first(where: { $0.kind == .trip && $0.samples.isEmpty }),
              let from = hop.leadIn, let to = hop.leadOut else { return XCTFail(TraceReplay.describe(first)) }
        XCTAssertEqual(hop.mode, .unknown)
        let learned = RouteMemory.learn([], path: [from, to], mode: .subway,
                                        duration: hop.end.timeIntervalSince(hop.start), now: S.t0)
        let context = ClassifierContext().with(memory: RouteMemory(entries: learned?.entries ?? []), now: S.t0)
        // Other days, other fixes, a longer wait on the platform: the same ride.
        for (seed, minutes) in [(UInt64(2), 13.0), (3, 16), (4, 11)] {
            let day = EngineScenarios.subwayTrip(rideMinutes: minutes, walkAfter: true, seed: seed)
            let drafts = TimelineSegmenter.segment(day.samples, context: context)
            XCTAssertEqual(EngineScenarios.modes(drafts), [.walking, .subway, .walking],
                           "seed \(seed)\n\(TraceReplay.describe(drafts))")
        }
        // A silence somewhere else, or one far too slow for that ride, is not it.
        let memory = RouteMemory(entries: learned?.entries ?? [])
        XCTAssertEqual(memory.prior(silentFrom: from, to: to, speed: 6.4, now: S.t0).keys.map { $0 }, [.subway])
        XCTAssertEqual(memory.prior(silentFrom: to, to: from, speed: 6.4, now: S.t0).keys.map { $0 }, [.subway])
        let elsewhere = Geo.destination(from: to, distance: 900, bearing: 10)
        XCTAssertTrue(memory.prior(silentFrom: from, to: elsewhere, speed: 6.4, now: S.t0).isEmpty)
        XCTAssertTrue(memory.prior(silentFrom: from, to: to, speed: 1.2, now: S.t0).isEmpty)
    }
}
