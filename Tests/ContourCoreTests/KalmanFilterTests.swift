import XCTest
@testable import ContourCore

final class KalmanFilterTests: XCTestCase {
    /// A straight walk with noisy fixes: the filtered track must sit closer to the truth than the raw fixes.
    func testSmoothsNoisyWalk() {
        var rng = SeededRandom(seed: 42)
        let start = GeoPoint(35.6716, 139.6949)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var filter = KalmanFilter2D()
        var rawError = 0.0, filteredError = 0.0
        for i in 0..<300 {
            let truth = Geo.destination(from: start, distance: Double(i) * 1.4, bearing: 60)
            let noisy = LocalProjection(origin: truth).unproject(x: rng.gaussian() * 8, y: rng.gaussian() * 8)
            let s = GeoSample(timestamp: t0.addingTimeInterval(Double(i)), latitude: noisy.latitude,
                              longitude: noisy.longitude, horizontalAccuracy: 8, speed: -1, course: -1,
                              motion: .walking, motionConfidence: 0.9)
            guard let out = filter.process(s, accelerationVariance: 0.6) else { continue }
            if i > 20 {
                rawError += Geo.distance(noisy, truth)
                filteredError += Geo.distance(out.point, truth)
            }
        }
        XCTAssertLessThan(filteredError, rawError * 0.55, "filtered \(filteredError) raw \(rawError)")
    }

    func testRejectsTeleportingFix() {
        var filter = KalmanFilter2D()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = GeoPoint(35.6580, 139.7016)
        for i in 0..<30 {
            let p = Geo.destination(from: a, distance: Double(i) * 1.3, bearing: 0)
            _ = filter.process(GeoSample(timestamp: t0.addingTimeInterval(Double(i)), latitude: p.latitude,
                                         longitude: p.longitude, horizontalAccuracy: 5, speed: 1.3, course: 0),
                               accelerationVariance: 0.6)
        }
        let jump = Geo.destination(from: a, distance: 900, bearing: 90)
        let out = filter.process(GeoSample(timestamp: t0.addingTimeInterval(30), latitude: jump.latitude,
                                           longitude: jump.longitude, horizontalAccuracy: 5, speed: 1.3, course: 0),
                                 accelerationVariance: 0.6)
        XCTAssertNil(out)
        XCTAssertEqual(filter.rejectedCount, 1)
    }

    func testUsesDopplerSpeed() {
        var filter = KalmanFilter2D()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = GeoPoint(35.6580, 139.7016)
        var last: GeoSample?
        for i in 0..<60 {
            let p = Geo.destination(from: a, distance: Double(i) * 15, bearing: 0)
            last = filter.process(GeoSample(timestamp: t0.addingTimeInterval(Double(i)), latitude: p.latitude,
                                            longitude: p.longitude, horizontalAccuracy: 6, speed: 15, course: 0),
                                  accelerationVariance: 3.5) ?? last
        }
        XCTAssertEqual(last?.speed ?? 0, 15, accuracy: 0.5)
        XCTAssertEqual(last?.course ?? -1, 0, accuracy: 2)
    }

    func testRestartsAfterLongGap() {
        var filter = KalmanFilter2D()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        _ = filter.process(GeoSample(timestamp: t0, latitude: 35.6580, longitude: 139.7016), accelerationVariance: 1)
        let far = filter.process(GeoSample(timestamp: t0.addingTimeInterval(600), latitude: 35.6896,
                                           longitude: 139.7006, horizontalAccuracy: 10),
                                 accelerationVariance: 1)
        XCTAssertNotNil(far)
        XCTAssertEqual(far!.latitude, 35.6896, accuracy: 1e-9)
    }

    // MARK: Audit A9 (EP-9) and A15 (EP-18)

