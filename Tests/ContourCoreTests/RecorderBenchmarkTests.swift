import Foundation
import XCTest
@testable import ContourCore

/// EP-15: what the live recorder costs, replayed without SwiftData. Opt-in because it is slow in debug builds:
/// `CONTOUR_BENCH=1 swift test -c release --filter RecorderBenchmarkTests`. With `CONTOUR_BENCH_OUT` set to a
/// folder, every replay's full output is written there, so two builds can be compared byte for byte.
final class RecorderBenchmarkTests: XCTestCase {
    private var enabled: Bool { ProcessInfo.processInfo.environment["CONTOUR_BENCH"] != nil }

    private func run(_ name: String, _ samples: [GeoSample], context: ClassifierContext, every: TimeInterval = 45) {
        var best = Double.infinity
        var output: [SegmentDraft] = []
        for _ in 0..<3 {
            let started = DispatchTime.now().uptimeNanoseconds
            output = TraceReplay.simulateRecorder(samples, context: context, every: every)
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9)
        }
        let hours = (samples.last?.timestamp.timeIntervalSince(samples[0].timestamp) ?? 0) / 3600
        print(String(format: "BENCH %@: %d fixes, %.1f h, %d rows, best of 3: %.3f s", name, samples.count, hours,
                     output.count, best))
        if let folder = ProcessInfo.processInfo.environment["CONTOUR_BENCH_OUT"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).txt")
            try? String(reflecting: output).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func testDemoDay() throws {
        guard enabled else { throw XCTSkip("set CONTOUR_BENCH=1") }
        let raw = DemoScenario.cityDay(on: TestSupport.demoDay, calendar: TestSupport.tokyo)
        run("demo-day", SegmenterTests.filtered(raw), context: DemoScenario.context)
    }

    /// About two hours of continuous travel with no stay, so the whole ride stays in the open tail.
    func testLongRide() throws {
        guard enabled else { throw XCTSkip("set CONTOUR_BENCH=1") }
        let routes: [SyntheticTrack.Route] = [.walk, .localTrain, .walk, .bus, .cityCar, .expressway, .cityCar,
                                              .streetBike, .walk, .expressTrain, .walk, .riverBike, .run]
        let track = SyntheticTrack.generate(routes, seed: 7, cadence: 1)
        run("long-ride", SegmenterTests.filtered(track.samples), context: track.context)
    }

    /// The same ride against the bundled rail network, as on the phone.
    func testLongRideBundled() throws {
        guard enabled else { throw XCTSkip("set CONTOUR_BENCH=1") }
        let routes: [SyntheticTrack.Route] = [.walk, .localTrain, .walk, .bus, .cityCar, .expressway, .cityCar,
                                              .streetBike, .walk, .expressTrain, .walk, .riverBike, .run]
        let track = SyntheticTrack.generate(routes, seed: 7, cadence: 1)
        run("long-ride-bundled", SegmenterTests.filtered(track.samples),
            context: ClassifierContext(transit: TransitNetwork.bundled))
    }
}
