import XCTest
@testable import ContourCore

/// Audit A5 (EP-5): slow steady movement is a trip, not a row of short visits, while indoor drift stays one
/// visit. Everything goes through the Kalman filter and both the single pass and the live recorder.
final class SlowMovementTests: XCTestCase {
    private typealias S = Scenario

    /// The recorder re-segments every 150 s here instead of 45 s: the same closing rules, a third of the time.
    private func both(_ samples: [GeoSample]) -> [(name: String, drafts: [SegmentDraft])] {
        [("single pass", TimelineSegmenter.segment(samples)),
         ("recorder", TraceReplay.simulateRecorder(samples, every: 150))]
    }

    private func withoutHints(_ samples: [GeoSample]) -> [GeoSample] {
        samples.map { s in
            var s = s
            s.motion = .unknown
            s.motionConfidence = 0
            return s
        }
    }

    func testASlowStrollIsOneWalkNotARowOfVisits() {
        for speed in [0.4, 0.55, 0.7] {
            let stroll = EngineScenarios.stroll(speed: speed)
            for (name, drafts) in both(stroll) {
                let text = "\(speed) m/s, \(name)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(drafts.map(\.kind), [.trip], text)
                XCTAssertEqual(drafts.first?.mode, .walking, text)
                XCTAssertEqual(drafts.first?.stats.distance ?? 0, 1_200, accuracy: 200, text)
                XCTAssertEqual(S.checkInvariants(drafts, stroll), [], text)
            }
        }
    }

    func testASlowStrollWithoutCoreMotionIsStillAWalk() {
        // No hint at all: only the fixes say that the "stay" kept moving on.
        for speed in [0.4, 0.55, 0.7] {
            let stroll = withoutHints(EngineScenarios.stroll(speed: speed))
            for (name, drafts) in both(stroll) {
                let text = "\(speed) m/s, \(name)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(drafts.map(\.kind), [.trip], text)
                XCTAssertEqual(drafts.first?.mode, .walking, text)
            }
        }
    }

    func testASlowStrollBetweenTwoStaysKeepsBothStays() {
        let far = Geo.destination(from: S.park, distance: 600, bearing: 75)
        for hinted in [true, false] {
            var home = TrackBuilder(seed: 2, start: S.t0, baseAltitude: 30)
            home.stay(at: S.park, minutes: 30, interval: 30)
            var walk = EngineScenarios.strollRaw(speed: 0.45, length: 600,
                                                 from: home.samples.last!.timestamp.addingTimeInterval(2))
            if !hinted { walk = withoutHints(walk) }
            var shop = TrackBuilder(seed: 3, start: walk.last!.timestamp.addingTimeInterval(2), baseAltitude: 30)
            shop.stay(at: far, minutes: 30, interval: 30)
            let samples = EngineScenarios.filtered(home.samples + walk + shop.samples)
            for (name, drafts) in both(samples) {
                let text = "hinted \(hinted), \(name)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], text)
                XCTAssertEqual(EngineScenarios.modes(drafts), [.walking], text)
                // With CoreMotion the stays end where the standing did; without it they keep the first
                // and last minutes of the stroll, which looked like standing.
                let slack = hinted ? 30.0 : 110
                XCTAssertLessThan(Geo.distance(drafts.first?.center ?? far, S.park), slack, text)
                XCTAssertLessThan(Geo.distance(drafts.last?.center ?? S.park, far), slack, text)
            }
        }
    }

