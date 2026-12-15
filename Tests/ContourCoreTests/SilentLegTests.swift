import XCTest
@testable import ContourCore

/// Audit A1–A3 (EP-1, EP-2, EP-3, EP-8): a ride with no fixes between two walks is a leg of its own with its own
/// distance, the live recorder keeps it, and equal evidence always gives the same answer.
final class SilentLegTests: XCTestCase {
    private typealias S = Scenario

    private func assertSubwayBetweenWalks(_ drafts: [SegmentDraft], _ samples: [GeoSample], _ label: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        let text = "\(label)\n\(TraceReplay.describe(drafts))"
        XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .trip, .trip, .visit], text, file: file, line: line)
        XCTAssertEqual(EngineScenarios.modes(drafts), [.walking, .subway, .walking], text, file: file, line: line)
        guard drafts.count == 5 else { return }
        let ride = drafts[2], after = drafts[3]
        // The ride owns the hop and says it is estimated; the walk after it keeps its own 450 m.
        XCTAssertTrue(ride.samples.isEmpty, text, file: file, line: line)
        XCTAssertEqual(ride.stats.distance, 5_000, accuracy: 120, text, file: file, line: line)
        XCTAssertEqual(ride.estimatedDistance, ride.stats.distance, accuracy: 1, text, file: file, line: line)
        XCTAssertTrue(ride.hasEstimatedSegments, text, file: file, line: line)
        XCTAssertEqual(after.stats.distance, 460, accuracy: 120, text, file: file, line: line)
        XCTAssertFalse(after.hasEstimatedSegments, text, file: file, line: line)
        XCTAssertEqual(TraceReplay.diagnose(drafts), [], text, file: file, line: line)
        XCTAssertEqual(S.checkInvariants(drafts, samples), [], label, file: file, line: line)
    }

    // MARK: A2 (EP-2, EP-3)

    func testWalkSilentRideWalkIsASubwayLegWithItsOwnDistance() {
        for minutes in [4.0, 8, 13, 25] {
            let trip = EngineScenarios.subwayTrip(rideMinutes: minutes, walkAfter: true)
            let single = TimelineSegmenter.segment(trip.samples, context: trip.context)
            assertSubwayBetweenWalks(single, trip.samples, "single pass, \(Int(minutes)) min ride")
            let ride = single.first { $0.mode == .subway }
            XCTAssertEqual(ride.map { $0.end.timeIntervalSince($0.start) } ?? 0, minutes * 60, accuracy: 5)
        }
    }

    func testAnUnexplainedFastSilenceIsAnEstimatedTripNotAWalkOrABikeRide() {
        // The same commute without any station data: nothing says what the ride was.
        let trip = EngineScenarios.subwayTrip(rideMinutes: 13, walkAfter: true)
        let drafts = TimelineSegmenter.segment(trip.samples)
        let text = TraceReplay.describe(drafts)
        XCTAssertEqual(EngineScenarios.modes(drafts), [.walking, .unknown, .walking], text)
        let hop = drafts.first { $0.kind == .trip && $0.mode == .unknown }
        XCTAssertEqual(hop?.estimatedDistance ?? 0, 5_000, accuracy: 120, text)
        XCTAssertLessThan(S.distance(in: .walking, drafts), 1_300, text)
    }

    func testASilenceInsideADriveIsAnEstimatedStretchOfTheDrive() {
        // Three minutes without fixes in the middle of a drive (a road tunnel): one drive, the hole dashed.
        let a = S.park, b = Geo.destination(from: a, distance: 6_000, bearing: 80)
        var t = TrackBuilder(seed: 3, start: S.t0, baseAltitude: 30)
        t.stay(at: a, minutes: 20, interval: 30)
        let leave = t.samples.last!.timestamp
        t.travel([a, b], style: .car, stopsAt: [0.2, 0.8])
        t.stay(at: b, minutes: 20, interval: 30)
        let hole = leave.addingTimeInterval(200)...leave.addingTimeInterval(380)
        let samples = EngineScenarios.filtered(t.samples.filter { !hole.contains($0.timestamp) })
        for drafts in [TimelineSegmenter.segment(samples), TraceReplay.simulateRecorder(samples)] {
            let text = TraceReplay.describe(drafts)
            XCTAssertEqual(drafts.map(\.kind), [.visit, .trip, .visit], text)
            XCTAssertEqual(EngineScenarios.modes(drafts), [.driving], text)
            XCTAssertEqual(drafts[1].stats.distance, 6_000, accuracy: 200, text)
            XCTAssertGreaterThan(drafts[1].estimatedDistance, 1_500, text)
            XCTAssertEqual(S.checkInvariants(drafts, samples), [], text)
        }
    }

    // MARK: A1 (EP-1)

    func testTheRecorderKeepsTheSilentLegAfterAWalk() {
        for minutes in [4.0, 13, 25] {
            let trip = EngineScenarios.subwayTrip(rideMinutes: minutes, walkAfter: true)
            let recorder = TraceReplay.simulateRecorder(trip.samples, context: trip.context)
            assertSubwayBetweenWalks(recorder, trip.samples, "recorder, \(Int(minutes)) min ride")
        }
    }

    func testTheRecorderKeepsARideThatEndsInAStay() {
        // The minimal case of the audit: walk, 13 silent minutes, a stay at the far station.
        let trip = EngineScenarios.subwayTrip(rideMinutes: 13, walkAfter: false)
        let single = TimelineSegmenter.segment(trip.samples, context: trip.context)
        for every in [45.0, 180] {
            let recorder = TraceReplay.simulateRecorder(trip.samples, context: trip.context, every: every)
            let text = "every \(Int(every)) s\n\(TraceReplay.describe(recorder))"
            XCTAssertEqual(recorder.map(\.kind), single.map(\.kind), text)
            XCTAssertEqual(recorder.map(\.mode), [.unknown, .walking, .subway, .unknown], text)
            XCTAssertEqual(recorder[2].stats.distance, 5_000, accuracy: 120, text)
            // The visit starts when the ride ends, not when the person went under ground.
            XCTAssertEqual(recorder[3].start.timeIntervalSince(single[3].start), 0, accuracy: 120, text)
            XCTAssertEqual(TraceReplay.diagnose(recorder), [], text)
            XCTAssertEqual(S.checkInvariants(recorder, trip.samples), [], text)
        }
    }

    func testTheRideNeverDisappearsOnceShown() {
        // What the phone shows every few minutes after the ride, until well after everything closed.
        let trip = EngineScenarios.subwayTrip(rideMinutes: 13, walkAfter: true)
        let rideEnd = trip.samples.first { Geo.distance($0.point, S.park) > 3_000 }!.timestamp
        var shown = false
        for minutes in stride(from: 1.0, through: 43, by: 6) {
            let now = rideEnd.addingTimeInterval(minutes * 60)
            let seen = trip.samples.filter { $0.timestamp <= now }
            let drafts = TraceReplay.simulateRecorder(seen, context: trip.context, every: 90)
            let hasRide = drafts.contains { $0.mode == .subway && $0.stats.distance > 4_000 }
            if shown { XCTAssertTrue(hasRide, "+\(Int(minutes)) min\n\(TraceReplay.describe(drafts))") }
            shown = shown || hasRide
            XCTAssertFalse(drafts.contains { $0.kind == .trip && $0.end.timeIntervalSince($0.start) < 30 },
                           "ghost trip at +\(Int(minutes)) min\n\(TraceReplay.describe(drafts))")
        }
        XCTAssertTrue(shown)
    }

    func testAStretchBetweenStaysClosesWhole() {
        let t = S.t0
        func draft(_ kind: SegmentDraft.Kind, _ from: Double, _ to: Double, fixes: Int = 3) -> SegmentDraft {
            let samples = (0..<fixes).map { i in
                GeoSample(timestamp: S.minutes(from + Double(i) * 0.01, after: t), latitude: S.park.latitude,
                          longitude: S.park.longitude, horizontalAccuracy: 10)
            }
            return SegmentDraft(kind: kind, mode: .unknown, start: S.minutes(from, after: t), end: S.minutes(to, after: t),
                                samples: samples, center: S.park, radius: 20, confidence: 1)
        }
        // visit | walk | silent ride | walk | visit | walk (the last two never close).
        let drafts = [draft(.visit, 0, 30), draft(.trip, 30, 40), draft(.trip, 40, 55, fixes: 0),
                      draft(.trip, 55, 60), draft(.visit, 60, 120), draft(.trip, 120, 125)]
        // Twelve minutes after the first walk ended: only the visit may close, the walk waits for its stretch.
        XCTAssertEqual(RecorderTail.closable(drafts, newest: S.minutes(52, after: t)), 1)
        XCTAssertEqual(RecorderTail.closable(drafts, newest: S.minutes(66, after: t)), 1)
        // Once the last leg of the stretch is ten minutes old, the three legs close together.
        XCTAssertEqual(RecorderTail.closable(drafts, newest: S.minutes(71, after: t)), 4)
        XCTAssertEqual(RecorderTail.closable(Array(drafts.prefix(2)), newest: S.minutes(500, after: t)), 0)
    }

    func testASilenceAfterAClosedWalkIsStillALeg() {
        // A store written by an older build: the walk is closed, the ride after it was open.
        let trip = EngineScenarios.subwayTrip(rideMinutes: 13, walkAfter: false)
        let single = TimelineSegmenter.segment(trip.samples, context: trip.context)
        let walk = single[1]
        let anchor = RecorderTail.Anchor(kind: .trip, center: walk.center, radius: 0, end: walk.end,
                                         tail: Array(walk.samples.suffix(32)))
        let tail = trip.samples.filter { $0.timestamp > walk.samples.last!.timestamp }
        let plan = RecorderTail.plan(TimelineSegmenter.segment(tail, context: trip.context), after: anchor,
                                     context: trip.context)
        XCTAssertEqual(plan.drafts.map(\.kind), [.trip, .visit], TraceReplay.describe(plan.drafts))
        XCTAssertEqual(plan.drafts.first?.mode, .subway)
        XCTAssertEqual(plan.drafts.first?.start, walk.end)
        XCTAssertEqual(plan.drafts.first?.end, plan.drafts.last?.start)
        XCTAssertNil(plan.anchorEnd)
    }

    // MARK: A3 (EP-8)

    func testEqualEvidenceKeepsAFixedOrder() {
        let tied = [Double](repeating: -3.2, count: 9)
        // A tie falls back to the everyday order of the one-tap strip, the same in every process.
        XCTAssertEqual(ModeDecoder.ranked(tied),
                       [.walking, .train, .cycling, .bus, .driving, .subway, .running, .airplane])
        var cycling = tied
        cycling[2] = -1
        XCTAssertEqual(ModeDecoder.ranked(cycling).prefix(3), [.cycling, .walking, .train])
    }

    func testSparseLegsDecodeTheSameEveryTime() {
        // Sparse fixes leave most modes on the evidence floor: the ranking must not depend on hashing.
        let track = SyntheticTrack.generate([.walk, .bus, .walk], seed: 62, cadence: nil)
        let first = ModeDecoder.decode(track.samples, context: track.context)
        XCTAssertFalse(first.isEmpty)
        for _ in 0..<5 {
            let again = ModeDecoder.decode(track.samples, context: track.context)
            XCTAssertEqual(again.map(\.mode), first.map(\.mode))
            XCTAssertEqual(again.map(\.candidates), first.map(\.candidates))
        }
        // A leg that is one silence offers the modes people ride through one, never whatever sorted first.
        let trip = EngineScenarios.subwayTrip(rideMinutes: 13, walkAfter: true)
        let ride = TimelineSegmenter.segment(trip.samples, context: trip.context).first { $0.mode == .subway }
        XCTAssertEqual(ride?.modeCandidates, [.subway, .train, .bus, .driving, .cycling])
    }
}
