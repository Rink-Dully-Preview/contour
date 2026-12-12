import Foundation
import XCTest
@testable import ContourCore

final class TransportModeTests: XCTestCase {
    private typealias Route = SyntheticTrack.Route
    private struct RouteCase {
        let name: String
        let routes: [Route]
    }

    private var cases: [RouteCase] {
        Route.allCases.map { RouteCase(name: $0.rawValue, routes: [$0]) } + [
            RouteCase(name: "walk/train/walk", routes: [.walk, .localTrain, .walk]),
            RouteCase(name: "walk/bike/walk", routes: [.walk, .streetBike, .walk]),
            RouteCase(name: "walk/bus/walk", routes: [.walk, .bus, .walk]),
            RouteCase(name: "walk/subway/walk/train", routes: [.walk, .subway, .walk, .localTrain]),
            RouteCase(name: "walk/train/walk/bus/walk", routes: [.walk, .localTrain, .walk, .bus, .walk]),
        ]
    }

    private struct Result {
        var total = 0.0
        var correct = 0.0
        var clearConfusion = 0.0
        var confidentWrong = 0.0
        var mistakes: [String: Double] = [:]

        mutating func add(_ track: SyntheticTrack, _ drafts: [SegmentDraft]) {
            for truth in track.truth {
                total += truth.end.timeIntervalSince(truth.start)
                for draft in drafts {
                    let overlap = min(truth.end, draft.end).timeIntervalSince(max(truth.start, draft.start))
                    guard overlap > 0 else { continue }
                    if draft.kind == .trip && draft.mode == truth.mode {
                        correct += overlap
                    } else {
                        let name = draft.kind == .visit ? "visit" : draft.mode.rawValue
                        mistakes["\(truth.mode.rawValue)→\(name)", default: 0] += overlap
                        if draft.kind == .trip && draft.mode != .unknown && draft.confidence > 0.45 {
                            confidentWrong += overlap
                        }
                    }
                }
            }
            if track.truth.count == 1, let mode = track.truth.first?.mode {
                clearConfusion += drafts.filter {
                    let pair: Set<TransportMode> = [mode, $0.mode]
                    return pair == [.cycling, .walking] || pair == [.bus, .cycling] || pair == [.train, .walking]
                }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
            }
        }

        var accuracy: Double { 100 * correct / total }
        var errors: String {
            mistakes.sorted { $0.key < $1.key }
                .map { "\($0.key)=\(Int($0.value))s" }.joined(separator: ", ")
        }
    }

    func testDenseDurationAccuracy() {
        for cadence in [1, 5] {
            var total = Result()
            var ground = Result()
            for testCase in cases {
                var result = Result()
                for seed: UInt64 in [14, 62, 117] {
                    let track = SyntheticTrack.generate(testCase.routes, seed: seed, cadence: cadence)
                    let drafts = TimelineSegmenter.segment(track.samples, context: track.context)
                    result.add(track, drafts)
                    total.add(track, drafts)
                    if testCase.routes != [.flight] { ground.add(track, drafts) }
                    XCTAssertEqual(drafts.flatMap(\.samples), track.samples)
                    XCTAssertTrue(zip(drafts, drafts.dropFirst()).allSatisfy { $0.end == $1.start })
                    if testCase.routes.count > 1 {
                        XCTAssertEqual(drafts.filter { $0.kind == .trip }.map(\.mode),
                                       testCase.routes.map(\.mode), "\(testCase.name), \(cadence)s, seed \(seed)")
                    }
                }
                print(String(format: "MODES %ds %@ %.1f%% %@", cadence, testCase.name, result.accuracy, result.errors))
            }
            print(String(format: "MODES %ds overall %.1f%% (ground %.1f%%)", cadence, total.accuracy, ground.accuracy))
            XCTAssertGreaterThanOrEqual(total.accuracy, 90)
            XCTAssertGreaterThanOrEqual(ground.accuracy, 90)
            XCTAssertEqual(total.clearConfusion, 0)
        }
    }

    func testTransportWithoutMotionOrStationData() {
        let bicycle = SyntheticTrack.generate([.streetBike], seed: 209, cadence: 1)
        let positions = bicycle.samples.map { sample in
            var sample = sample
            sample.speed = -1
            sample.motion = .unknown
            sample.motionConfidence = 0
            return sample
        }
        XCTAssertEqual(ActivityClassifier.classify(positions).mode, .cycling)
        XCTAssertEqual(TimelineSegmenter.segment(positions).map(\.mode), [.cycling])

        let subway = SyntheticTrack.generate([.subway], seed: 209, cadence: 1)
        XCTAssertEqual(ActivityClassifier.classify(subway.samples).mode, .subway)
        XCTAssertEqual(TimelineSegmenter.segment(subway.samples).map(\.mode), [.subway])
    }

    func testDaySizedTail() {
        let track = SyntheticTrack.generate(
            [.walk, .localTrain, .walk, .bus, .walk, .streetBike, .walk, .subway, .walk,
             .expressTrain, .walk, .cityCar, .walk, .expressway, .walk, .run, .walk,
             .riverBike, .walk, .localTrain, .walk, .flight],
            seed: 268, cadence: 1
        )
        let began = Date()
        let drafts = TimelineSegmenter.segment(track.samples, context: track.context)
        let elapsed = Date().timeIntervalSince(began)
        print(String(format: "MODES day-sized tail %d fixes %.3fs", track.samples.count, elapsed))
        XCTAssertGreaterThan(track.samples.count, 10_000)
        XCTAssertEqual(drafts.flatMap(\.samples), track.samples)
    }

    func testSparseDurationAccuracyAndConfidence() {
        var total = Result()
        for testCase in cases {
            var result = Result()
            for seed: UInt64 in [14, 62, 117] {
                let track = SyntheticTrack.generate(testCase.routes, seed: seed, cadence: nil)
                let drafts = TimelineSegmenter.segment(track.samples, context: track.context)
                result.add(track, drafts)
                total.add(track, drafts)
            }
            print(String(format: "MODES sparse %@ %.1f%% (confident wrong %.0fs) %@",
                         testCase.name, result.accuracy, result.confidentWrong, result.errors))
        }
        print(String(format: "MODES sparse overall %.1f%% (confident wrong %.0fs)", total.accuracy, total.confidentWrong))
        XCTAssertEqual(total.confidentWrong, 0)
        XCTAssertGreaterThan(total.correct, 0)
    }
}
