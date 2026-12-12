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
}
