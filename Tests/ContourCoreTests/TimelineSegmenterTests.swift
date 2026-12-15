import XCTest
@testable import ContourCore

/// Issues #1 and #2: stays survive indoor drift, silences are never walks, and the live recorder (re-segmenting
/// every 45 s, closing items after ten minutes) stores the same day as a single pass does.
final class TimelineSegmenterTests: XCTestCase {
    private typealias S = Scenario

    private func both(_ samples: [GeoSample], context: ClassifierContext = ClassifierContext())
        -> (single: [SegmentDraft], recorder: [SegmentDraft]) {
        (TimelineSegmenter.segment(samples, context: context),
         TraceReplay.simulateRecorder(samples, context: context))
    }

    /// The fixes as generated and as the phone stores them (through the Kalman filter, which rewrites speeds
    /// and positions): every scenario must hold for both.
    private func stored(_ raw: [GeoSample]) -> [(label: String, samples: [GeoSample])] {
        [("raw", raw), ("filtered", SegmenterTests.filtered(raw))]
    }

    private func assertOneVisit(_ drafts: [SegmentDraft], _ samples: [GeoSample], _ label: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        let text = TraceReplay.describe(drafts)
        XCTAssertEqual(drafts.filter { $0.kind == .visit }.count, 1, "\(label): split visit\n\(text)", file: file, line: line)
        XCTAssertEqual(drafts.filter { $0.kind == .trip }.count, 0, "\(label): ghost trip\n\(text)", file: file, line: line)
        XCTAssertEqual(TraceReplay.diagnose(drafts), [], "\(label)\n\(text)", file: file, line: line)
        XCTAssertEqual(S.checkInvariants(drafts, samples), [], label, file: file, line: line)
    }

    // MARK: Issue #1

    func testIndoorDriftWithin75mGivesOneVisitAndNoGhostTrips() {
        for seed: UInt64 in [3, 17, 29, 41, 77] {
            let raw = S.indoor(at: S.building, from: S.t0, hours: 9, seed: seed, excursions: false)
            XCTAssertGreaterThan(raw.count, 60)
            for (label, samples) in stored(raw) {
                let r = both(samples)
                assertOneVisit(r.single, samples, "single pass, seed \(seed), \(label)")
                assertOneVisit(r.recorder, samples, "recorder, seed \(seed), \(label)")
            }
        }
    }

    func testMultipathExcursionsDoNotSplitTheStay() {
        for seed: UInt64 in [5, 8, 13, 21] {
            let raw = S.indoor(at: S.building, from: S.t0, hours: 10, seed: seed, excursions: true)
            for (label, samples) in stored(raw) {
                let r = both(samples)
                assertOneVisit(r.single, samples, "single pass, seed \(seed), \(label)")
                assertOneVisit(r.recorder, samples, "recorder, seed \(seed), \(label)")
            }
        }
    }

    func testAlternatingDriftForSixHours() {
        for (label, samples) in stored(S.alternating(at: S.building, from: S.t0, hours: 6)) {
            let r = both(samples)
            assertOneVisit(r.single, samples, "single pass, \(label)")
            assertOneVisit(r.recorder, samples, "recorder, \(label)")
        }
    }

    func testRealErrandStillShowsAsTripAndSecondVisit() {
        let out = Geo.destination(from: S.park, distance: 130, bearing: 60)
        var raw = S.still(at: S.park, from: S.t0, minutes: 40, seed: 1)
        let leave = raw.last!.timestamp.addingTimeInterval(5)
        let there = S.walk([S.park, out], from: leave, seed: 2)
        let back = S.walk([out, S.park], from: there.last!.timestamp.addingTimeInterval(2), seed: 3)
        raw += there + back
        raw += S.still(at: S.park, from: back.last!.timestamp.addingTimeInterval(10), minutes: 40, seed: 4)
        XCTAssertLessThan(back.last!.timestamp.timeIntervalSince(leave), 4 * 60)
        for (label, samples) in stored(raw) {
            for drafts in [both(samples).single, both(samples).recorder] {
                let text = "\(label)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], text)
                XCTAssertEqual(drafts.first { $0.kind == .trip }?.mode, .walking, text)
                XCTAssertEqual(S.checkInvariants(drafts, samples), [], text)
            }
        }
    }

