import XCTest
@testable import ContourCore

final class PlaceStatsTests: XCTestCase {
    private let cal = TestSupport.tokyo

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testEmptyInputHasZeroStatsAndAFullMonthAxis() {
        let s = PlaceStats.compute([], now: date(2026, 12, 14, 12), calendar: cal)
        XCTAssertEqual(s.visitCount, 0)
        XCTAssertEqual(s.totalDuration, 0)
        XCTAssertEqual(s.averageDuration, 0)
        XCTAssertNil(s.firstVisit)
        XCTAssertNil(s.lastVisit)
        XCTAssertNil(s.longestVisit)
        XCTAssertNil(s.typicalArrivalHour)
        XCTAssertNil(s.steps)
        XCTAssertNil(s.activeEnergy)
        XCTAssertEqual(s.monthly.count, 12)
        XCTAssertEqual(s.monthly.first?.month, date(2026, 1, 1))
        XCTAssertEqual(s.monthly.last?.month, date(2026, 12, 1))
        XCTAssertTrue(s.monthly.allSatisfy { $0.count == 0 })
    }

    func testTotalsAverageLongestAndHealth() {
        let visits = [
            PlaceVisit(start: date(2026, 12, 1, 9), end: date(2026, 12, 1, 10), steps: 400, activeEnergy: 30),
            PlaceVisit(start: date(2026, 12, 3, 9, 15), end: date(2026, 12, 3, 12, 15), steps: 600),
            PlaceVisit(start: date(2026, 12, 5, 18), end: date(2026, 12, 5, 18, 30)),
        ]
        let s = PlaceStats.compute(visits, now: date(2026, 12, 14), calendar: cal)
        XCTAssertEqual(s.visitCount, 3)
        XCTAssertEqual(s.totalDuration, 4.5 * 3_600, accuracy: 0.001)
        XCTAssertEqual(s.averageDuration, 1.5 * 3_600, accuracy: 0.001)
        XCTAssertEqual(s.firstVisit, date(2026, 12, 1, 9))
        XCTAssertEqual(s.lastVisit, date(2026, 12, 5, 18, 30))
        XCTAssertEqual(s.longestVisit?.start, date(2026, 12, 3, 9, 15))
        XCTAssertEqual(s.typicalArrivalHour, 9)
        XCTAssertEqual(s.steps, 1_000)
        XCTAssertEqual(s.activeEnergy ?? 0, 30, accuracy: 0.001)
    }

    func testMonthsWithoutVisitsStayZeroAndOldVisitsFallOffTheChart() {
        let visits = [
            PlaceVisit(start: date(2025, 6, 10, 10), end: date(2025, 6, 10, 11)), // older than 12 months
            PlaceVisit(start: date(2026, 3, 2, 10), end: date(2026, 3, 2, 12)),
            PlaceVisit(start: date(2026, 3, 20, 10), end: date(2026, 3, 20, 11)),
            PlaceVisit(start: date(2026, 12, 1, 8), end: date(2026, 12, 1, 9)),
        ]
        let s = PlaceStats.compute(visits, now: date(2026, 12, 14), calendar: cal)
        XCTAssertEqual(s.visitCount, 4) // totals still include every visit
        XCTAssertEqual(s.monthly.map(\.count), [0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 1])
        XCTAssertEqual(s.monthly[2].duration, 3 * 3_600, accuracy: 0.001)
        XCTAssertEqual(s.monthly.reduce(0) { $0 + $1.count }, 3)
    }

    func testVisitAcrossMidnightCountsOnceInItsStartMonth() {
        // 23:00 on 30 November to 02:00 on 1 December, Tokyo time.
        let v = PlaceVisit(start: date(2026, 11, 30, 23), end: date(2026, 12, 1, 2))
        let s = PlaceStats.compute([v], now: date(2026, 12, 14), calendar: cal)
        XCTAssertEqual(s.visitCount, 1)
        XCTAssertEqual(s.totalDuration, 3 * 3_600, accuracy: 0.001)
        XCTAssertEqual(s.monthly[10].count, 1) // November
        XCTAssertEqual(s.monthly[11].count, 0) // December
        XCTAssertEqual(s.monthly[10].duration, 3 * 3_600, accuracy: 0.001)
        XCTAssertNil(s.typicalArrivalHour) // fewer than three visits
    }

    func testArrivalHourUsesTheCalendarsTimeZone() {
        // 23:30 Tokyo is 14:30 UTC; the hour must be read in Tokyo.
        let visits = (1...3).map { d in PlaceVisit(start: date(2026, 12, d, 23, 30), end: date(2026, 12, d + 1, 1)) }
        let s = PlaceStats.compute(visits, now: date(2026, 12, 14), calendar: cal)
        XCTAssertEqual(s.typicalArrivalHour, 23)
    }

    func testGroupingJoinsCaseAndWidthVariantsNearby() {
        let base = GeoPoint(35.6595, 139.7005)
        let entries: [PlaceGrouping.Entry] = [
            .init(name: "Cafe X", center: base),
            .init(name: "Park", center: base),
            .init(name: "cafe  x", center: Geo.destination(from: base, distance: 80, bearing: 90)),
            .init(name: "ＣＡＦＥ Ｘ", center: Geo.destination(from: base, distance: 140, bearing: 0)),
            .init(name: "Cafe X", center: Geo.destination(from: base, distance: 2_000, bearing: 180)), // a branch
        ]
        XCTAssertEqual(PlaceGrouping.groups(entries), [[0, 2, 3], [1], [4]])
    }

