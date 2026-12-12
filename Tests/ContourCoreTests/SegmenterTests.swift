import XCTest
@testable import ContourCore

final class SegmenterTests: XCTestCase {
    /// Raw demo fixes go through the same Kalman filter the app uses before segmenting.
    static func filtered(_ raw: [GeoSample]) -> [GeoSample] {
        var filter = KalmanFilter2D()
        return raw.compactMap { s in
            filter.process(s, accelerationVariance: KalmanFilter2D.accelerationVariance(for: s.motion, speed: max(0, s.speed)))
        }
    }

    func testCityDayTimeline() {
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let drafts = TimelineSegmenter.segment(Self.filtered(raw), context: DemoScenario.context)
        let text = TestSupport.describe(drafts)
        print(text)

        let visits = drafts.filter { $0.kind == .visit }
        let names = visits.compactMap { DemoScenario.landmarkName(near: $0.center)?.name }
        XCTAssertEqual(names, ["Yoyogi Park", "Yoyogi Park", "Shinjuku Gyoen National Garden",
                               "Tokyo Metropolitan Government Building", "Shibuya Scramble Square",
                               "Yoyogi Park", "Roppongi Hills", "Shibuya Station"], text)

        let modes = drafts.filter { $0.kind == .trip }.map(\.mode)
        XCTAssertEqual(modes, [.running, .walking, .train, .walking, .walking, .walking, .bus, .cycling, .driving,
                               .walking, .subway], text)

        // The timeline is continuous.
        for i in 1..<drafts.count { XCTAssertEqual(drafts[i - 1].end, drafts[i].start) }
        // Every fix is owned once.
        XCTAssertEqual(drafts.reduce(0) { $0 + $1.samples.count }, Self.filtered(raw).count)
    }

    func testTrainTripDistanceIsPlausible() {
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let drafts = TimelineSegmenter.segment(Self.filtered(raw), context: DemoScenario.context)
        let train = drafts.first { $0.mode == .train }
        XCTAssertNotNil(train)
        XCTAssertEqual(train?.stats.distance ?? 0, 3_700, accuracy: 600)
        let subway = drafts.first { $0.mode == .subway }
        XCTAssertEqual(subway?.stats.distance ?? 0, Geo.distance(DemoScenario.stations[4], DemoScenario.stations[0]),
                       accuracy: 300)
    }

    func testShortStopIsNotAVisit() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var b = TrackBuilder(seed: 1, start: t0, baseAltitude: 30)
        b.stay(at: DemoScenario.yoyogiPark.point, minutes: 10)
        b.travel([DemoScenario.yoyogiPark.point, GeoPoint(35.6690, 139.6985)], style: .walk)
        b.stay(at: GeoPoint(35.6690, 139.6985), minutes: 2, interval: 20)
        b.travel([GeoPoint(35.6690, 139.6985), GeoPoint(35.6650, 139.6990)], style: .walk)
        b.stay(at: GeoPoint(35.6650, 139.6990), minutes: 12)
        let drafts = TimelineSegmenter.segment(Self.filtered(b.samples))
        XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], TestSupport.describe(drafts))
        XCTAssertEqual(drafts[1].mode, .walking)
    }

    func testEmptyInput() {
        XCTAssertTrue(TimelineSegmenter.segment([]).isEmpty)
    }
}