    func testStoredGhostTripsFromOlderBuildsAreAbsorbed() {
        // What an older build stored: a stay, a 0 s / 0 m trip, the same stay again.
        let a = S.indoor(at: S.building, from: S.t0, hours: 2, seed: 9, excursions: false)
        let b = S.indoor(at: S.building, from: a.last!.timestamp.addingTimeInterval(60), hours: 2, seed: 10,
                         excursions: false)
        let ghost = GeoSample(timestamp: a.last!.timestamp.addingTimeInterval(30), latitude: S.building.latitude,
                              longitude: S.building.longitude, horizontalAccuracy: 40, speed: 0)
        let drafts = [TimelineSegmenter.visitDraft(a),
                      TimelineSegmenter.tripDraft([ghost], mode: .unknown, confidence: 0),
                      TimelineSegmenter.visitDraft(b)]
        let folded = TimelineSegmenter.mergeAdjacentVisits(TimelineSegmenter.foldGhostTrips(drafts, SegmenterConfig()),
                                                           SegmenterConfig())
        XCTAssertEqual(folded.map(\.kind), [.visit])
        XCTAssertEqual(folded[0].samples.count, a.count + 1 + b.count)

        // The recorder's tail after a closed visit: drift that goes nowhere extends the closed visit.
        let anchor = RecorderTail.Anchor(kind: .visit, center: S.building, radius: 40, end: a.last!.timestamp)
        let plan = RecorderTail.plan(Array(drafts.dropFirst()), after: anchor)
        XCTAssertEqual(plan.drafts, [])
        XCTAssertEqual(plan.anchorEnd, b.last!.timestamp)
    }

    // MARK: Issue #2

    func testOvernightSilenceIsAVisitNeverAWalk() {
        // Walk home, three fixes before the phone goes quiet, eleven silent hours, morning at home, walk away.
        let street = Geo.destination(from: S.park, distance: 600, bearing: 200)
        var raw = S.walk([street, S.park], from: S.t0, seed: 11)
        let arrived = raw.last!.timestamp
        raw += S.still(at: S.park, from: arrived.addingTimeInterval(20), minutes: 1.5, every: 30, seed: 12)
        let morning = arrived.addingTimeInterval(11 * 3_600)
        raw += S.still(at: S.park, from: morning, minutes: 25, every: 30, seed: 13)
        raw += S.walk([S.park, street], from: raw.last!.timestamp.addingTimeInterval(5), seed: 14)
        for (label, samples) in stored(raw) {
            for drafts in [both(samples).single, both(samples).recorder] {
                let text = "\(label)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(drafts.map(\.kind), [.trip, .visit, .trip], text)
                guard let night = drafts.first(where: { $0.kind == .visit }) else { continue }
                XCTAssertGreaterThan(night.end.timeIntervalSince(night.start), 11 * 3_600, text)
                XCTAssertTrue(drafts.filter { $0.kind == .trip }.allSatisfy { $0.end.timeIntervalSince($0.start) < 20 * 60 }, text)
                XCTAssertEqual(TraceReplay.diagnose(drafts), [], text)
                XCTAssertEqual(S.checkInvariants(drafts, samples), [], text)
            }
        }
    }

    func testOvernightSilenceWhenMorningFixesStartOutside() {
        // As above, but the phone only wakes once the person is already 500 m down the road.
        let street = Geo.destination(from: S.park, distance: 600, bearing: 200)
        let away = Geo.destination(from: S.park, distance: 1_100, bearing: 20)
        var raw = S.walk([street, S.park], from: S.t0, seed: 21)
        let arrived = raw.last!.timestamp
        raw += S.still(at: S.park, from: arrived.addingTimeInterval(20), minutes: 1, every: 30, seed: 22)
        let woke = arrived.addingTimeInterval(10 * 3_600)
        let walkAway = S.walk([S.park, away], from: woke, seed: 23)
        raw += Array(walkAway.drop { Geo.distance($0.point, S.park) < 500 })
        for (label, samples) in stored(raw) {
            for drafts in [both(samples).single, both(samples).recorder] {
                let text = "\(label)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(drafts.map(\.kind), [.trip, .visit, .trip], text)
                XCTAssertEqual(drafts.map(\.mode), [.walking, .unknown, .walking], text)
                guard let morningWalk = drafts.last else { continue }
                // The unrecorded start is estimated: minutes, not the night.
                XCTAssertLessThan(morningWalk.end.timeIntervalSince(morningWalk.start), 25 * 60, text)
                XCTAssertTrue(morningWalk.hasEstimatedSegments, text)
                XCTAssertGreaterThan(morningWalk.estimatedDistance, 400, text)
                XCTAssertEqual(TraceReplay.diagnose(drafts), [], text)
            }
        }
    }

