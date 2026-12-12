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

final class SmoothPathTests: XCTestCase {
    func testDecodesGooglesExample() {
        let pts = Geo.decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@")
        XCTAssertEqual(pts.count, 3)
        XCTAssertEqual(pts[0].latitude, 38.5, accuracy: 1e-9)
        XCTAssertEqual(pts[0].longitude, -120.2, accuracy: 1e-9)
        XCTAssertEqual(pts[2].latitude, 43.252, accuracy: 1e-9)
        XCTAssertEqual(pts[2].longitude, -126.453, accuracy: 1e-9)
    }

    func testSplinePassesThroughCornersAndRoundsThem() {
        // An L: 300 m east, then 300 m north.
        let o = GeoPoint(35.6716, 139.6949)
        let proj = LocalProjection(origin: o)
        let l = [o, proj.unproject(x: 300, y: 0), proj.unproject(x: 300, y: 300)]
        let smooth = Geo.smoothPath(l, tolerance: 0, spacing: 10)
        XCTAssertGreaterThan(smooth.count, 50)
        XCTAssertEqual(Geo.distance(smooth.first!, l[0]), 0, accuracy: 0.01)
        XCTAssertEqual(Geo.distance(smooth.last!, l[2]), 0, accuracy: 0.01)
        XCTAssertTrue(smooth.contains { Geo.distance($0, l[1]) < 0.5 }, "passes through the corner")
        // Steps stay close to the requested spacing, with no jumps.
        let gaps = zip(smooth, smooth.dropFirst()).map { Geo.distance($0, $1) }
        XCTAssertLessThan(gaps.max()!, 12)
        // Centripetal: never overshoots the L's bounding box by more than a few metres.
        for p in smooth {
            let q = proj.project(p)
            XCTAssertGreaterThan(q.x, -5)
            XCTAssertLessThan(q.x, 330)
            XCTAssertGreaterThan(q.y, -30)
            XCTAssertLessThan(q.y, 305)
        }
    }

    func testDemoRoutesStayInTheirPublicAreas() {
        let tokyo = GeoBounds(minLatitude: 35.650, maxLatitude: 35.700, minLongitude: 139.680, maxLongitude: 139.740)
        let hakuba = GeoBounds(minLatitude: 36.690, maxLatitude: 36.710, minLongitude: 137.800, maxLongitude: 137.845)
        let city = [DemoRoutes.run, DemoRoutes.walkToShibuya, DemoRoutes.yamanote, DemoRoutes.walkToGyoen,
                    DemoRoutes.walkToTMG, DemoRoutes.walkToBusStop, DemoRoutes.bus, DemoRoutes.cycle,
                    DemoRoutes.drive, DemoRoutes.walkToRoppongi]
        let ski = [DemoRoutes.walkToGondola, DemoRoutes.gondola, DemoRoutes.alpenQuad, DemoRoutes.upperRunA,
                   DemoRoutes.upperRunB, DemoRoutes.lowerRun]
        for route in city {
            XCTAssertGreaterThan(route.count, 1)
            XCTAssertTrue(route.allSatisfy { tokyo.contains($0) })
        }
        for route in ski {
            XCTAssertGreaterThan(route.count, 1)
            XCTAssertTrue(route.allSatisfy { hakuba.contains($0) })
        }
        XCTAssertEqual(Geo.cumulativeDistances(DemoRoutes.yamanote).last!, 3_640, accuracy: 60)
    }
}
