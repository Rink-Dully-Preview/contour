import Foundation
import XCTest
@testable import ContourCore

/// Audit wave 4: smaller engine fixes.
final class CleanupTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func fix(_ seconds: Double, altitude: Double, verticalAccuracy: Double = 5) -> GeoSample {
        GeoSample(timestamp: t0.addingTimeInterval(seconds), latitude: 35.6586, longitude: 139.7454,
                  altitude: altitude, verticalAccuracy: verticalAccuracy, speed: 0)
    }

    /// AP-14: a visit boundary with no altitude to borrow is unknown, not sea level.
    func testUnknownAltitudeIsLeftOutOfStats() {
        let samples = [fix(0, altitude: 0, verticalAccuracy: -1), fix(60, altitude: 41), fix(120, altitude: 43),
                       fix(180, altitude: 0, verticalAccuracy: -1)]
        let stats = ItemStats.compute(samples: samples, start: t0, end: t0.addingTimeInterval(180), isVisit: true)
        XCTAssertEqual(stats.minAltitude, 41)
        XCTAssertEqual(stats.maxAltitude, 43)
        XCTAssertEqual(stats.elevationGain, 0)
        XCTAssertEqual(stats.elevationLoss, 0)
        // A barometric altitude without GPS vertical accuracy still counts.
        XCTAssertTrue(fix(0, altitude: 38, verticalAccuracy: -1).hasAltitude)
        XCTAssertFalse(fix(0, altitude: .nan).hasAltitude)
    }

    /// EF-15: a straight grade stays straight however unevenly it was sampled, and speed never dips below 0.
    func testProfileSmoothingFollowsDistanceAndNeverGoesNegative() {
        let cumulative: [Double] = [0, 10, 20, 30, 40, 50, 51, 52, 53, 54, 55, 70, 90, 100, 110, 120]
        let smooth = ProfileSmoothing.smooth(cumulative.map { 100 + 0.5 * $0 }, cumulative: cumulative, halfWindow: 12)
        for (i, d) in cumulative.enumerated() {
            XCTAssertEqual(smooth[i], 100 + 0.5 * d, accuracy: 1e-9, "at \(d) m")
        }
        let speeds: [Double] = [0, 0, 0, 0, 1, 2, 3, 4, 5]
        let along = speeds.indices.map { Double($0) * 10 }
        XCTAssertLessThan(ProfileSmoothing.smooth(speeds, cumulative: along, halfWindow: 15)[0], 0)
        XCTAssertTrue(ProfileSmoothing.smoothSpeeds(speeds, cumulative: along, halfWindow: 15).allSatisfy { $0 >= 0 })
    }
}