    func testFourHourSilenceBetweenPlacesIsAStayNotAWalk() {
        // Issue #2: two visits 6 km apart, four silent hours between them, no motion evidence.
        let far = Geo.destination(from: S.park, distance: 6_000, bearing: 100)
        var raw = S.still(at: S.park, from: S.t0, minutes: 30, every: 20, seed: 31)
        raw += S.still(at: far, from: raw.last!.timestamp.addingTimeInterval(4 * 3_600), minutes: 30,
                       every: 20, seed: 32)
        for (label, samples) in stored(raw) {
            for drafts in [both(samples).single, both(samples).recorder] {
                let text = "\(label)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(S.distance(in: .walking, drafts), 0, text)
                XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], text)
                guard drafts.count == 3 else { continue }
                let first = drafts[0], connector = drafts[1]
                XCTAssertGreaterThan(first.end.timeIntervalSince(first.start), 4 * 3_600 - 20 * 60, text)
                XCTAssertEqual(connector.mode, .unknown, text)
                XCTAssertTrue(connector.hasEstimatedSegments, text)
                XCTAssertEqual(connector.estimatedDistance, connector.stats.distance, accuracy: 1, text)
                XCTAssertEqual(S.checkInvariants(drafts, samples), [], text)
            }
        }
    }

    func testTwentyFiveMinuteRailSilenceIsOneEstimatedTrainLeg() {
        // Issue #2: 25 silent minutes between two stations 8 km apart on one line, dense fixes either side.
        let a = S.park, b = Geo.destination(from: S.park, distance: 8_000, bearing: 80)
        let line = TransitLine(id: 1, name: "Test Line", localName: nil, kind: .train,
                               paths: [[a, Geo.interpolate(a, b, 0.5), b]],
                               stations: [TransitStation(name: "West", localName: nil, point: a),
                                          TransitStation(name: "East", localName: nil, point: b)])
        let context = ClassifierContext(transit: TransitNetwork(lines: [line]))
        var raw = S.still(at: a, from: S.t0, minutes: 12, every: 2, seed: 41)
        raw += S.still(at: b, from: raw.last!.timestamp.addingTimeInterval(25 * 60), minutes: 12, every: 2,
                       seed: 42)
        for (label, samples) in stored(raw) {
            for drafts in [both(samples, context: context).single, both(samples, context: context).recorder] {
                let text = "\(label)\n\(TraceReplay.describe(drafts))"
                XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], text)
                guard drafts.count == 3 else { continue }
                XCTAssertEqual(drafts[1].mode, .train, text)
                XCTAssertTrue(drafts[1].hasEstimatedSegments, text)
                XCTAssertEqual(drafts[1].stats.distance, 8_000, accuracy: 200, text)
            }
        }
    }

    func testDenseRecordingIsNotMarkedEstimated() {
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let drafts = TimelineSegmenter.segment(SegmenterTests.filtered(raw), context: DemoScenario.context)
        let flagged = drafts.filter { $0.hasEstimatedSegments }
        // Only the silent subway ride is estimated in the demo day.
        XCTAssertEqual(flagged.map(\.mode), [.subway], TraceReplay.describe(drafts))
        XCTAssertEqual(TraceReplay.diagnose(drafts).filter { $0.kind != .unknownTrip }, [], TraceReplay.describe(drafts))
    }

    func testRecorderMatchesSinglePassOnTheDemoDay() {
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        let samples = SegmenterTests.filtered(raw)
        let single = TimelineSegmenter.segment(samples, context: DemoScenario.context)
        // Every 3 minutes instead of 45 s keeps this under a few seconds; closing works the same way.
        let recorder = TraceReplay.simulateRecorder(samples, context: DemoScenario.context, every: 180)
        let text = "single\n\(TraceReplay.describe(single))\nrecorder\n\(TraceReplay.describe(recorder))"
        // The same rows in the same order: a visit count alone hid a lost subway leg and a ghost trip.
        XCTAssertEqual(recorder.map(\.kind), single.map(\.kind), text)
        XCTAssertEqual(recorder.map(\.mode), single.map(\.mode), text)
        XCTAssertEqual(recorder.map(\.mode).filter { $0 != .unknown },
                       [.running, .walking, .train, .walking, .walking, .walking, .bus, .cycling, .driving, .walking,
                        .subway], text)
        // Nothing a person would call wrong, in either.
        XCTAssertEqual(TraceReplay.diagnose(single), [], text)
        XCTAssertEqual(TraceReplay.diagnose(recorder), [], text)
        XCTAssertEqual(S.checkInvariants(recorder, samples), [])
        // And the same numbers, give or take the fix at each seam (the recorder never stores two fixes with
        // one timestamp, so a stay can start one fix later).
        for (a, b) in zip(single, recorder) {
            XCTAssertEqual(a.start.timeIntervalSince(b.start), 0, accuracy: 150, text)
            XCTAssertEqual(a.stats.distance, b.stats.distance, accuracy: 0.03 * a.stats.distance + 60, text)
            XCTAssertEqual(a.hasEstimatedSegments, b.hasEstimatedSegments, text)
        }
    }

    // MARK: Bad input

    /// Audit A15 (EP-18): one fix without a real place does not become a 40,000 km walk.
    func testAFixWithoutAPlaceIsLeftOut() {
        let far = Geo.destination(from: S.park, distance: 400, bearing: 60)
        var walk = S.walk([S.park, far], from: S.t0, seed: 9)
        let clean = TimelineSegmenter.segment(walk)
        walk[100].latitude = .nan
        walk[150].longitude = .infinity
        walk[200].latitude = 123
        let drafts = TimelineSegmenter.segment(walk)
        XCTAssertEqual(drafts.map(\.mode), [.walking], TraceReplay.describe(drafts))
        XCTAssertEqual(drafts.first?.stats.distance ?? 0, clean.first?.stats.distance ?? -1, accuracy: 10)
        XCTAssertEqual(drafts.first?.samples.count, walk.count - 3)
        XCTAssertTrue(drafts.allSatisfy { $0.center.latitude.isFinite && $0.stats.distance.isFinite })
        XCTAssertEqual(TraceReplay.simulateRecorder(walk).first?.samples.count, walk.count - 3)
    }

    // MARK: Traces

    func testRawTraceRoundTripsAndReplays() throws {
        let samples = S.indoor(at: S.building, from: S.t0, hours: 3, seed: 51)
        var trace = RawTrace(exportedAt: S.t0, appVersion: "test", timeZone: "Asia/Tokyo", note: nil,
                             samples: samples)
        trace.items = [RawTrace.Item(kind: .visit, mode: .unknown, start: S.t0, end: samples.last!.timestamp,
                                     distance: 0, confidence: 1, title: "Building", isUserEdited: false,
                                     isClosed: true)]
        let data = try RawTrace.encode(trace)
        let back = try RawTrace.decode(data)
        XCTAssertEqual(back.samples.count, samples.count)
        for (x, y) in zip(back.samples, samples) {
            XCTAssertEqual(x.timestamp.timeIntervalSince1970, y.timestamp.timeIntervalSince1970, accuracy: 0.001)
            XCTAssertEqual(x.latitude, y.latitude, accuracy: 1e-9)
        }
        XCTAssertEqual(back.items, trace.items)
        let replayed = TraceReplay.replay(back)
        XCTAssertEqual(replayed.map(\.kind), [.visit], TraceReplay.describe(replayed))
    }
}
