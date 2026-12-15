import XCTest
@testable import ContourCore

final class SkiAnalyzerTests: XCTestCase {
    func testTurningPoints() {
        let alt: [Double] = [100, 100, 130, 160, 150, 120, 90, 95, 140, 141]
        XCTAssertEqual(SkiAnalyzer.turningPoints(alt), [0, 3, 6, 9])
    }

    func testSkiDayRunsAndLifts() {
        let raw = DemoScenario.skiDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let drafts = TimelineSegmenter.segment(SegmenterTests.filtered(raw), context: DemoScenario.context)
        let text = TestSupport.describe(drafts)
        print(text)
        let runs = drafts.filter { $0.mode == .skiing }
        let lifts = drafts.filter { $0.mode == .lift }
        // Eight runs: one lap skis from the top straight to the valley, which is one continuous descent.
        XCTAssertEqual(runs.count, 8, text)
        XCTAssertEqual(lifts.count, 9, text)
        XCTAssertEqual(lifts.filter { $0.detail == "Gondola" }.count, 3, text)
        XCTAssertEqual(lifts.filter { $0.detail == "Chairlift" }.count, 6, text)
        let drop = runs.reduce(0) { $0 + $1.stats.elevationLoss }
        XCTAssertEqual(drop, 6 * 275 + 3 * 625, accuracy: 250, text)
        let maxSpeed = runs.map(\.stats.maxSpeed).max() ?? 0
        XCTAssertGreaterThan(maxSpeed, 13)
        XCTAssertLessThan(maxSpeed, 20)
        let visits = drafts.filter { $0.kind == .visit }.compactMap { DemoScenario.landmarkName(near: $0.center)?.name }
        XCTAssertEqual(visits, ["Happo-one Base", "Usagidaira", "Happo-one Base"], text)
    }

    func testSummary() {
        let raw = DemoScenario.skiDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let samples = SegmenterTests.filtered(raw)
        let segments = SkiAnalyzer.segment(samples)
        XCTAssertTrue(SkiAnalyzer.looksLikeSkiing(segments))
        let summary = SkiAnalyzer.summary(of: segments, samples: samples)
        XCTAssertEqual(summary.runs, 8)
        XCTAssertEqual(summary.topAltitude, 1_680, accuracy: 5)
    }

    /// EF-10: imported fixes and filter restarts carry no speed (-1). Runs and lifts come from distance over
    /// time instead, with every speed missing or only some.
    func testSkiDayWithMissingSpeeds() {
        let samples = SegmenterTests.filtered(DemoScenario.skiDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo))
        func without(_ drop: (Int) -> Bool) -> [GeoSample] {
            samples.enumerated().map { i, s in
                var s = s
                if drop(i) { s.speed = -1 }
                return s
            }
        }
        let measured = SkiAnalyzer.segment(samples)
        for (label, input) in [("none", without { _ in true }), ("mixed", without { $0 % 3 != 0 })] {
            let segments = SkiAnalyzer.segment(input)
            XCTAssertTrue(SkiAnalyzer.looksLikeSkiing(segments), label)
            XCTAssertEqual(segments.filter { $0.kind == .run }.count, measured.filter { $0.kind == .run }.count, label)
            XCTAssertEqual(segments.filter { $0.kind == .lift }.count, measured.filter { $0.kind == .lift }.count, label)
            let top = segments.map(\.maxSpeed).max() ?? 0
            XCTAssertGreaterThan(top, 10, label)
            XCTAssertLessThan(top, 25, label)
        }
        // A fix with no trustworthy neighbour stays at 0, as an unknown speed always did.
        var lonely = without { _ in true }
        lonely[1].horizontalAccuracy = 80
        XCTAssertEqual(SkiAnalyzer.speeds(Array(lonely.prefix(3)))[1], 0)
    }

    /// EF-14: one bad altitude in a level stretch is not a turn.
    func testAltitudeSpikeIsNotATurn() {
        let t0 = TestSupport.demoDay
        let level = (0..<60).map { i in
            GeoSample(timestamp: t0.addingTimeInterval(Double(i)), latitude: 36.70, longitude: 137.83 + Double(i) * 0.0001,
                      altitude: 1_200, speed: 8)
        }
        var spiked = level
        spiked[40].altitude += 700
        XCTAssertEqual(SkiAnalyzer.turningPoints(SkiAnalyzer.smoothedAltitudes(spiked)),
                       SkiAnalyzer.turningPoints(SkiAnalyzer.smoothedAltitudes(level)))
        XCTAssertEqual(SkiAnalyzer.despiked(spiked)[40], 1_200)
        // A real climb at lift speed is kept.
        let climb = level.enumerated().map { i, s -> GeoSample in
            var s = s
            s.altitude = 1_200 + Double(i) * 4
            return s
        }
        XCTAssertEqual(SkiAnalyzer.despiked(climb), climb.map(\.altitude))
    }

    func testCityDayIsNotSkiing() {
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        XCTAssertFalse(SkiAnalyzer.looksLikeSkiing(SkiAnalyzer.segment(SegmenterTests.filtered(raw))))
    }
}
