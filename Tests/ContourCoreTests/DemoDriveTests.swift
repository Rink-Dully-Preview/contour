import XCTest
@testable import ContourCore

final class DemoDriveTests: XCTestCase {
    func testDriveFollowsTheParkExitToThePickup() throws {
        let route = DemoRoutes.drive
        let start = try XCTUnwrap(route.first)
        XCTAssertLessThan(Geo.distance(start, GeoPoint(35.6719, 139.6953)), 5)
        XCTAssertLessThan(Geo.distance(start, DemoScenario.yoyogiPark.point), 75)
        let pickup = GeoPoint(35.673975, 139.693231)
        let end = try XCTUnwrap(route.firstIndex { Geo.distance($0, pickup) < 15 })
        XCTAssertGreaterThan(end, 1)
        for i in 0..<end {
            XCTAssertLessThan(Geo.distance(route[i], route[i + 1]), 200)
        }
    }
}
