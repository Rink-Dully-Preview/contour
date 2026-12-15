import XCTest
@testable import ContourCore

/// Issue #3: visits snap to known places; a name the person typed is sticky across GPS drift and is never
/// replaced; names are compared without case or width.
final class PlaceClustererTests: XCTestCase {
    private let house = GeoPoint(35.6716, 139.6949)

    private func place(_ name: String, at p: GeoPoint, radius: Double = 40, named: Bool, visits: Int) -> KnownPlace {
        KnownPlace(id: UUID(), center: p, radius: radius, name: name, isUserNamed: named, visitCount: visits)
    }

    func testMatchesNearbyPlaceAndPrefersNamed() {
        let center = GeoPoint(35.6585, 139.7022)
        let named = place("Studio", at: Geo.destination(from: center, distance: 40, bearing: 0), radius: 50,
                          named: true, visits: 2)
        let other = place("Shop", at: Geo.destination(from: center, distance: 30, bearing: 180), radius: 50,
                          named: false, visits: 1)
        XCTAssertEqual(PlaceClusterer.match(center: center, radius: 30, in: [named, other])?.name, "Studio")
        let far = Geo.destination(from: center, distance: 500, bearing: 90)
        XCTAssertNil(PlaceClusterer.match(center: far, radius: 30, in: [named, other]))
    }

    func testLearningMovesCentreAndCountsVisits() {
        let p = place("X", at: GeoPoint(35.0, 139.0), named: true, visits: 1)
        let visit = Geo.destination(from: p.center, distance: 20, bearing: 90)
        let learned = PlaceClusterer.learn(p, visitCenter: visit, visitRadius: 30)
        XCTAssertEqual(learned.visitCount, 2)
        XCTAssertEqual(Geo.distance(learned.center, p.center), 10, accuracy: 0.5)
    }

    func testUserNamedHouseIsStickyAcrossDrift() {
        let named = place("House", at: house, radius: 35, named: true, visits: 3)
        for (d, bearing) in [(30.0, 10.0), (80, 120), (140, 250)] {
            let visit = Geo.destination(from: house, distance: d, bearing: bearing)
            XCTAssertEqual(PlaceClusterer.match(center: visit, radius: 25, in: [named])?.name, "House", "\(d) m")
        }
        let elsewhere = Geo.destination(from: house, distance: 300, bearing: 45)
        XCTAssertNil(PlaceClusterer.match(center: elsewhere, radius: 25, in: [named]))
    }

    func testUserNamedPlaceBeatsACloserDriftSibling() {
        // A stray unnamed place left 40 m away by drift must not take visits from "House".
        let named = place("House", at: house, radius: 35, named: true, visits: 12)
        let sibling = place("Unknown street 3", at: Geo.destination(from: house, distance: 70, bearing: 90),
                            radius: 35, named: false, visits: 1)
        let visit = Geo.destination(from: house, distance: 55, bearing: 90)
        XCTAssertEqual(PlaceClusterer.match(center: visit, radius: 30, in: [named, sibling])?.name, "House")
    }

    func testEstablishedNeighbourRightThereStillWins() {
        // ...but a well-known place the visit is right on top of is not swallowed by a named place 90 m away.
        let named = place("House", at: house, radius: 35, named: true, visits: 12)
        let cafe = Geo.destination(from: house, distance: 95, bearing: 0)
        let neighbour = place("Cafe", at: cafe, radius: 30, named: false, visits: 6)
        let visit = Geo.destination(from: cafe, distance: 10, bearing: 180)
        XCTAssertEqual(PlaceClusterer.match(center: visit, radius: 20, in: [named, neighbour])?.name, "Cafe")
    }

    func testTwoNamedPlacesPickTheNearest() {
        let a = place("House", at: house, radius: 35, named: true, visits: 40)
        let b = place("Studio", at: Geo.destination(from: house, distance: 120, bearing: 0), radius: 35, named: true,
                      visits: 2)
        let visit = Geo.destination(from: house, distance: 75, bearing: 0)
        XCTAssertEqual(PlaceClusterer.match(center: visit, radius: 25, in: [a, b])?.name, "Studio")
    }

    func testLearningKeepsTheNameAndCapsANamedPlacesGrowth() {
        var p = place("House", at: house, radius: 35, named: true, visits: 1)
        for i in 0..<30 {
            p = PlaceClusterer.learn(p, visitCenter: Geo.destination(from: house, distance: 140, bearing: Double(i * 50)),
                                     visitRadius: 60)
        }
        XCTAssertEqual(p.name, "House")
        XCTAssertTrue(p.isUserNamed)
        XCTAssertLessThanOrEqual(p.radius, 150)
    }

    func testNamesCompareWithoutCaseOrWidth() {
        XCTAssertEqual(PlaceNames.clean("  Cafe\u{3000} X \n"), "Cafe X")
        XCTAssertTrue(PlaceNames.same("cafe x", "CAFE  X"))
        XCTAssertTrue(PlaceNames.same("ＣＡＦＥ Ｘ", "Cafe X"))
        XCTAssertFalse(PlaceNames.same("ガスト", "カスト"))
        XCTAssertEqual(PlaceNames.preferred(["cafe x", "CAFE X", "Cafe X", "cafe x"]), "Cafe X")
        XCTAssertEqual(PlaceNames.preferred(["渋谷駅"]), "渋谷駅")
    }
}
