import XCTest
@testable import ContourCore

/// Audit A10 (EP-10, OC-2): a trip's distance is what was travelled, not the length of the path through jittery
/// fixes, and a visit has none.
final class DistanceTests: XCTestCase {
    private typealias S = Scenario
    private let a = Scenario.park
    private var b: GeoPoint { Geo.destination(from: a, distance: 1_000, bearing: 75) }

    private func distance(_ samples: [GeoSample]) -> Double {
        ItemStats.compute(samples: samples, start: samples[0].timestamp, end: samples[samples.count - 1].timestamp).distance
    }

    /// A straight kilometre at walking pace with white position noise and no course (so no Doppler to fuse).
    private func noisyWalk(sigma: Double, speed: Double) -> [GeoSample] {
        var rng = SeededRandom(seed: 4)
        let raw = (0...740).map { i -> GeoSample in
            let p = Geo.interpolate(a, b, Double(i) / 740)
            let q = LocalProjection(origin: p).unproject(x: rng.gaussian() * sigma, y: rng.gaussian() * sigma)
            return GeoSample(timestamp: S.t0.addingTimeInterval(Double(i)), latitude: q.latitude, longitude: q.longitude,
                             horizontalAccuracy: sigma * 1.5, speed: speed, course: -1, motion: .walking,
                             motionConfidence: 0.8)
        }
        return EngineScenarios.filtered(raw)
    }

    func testAStraightKilometreIsAboutAKilometre() {
        let walk = S.walk([a, b], from: S.t0, seed: 3)
        // With a course the filter fuses Doppler: the path was already honest.
        let withCourse = walk.map { s -> GeoSample in
            var s = s
            s.course = 75
            return s
        }
        XCTAssertEqual(distance(EngineScenarios.filtered(withCourse)), 1_000, accuracy: 30)
        // Without one the path through the fixes read 1210 m; with no speed at all, the same.
        XCTAssertEqual(Geo.pathLength(EngineScenarios.filtered(walk).map(\.point)), 1_210, accuracy: 60)
        XCTAssertEqual(distance(EngineScenarios.filtered(walk)), 1_000, accuracy: 70)
        let noSpeed = walk.map { s -> GeoSample in
            var s = s
            s.speed = -1
            return s
        }
        XCTAssertEqual(distance(EngineScenarios.filtered(noSpeed)), 1_000, accuracy: 70)
    }

    func testJitterBetweenTallBuildingsDoesNotDoubleAWalk() {
        // White noise of 3 m and 6 m per fix: the raw path read +64 % and +123 %.
        for (sigma, slack) in [(3.0, 90.0), (6, 120)] {
            for speed in [1.35, -1] {
                let walk = noisyWalk(sigma: sigma, speed: speed)
                XCTAssertGreaterThan(Geo.pathLength(walk.map(\.point)), 1_500)
                XCTAssertEqual(distance(walk), 1_000, accuracy: slack, "σ \(sigma) m, speed \(speed)")
            }
        }
    }

    func testTheDemoDaysTripsMeasureTheirRoutes() {
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let drafts = TimelineSegmenter.segment(EngineScenarios.filtered(raw), context: DemoScenario.context)
        let routes: [TransportMode: [GeoPoint]] = [.running: DemoRoutes.run, .train: DemoRoutes.yamanote,
                                                   .bus: DemoRoutes.bus, .cycling: DemoRoutes.cycle,
                                                   .driving: DemoRoutes.drive]
        for (mode, route) in routes {
            let trip = drafts.first { $0.kind == .trip && $0.mode == mode }
            let truth = Geo.pathLength(route)
            XCTAssertEqual(trip?.stats.distance ?? 0, truth, accuracy: 0.03 * truth + 60, mode.rawValue)
        }
    }

    func testAVisitHasNoDistance() {
        // Ten hours indoors: the path through its drifting fixes is about 10 km.
        let indoor = EngineScenarios.filtered(S.indoor(at: S.building, from: S.t0, hours: 10, seed: 3))
        XCTAssertGreaterThan(Geo.pathLength(indoor.map(\.point)), 5_000)
        let drafts = TimelineSegmenter.segment(indoor)
        XCTAssertEqual(drafts.map(\.kind), [.visit])
        XCTAssertEqual(drafts.first?.stats.distance, 0)
        XCTAssertEqual(drafts.first?.stats.averageSpeed, 0)
        XCTAssertGreaterThan(drafts.first?.stats.duration ?? 0, 9 * 3_600)
        // The recorder too, and every visit of the demo day.
        XCTAssertEqual(TraceReplay.simulateRecorder(indoor).map(\.stats.distance), [0])
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let day = TimelineSegmenter.segment(EngineScenarios.filtered(raw), context: DemoScenario.context)
        for d in day where d.kind == .visit { XCTAssertEqual(d.stats.distance, 0) }
        XCTAssertEqual(day.filter { $0.kind == .visit }.count, 8)
    }

    func testTheOdometerFallsBackToTheHop() {
        func fix(_ seconds: Double, _ metres: Double, speed: Double, accuracy: Double = 5) -> GeoSample {
            let p = Geo.destination(from: a, distance: metres, bearing: 75)
            return GeoSample(timestamp: S.t0.addingTimeInterval(seconds), latitude: p.latitude, longitude: p.longitude,
                             horizontalAccuracy: accuracy, speed: speed)
        }
        // Speed times time between fixes that have one, however the positions jitter.
        XCTAssertEqual(ItemStats.travelled([fix(0, 0, speed: 1.4), fix(10, 30, speed: 1.4)]), 20, accuracy: 0.1)
        // No speed, or a silence: the straight hop.
        XCTAssertEqual(ItemStats.travelled([fix(0, 0, speed: -1), fix(10, 30, speed: 1.4)]), 30, accuracy: 0.1)
        XCTAssertEqual(ItemStats.travelled([fix(0, 0, speed: 1.4), fix(600, 5_000, speed: 1.4)]), 5_000, accuracy: 1)
        // A speed stuck at zero does not hide a ride: the fixes moved 300 m, far beyond their error.
        XCTAssertEqual(ItemStats.travelled([fix(0, 0, speed: 0), fix(10, 300, speed: 0)]), 290, accuracy: 0.1)
        // Standing at a light while the fixes wander adds nothing.
        XCTAssertEqual(ItemStats.travelled([fix(0, 0, speed: 0), fix(10, 8, speed: 0), fix(20, 2, speed: 0)]), 0)
        XCTAssertEqual(ItemStats.travelled([fix(0, 0, speed: 3)]), 0)

        // The lead-in and lead-out are straight hops; a leg without fixes is the hop between them.
        let far = Geo.destination(from: a, distance: 2_000, bearing: 75)
        let silent = ItemStats.compute(samples: [], start: S.t0, end: S.t0.addingTimeInterval(600), leadIn: a, leadOut: far)
        XCTAssertEqual(silent.distance, 2_000, accuracy: 1)
        let led = ItemStats.compute(samples: [fix(0, 100, speed: 2), fix(10, 120, speed: 2)], start: S.t0,
                                    end: S.t0.addingTimeInterval(10), leadIn: a, leadOut: far)
        XCTAssertEqual(led.distance, 100 + 20 + 1_880, accuracy: 1)
    }
}