    func testASteepClimbUpSwitchbacksIsOneWalk() {
        let hike = EngineScenarios.switchbackHike()
        for (name, drafts) in both(hike) {
            let text = "\(name)\n\(TraceReplay.describe(drafts))"
            XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], text)
            XCTAssertEqual(EngineScenarios.modes(drafts), [.walking], text)
            XCTAssertEqual(S.distance(in: .walking, drafts), 1_500, accuracy: 250, text)
        }
    }

    func testACrawlInATrafficJamStaysPartOfTheDrive() {
        // Twelve minutes at 0.5 m/s with CoreMotion sure it is a vehicle: no visits, no walk, one drive.
        let drive = EngineScenarios.driveWithJam()
        for (name, drafts) in both(drive) {
            let text = "\(name)\n\(TraceReplay.describe(drafts))"
            XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], text)
            XCTAssertEqual(EngineScenarios.modes(drafts), [.driving], text)
            XCTAssertEqual(drafts[1].stats.distance, 14_360, accuracy: 500, text)
        }
    }

    func testIndoorDriftThroughTheFilterIsStillOneVisit() {
        // The auditor's indoor checks: eight hours with multipath, with and without CoreMotion, and dense
        // fixes near a window whose Doppler noise often reads as movement.
        for seed: UInt64 in [3, 5, 8] {
            let raw = S.indoor(at: S.building, from: S.t0, hours: 8, seed: seed, excursions: true)
            let cases = [("stationary", EngineScenarios.filtered(raw)),
                         ("no CoreMotion", EngineScenarios.filtered(withoutHints(raw))),
                         ("near a window", EngineScenarios.nearWindow(seed: seed))]
            for (label, samples) in cases {
                for (name, drafts) in both(samples) {
                    let text = "seed \(seed), \(label), \(name)\n\(TraceReplay.describe(drafts))"
                    XCTAssertEqual(drafts.map(\.kind), [.visit], text)
                    XCTAssertEqual(TraceReplay.diagnose(drafts), [], text)
                    XCTAssertEqual(S.checkInvariants(drafts, samples), [], text)
                }
            }
        }
    }

    func testAShortNoisyStayBetweenTwoWalksIsAVisit() {
        // Twelve minutes in a shop with indoor fixes: drift, not progress.
        let shop = Geo.destination(from: S.park, distance: 500, bearing: 30)
        for seed: UInt64 in [1, 2, 3, 4, 5, 6] {
            var raw = S.walk([S.park, shop], from: S.t0, seed: seed)
            raw += S.indoor(at: shop, from: raw.last!.timestamp.addingTimeInterval(10), hours: 0.2, seed: seed + 10,
                            filter: 10, excursions: false)
            raw += S.walk([shop, S.park], from: raw.last!.timestamp.addingTimeInterval(5), seed: seed + 20)
            let drafts = TimelineSegmenter.segment(EngineScenarios.filtered(raw))
            XCTAssertEqual(drafts.map(\.kind), [.trip, .visit, .trip], "seed \(seed)\n\(TraceReplay.describe(drafts))")
        }
    }

    func testStillnessAndTravelRules() {
        let c = SegmenterConfig()
        func fix(_ speed: Double, _ motion: MotionHint, _ confidence: Double) -> GeoSample {
            GeoSample(timestamp: S.t0, latitude: S.park.latitude, longitude: S.park.longitude, horizontalAccuracy: 10,
                      speed: speed, motion: motion, motionConfidence: confidence)
        }
        XCTAssertTrue(TimelineSegmenter.isStill(fix(0.4, .unknown, 0), c))
        XCTAssertTrue(TimelineSegmenter.isStill(fix(0.4, .stationary, 0.9), c))
        // CoreMotion sure of walking or riding, above Doppler noise: movement, however slow.
        XCTAssertFalse(TimelineSegmenter.isStill(fix(0.4, .walking, 0.8), c))
        XCTAssertFalse(TimelineSegmenter.isStill(fix(0.5, .automotive, 0.8), c))
        // A parked car with the engine running, or an unsure hint, is still.
        XCTAssertTrue(TimelineSegmenter.isStill(fix(0.1, .automotive, 0.9), c))
        XCTAssertTrue(TimelineSegmenter.isStill(fix(0.4, .walking, 0.3), c))
        XCTAssertFalse(TimelineSegmenter.isStill(fix(1.2, .unknown, 0), c))

        // Six minutes moving 150 m in a line travels; six minutes around one spot, or out and back, do not.
        func track(_ offset: (Double) -> Double) -> [GeoSample] {
            (0...180).map { i in
                let p = Geo.destination(from: S.park, distance: offset(Double(i) / 180), bearing: 75)
                return GeoSample(timestamp: S.t0.addingTimeInterval(Double(i) * 2), latitude: p.latitude,
                                 longitude: p.longitude, horizontalAccuracy: 8, speed: 0.4)
            }
        }
        XCTAssertTrue(TimelineSegmenter.travels(track { 150 * $0 }, 0, 180, c))
        XCTAssertFalse(TimelineSegmenter.travels(track { 12 * sin(40 * $0) }, 0, 180, c))
        XCTAssertFalse(TimelineSegmenter.travels(track { 150 * (1 - abs(2 * $0 - 1)) }, 0, 180, c))
        XCTAssertFalse(TimelineSegmenter.travels(track { 40 * $0 }, 0, 180, c))
    }
}
