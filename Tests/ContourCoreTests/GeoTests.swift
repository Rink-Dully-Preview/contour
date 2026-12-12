import XCTest
@testable import ContourCore

final class GeoTests: XCTestCase {
    func testDistanceBetweenShibuyaAndShinjukuStations() {
        let shibuya = GeoPoint(35.6580, 139.7016), shinjuku = GeoPoint(35.6896, 139.7006)
        XCTAssertEqual(Geo.distance(shibuya, shinjuku), 3_515, accuracy: 40)
    }

    func testBearingNorthAndEast() {
        let a = GeoPoint(35.0, 139.0)
        XCTAssertEqual(Geo.bearing(a, GeoPoint(35.1, 139.0)), 0, accuracy: 0.01)
        XCTAssertEqual(Geo.bearing(a, GeoPoint(35.0, 139.1)), 90, accuracy: 0.1)
    }

    func testDestinationRoundTrip() {
        let a = GeoPoint(35.6716, 139.6949)
        let b = Geo.destination(from: a, distance: 1_000, bearing: 37)
        XCTAssertEqual(Geo.distance(a, b), 1_000, accuracy: 0.5)
        XCTAssertEqual(Geo.bearing(a, b), 37, accuracy: 0.1)
    }

    func testTrimHalfwayEndsOnInterpolatedPoint() {
        let line = [GeoPoint(35.0, 139.0), GeoPoint(35.0, 139.01), GeoPoint(35.0, 139.02)]
        let quarter = Geo.trim(line, to: 0.25)
        XCTAssertEqual(quarter.count, 2)
        XCTAssertEqual(Geo.pathLength(quarter), Geo.pathLength(line) / 4, accuracy: 1)
        XCTAssertEqual(Geo.pathLength(Geo.trim(line, to: 0.75)), Geo.pathLength(line) * 0.75, accuracy: 1)
        XCTAssertEqual(Geo.trim(line, to: 1), line)
        XCTAssertEqual(Geo.trim(line, to: 0).count, 2)
        XCTAssertEqual(Geo.pathLength(Geo.trim(line, to: 0)), 0, accuracy: 0.01)
    }

    func testPointAlongLine() {
        let line = [GeoPoint(35.0, 139.0), GeoPoint(35.0, 139.02)]
        let mid = Geo.point(along: line, at: 0.5)!
        XCTAssertEqual(mid.longitude, 139.01, accuracy: 1e-9)
    }

    func testSimplifyKeepsCornersDropsCollinear() {
        let pts = (0...20).map { GeoPoint(35.0, 139.0 + Double($0) * 0.0005) } + [GeoPoint(35.01, 139.01)]
        let s = Geo.simplify(pts, tolerance: 2)
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s.first, pts.first)
        XCTAssertEqual(s.last, pts.last)
    }

    func testStatsHelpers() {
        XCTAssertEqual(Stats.median([5, 1, 3]), 3)
        XCTAssertEqual(Stats.percentile([0, 10], 0.25), 2.5)
        XCTAssertEqual(Stats.trapezoid(1.0, 0, 0.5, 2, 3), 1)
        XCTAssertEqual(Stats.trapezoid(2.5, 0, 0.5, 2, 3), 0.5, accuracy: 1e-9)
        XCTAssertEqual(Stats.trapezoid(3.5, 0, 0.5, 2, 3), 0)
    }

    func testMatrixInverse() {
        let m = Matrix(rows: 2, cols: 2, values: [4, 7, 2, 6])
        let inv = m.inverse!
        let id = m * inv
        XCTAssertEqual(id[0, 0], 1, accuracy: 1e-12)
        XCTAssertEqual(id[0, 1], 0, accuracy: 1e-12)
        XCTAssertEqual(id[1, 1], 1, accuracy: 1e-12)
        XCTAssertNil(Matrix(rows: 2, cols: 2, values: [1, 2, 2, 4]).inverse)
    }
}