    /// 27 fixes 30 s apart along a 12 km drive: every one restarts the filter.
    private func sparseDrive(speed: Double, course: Double) -> [GeoSample] {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = GeoPoint(35.6580, 139.7016)
        var filter = KalmanFilter2D()
        return (0..<27).compactMap { i in
            let p = Geo.destination(from: a, distance: Double(i) * 450, bearing: 80)
            return filter.process(GeoSample(timestamp: t0.addingTimeInterval(Double(i) * 30), latitude: p.latitude,
                                            longitude: p.longitude, horizontalAccuracy: 65, speed: speed,
                                            course: course, motion: .automotive, motionConfidence: 0.8),
                                  accelerationVariance: 3.5)
        }
    }

    func testARestartKeepsAnUnknownSpeedUnknown() {
        // No speed at all: unknown stays unknown, never "known to be still".
        let unknown = sparseDrive(speed: -1, course: -1)
        XCTAssertEqual(unknown.count, 27)
        XCTAssertTrue(unknown.allSatisfy { $0.speed == -1 }, "\(unknown.map(\.speed))")
        // A speed without a course cannot seed the velocity, but it is still the fix's speed.
        let noCourse = sparseDrive(speed: 15, course: -1)
        XCTAssertTrue(noCourse.allSatisfy { $0.speed == 15 && $0.course == -1 }, "\(noCourse.map(\.speed))")
        // With a course the velocity is known from the first fix, as before.
        let full = sparseDrive(speed: 15, course: 80)
        XCTAssertTrue(full.allSatisfy { abs($0.speed - 15) < 0.01 }, "\(full.map(\.speed))")
        // A speed of zero without a course means "not moving", and is kept as that.
        let still = sparseDrive(speed: 0, course: -1)
        XCTAssertTrue(still.allSatisfy { $0.speed == 0 })
    }

    func testTheSecondFixAfterARestartHasAFilteredSpeed() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = GeoPoint(35.6580, 139.7016)
        var filter = KalmanFilter2D()
        let fixes: [GeoSample] = (0..<10).compactMap { i in
            let p = Geo.destination(from: a, distance: Double(i) * 10, bearing: 80)
            return filter.process(GeoSample(timestamp: t0.addingTimeInterval(Double(i)), latitude: p.latitude,
                                            longitude: p.longitude, horizontalAccuracy: 5), accelerationVariance: 3.5)
        }
        XCTAssertEqual(fixes.first?.speed, -1)
        XCTAssertGreaterThan(fixes.last?.speed ?? 0, 5)
    }

    func testTheSparseDriveIsLabelledTheSameFilteredOrNot() {
        // The audit's case: false zero speeds turned this drive into a train.
        let raw = sparseDrive(speed: -1, course: -1)
        let drafts = TimelineSegmenter.segment(raw)
        XCTAssertEqual(drafts.map(\.kind), [.trip], TraceReplay.describe(drafts))
        XCTAssertEqual(drafts.first?.mode, .driving, TraceReplay.describe(drafts))
    }

    func testFixesWithoutAPlaceAreRejected() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var filter = KalmanFilter2D()
        XCTAssertNotNil(filter.process(GeoSample(timestamp: t0, latitude: 35.6580, longitude: 139.7016),
                                       accelerationVariance: 1))
        for (latitude, longitude) in [(Double.nan, 139.7), (35.6, .infinity), (91, 139.7), (35.6, -181)] {
            let bad = GeoSample(timestamp: t0.addingTimeInterval(1), latitude: latitude, longitude: longitude)
            XCTAssertFalse(bad.hasValidPosition)
            XCTAssertNil(filter.process(bad, accelerationVariance: 1))
        }
        // The state is untouched: the next good fix comes out finite and close by.
        let next = filter.process(GeoSample(timestamp: t0.addingTimeInterval(2), latitude: 35.65801, longitude: 139.7016),
                                  accelerationVariance: 1)
        XCTAssertEqual(next?.latitude ?? .nan, 35.658, accuracy: 0.001)
    }
}