    func testGroupingChainsDriftingPins() {
        let base = GeoPoint(35.6595, 139.7005)
        let entries = (0..<3).map {
            PlaceGrouping.Entry(name: "Home", center: Geo.destination(from: base, distance: Double($0) * 120, bearing: 90))
        }
        XCTAssertEqual(PlaceGrouping.groups(entries), [[0, 1, 2]])
        XCTAssertEqual(PlaceGrouping.groups([]), [])
    }

    func testMergeSumsAndKeepsTheUserName() {
        let base = GeoPoint(35.6595, 139.7005)
        let s: [PlaceMerge.Source] = [
            .init(name: "cafe x", center: base, radius: 40, isUserNamed: false, visitCount: 6, totalDuration: 600,
                  firstVisit: date(2026, 2, 1), lastVisit: date(2026, 11, 1), photoIDs: ["a", "b"], aliases: []),
            .init(name: "Cafe X", center: Geo.destination(from: base, distance: 60, bearing: 90), radius: 70,
                  isUserNamed: true, visitCount: 2, totalDuration: 300, firstVisit: date(2026, 5, 1),
                  lastVisit: date(2026, 12, 1), photoIDs: ["b", "c"], aliases: ["Old Cafe"]),
        ]
        let r = PlaceMerge.combine(s)!
        XCTAssertEqual(r.keep, 1)
        XCTAssertEqual(r.name, "Cafe X")
        XCTAssertTrue(r.isUserNamed)
        XCTAssertEqual(r.visitCount, 8)
        XCTAssertEqual(r.totalDuration, 900)
        XCTAssertEqual(r.firstVisit, date(2026, 2, 1))
        XCTAssertEqual(r.lastVisit, date(2026, 12, 1))
        XCTAssertEqual(r.photoIDs, ["a", "b", "c"])
        XCTAssertEqual(r.aliases, ["cafe x", "Old Cafe"])
        XCTAssertEqual(r.radius, 70)
        // Weighted 6:2 towards the busier pin: 15 m east of it.
        XCTAssertEqual(Geo.distance(r.center, base), 15, accuracy: 1)
        XCTAssertNil(PlaceMerge.combine([]))
    }

    func testMergedChainMatchesEveryOriginalCenter() throws {
        let base = GeoPoint(35.6581, 139.7017)
        let sources: [PlaceMerge.Source] = (0...6).map { index in
            let point = Geo.destination(from: base, distance: Double(index) * 110, bearing: 90)
            return .init(name: "Park", center: point, radius: 40, isUserNamed: false, visitCount: 2,
                         totalDuration: 600, firstVisit: nil, lastVisit: nil, photoIDs: [], aliases: [])
        }
        let merged = try XCTUnwrap(PlaceMerge.combine(sources))
        var place = KnownPlace(id: UUID(), center: merged.center, radius: merged.radius, name: merged.name,
                               isUserNamed: merged.isUserNamed, visitCount: merged.visitCount)
        for source in sources {
            XCTAssertEqual(PlaceClusterer.match(center: source.center, radius: 35, in: [place])?.id, place.id)
            place = PlaceClusterer.learn(place, visitCenter: source.center, visitRadius: 35)
        }
    }

    func testMergeWithoutUserNameKeepsTheBusiest() {
        let p = GeoPoint(35.0, 139.0)
        let s: [PlaceMerge.Source] = [
            .init(name: "CAFE X", center: p, radius: 50, isUserNamed: false, visitCount: 1, totalDuration: 0,
                  firstVisit: nil, lastVisit: nil, photoIDs: [], aliases: []),
            .init(name: "cafe x", center: p, radius: 50, isUserNamed: false, visitCount: 3, totalDuration: 0,
                  firstVisit: nil, lastVisit: nil, photoIDs: [], aliases: []),
        ]
        let r = PlaceMerge.combine(s)!
        XCTAssertEqual(r.keep, 1)
        XCTAssertFalse(r.isUserNamed)
        XCTAssertEqual(r.name, "CAFE X") // `preferred`: upper beats all-lower
        XCTAssertNil(r.firstVisit)
    }

    func testPhotoUnionDeduplicatesAndSortsNewestFirst() {
        let ids = PlacePhotos.union([["a", "b"], ["b", "c"], ["d"]],
                                   dates: ["a": date(2026, 1, 1), "b": date(2026, 3, 1), "c": date(2026, 2, 1)],
                                   fallback: ["d": date(2026, 2, 15)])
        XCTAssertEqual(ids, ["b", "d", "c", "a"])
        XCTAssertEqual(Set(ids).count, 4)
        // Undated identifiers keep their order after dated ones.
        XCTAssertEqual(PlacePhotos.union([["x", "y"], ["z"]], dates: ["z": date(2026, 1, 1)]), ["z", "x", "y"])
        XCTAssertEqual(PlacePhotos.union([], dates: [:]), [])
    }

    func testVisitNeedsFetchOnlyWhenNeverOrSearchedTooEarly() {
        let end = date(2026, 12, 1, 12)
        XCTAssertTrue(PlacePhotos.visitNeedsFetch(end: end, fetchedAt: nil))
        XCTAssertTrue(PlacePhotos.visitNeedsFetch(end: end, fetchedAt: date(2026, 12, 1, 11)))
        XCTAssertFalse(PlacePhotos.visitNeedsFetch(end: end, fetchedAt: date(2026, 12, 1, 13)))
    }
}
