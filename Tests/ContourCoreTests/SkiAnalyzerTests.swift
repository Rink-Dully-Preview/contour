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

    func testCityDayIsNotSkiing() {
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        XCTAssertFalse(SkiAnalyzer.looksLikeSkiing(SkiAnalyzer.segment(SegmenterTests.filtered(raw))))
    }
}
