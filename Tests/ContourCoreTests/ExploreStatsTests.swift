import Foundation
import XCTest
@testable import ContourCore

final class ExploreStatsTests: XCTestCase {
    private let cal = TestSupport.tokyo

    func testMilestonesAndThresholds() {
        XCTAssertEqual(ExploreStats.badges(cellCount: 0, area: 0, wardFractions: [], regionCount: 0,
                                          longestStreak: 0, countryCount: 0), [])
        XCTAssertEqual(ExploreStats.badges(cellCount: 1, area: 9_999_999, wardFractions: [0.01], regionCount: 1,
                                          longestStreak: 99, countryCount: 1), [.firstCell])
        XCTAssertEqual(ExploreStats.badges(cellCount: 23, area: 10_000_000, wardFractions: [0.01001], regionCount: 2,
                                          longestStreak: 100, countryCount: 2), Set(ExploreBadge.allCases))
    }

    func testTriviaIsStableWithinTokyoDayAndRotatesAtMidnight() {
        let facts: [ExploreFact] = [.yamanoteLoops(3), .tokyoFogged(0.12), .longestStreak(4)]
        let morning = TestSupport.demoDay
        let later = morning.addingTimeInterval(22 * 3_600)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: morning)!
        XCTAssertEqual(ExploreStats.fact(facts, on: morning, calendar: cal),
                       ExploreStats.fact(facts, on: later, calendar: cal))
        XCTAssertNotEqual(ExploreStats.fact(facts, on: later, calendar: cal),
                          ExploreStats.fact(facts, on: tomorrow, calendar: cal))
        XCTAssertNil(ExploreStats.fact([], on: morning, calendar: cal))
    }

    func testReportThisWeekUndatedCellsAndRegions() {
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 18))!
        let key = FogGrid.key(for: GeoPoint(35.67, 139.70))
        let nagano = FogGrid.key(for: GeoPoint(36.70, 137.85))
        let abroad = FogGrid.key(for: GeoPoint(37.56, 126.99))
        let parent = FogGrid.parent(of: key, at: ExploreStats.localityZoom)
        let naganoParent = FogGrid.parent(of: nagano, at: ExploreStats.localityZoom)
        let foreignParent = FogGrid.parent(of: abroad, at: ExploreStats.localityZoom)
        let report = ExploreStats.report(cells: [key, nagano, abroad],
                                         firstSeen: [key: now, abroad: now.addingTimeInterval(-15 * 86_400)],
                                         localities: [parent: "Shibuya City", naganoParent: "Hakuba"],
                                         estimates: [:], regions: [foreignParent: ExploreRegion(administrativeArea: "Seoul", countryCode: "KR")],
                                         timeline: ExploreTimeline(), home: nil, now: now, calendar: cal)
        XCTAssertEqual(report.newCellsThisWeek, 1)
        XCTAssertEqual(report.dailyCells.count, 30)
        XCTAssertEqual(report.dailyCells.map(\.count).reduce(0, +), 2)
        XCTAssertEqual(report.undatedCells, 1)
        XCTAssertEqual(report.badges, [.firstCell, .newRegion, .newCountry])
        XCTAssertGreaterThan(report.tokyoFraction ?? 0, 0)
        XCTAssertEqual(report.districts.first?.representativeCell, key)
    }

    /// EF-6: one row per district whatever the spelling, and a ward name counts toward Tokyo only in Tokyo.
    func testDistrictsAreKeyedByPrefectureNotSpelling() {
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 18))!
        let shibuya = [GeoPoint(35.6580, 139.7016), GeoPoint(35.6640, 139.6980)].map { FogGrid.key(for: $0) }
        let chiba = FogGrid.key(for: GeoPoint(35.6074, 140.1065))
        func tile(_ key: UInt64) -> UInt64 { FogGrid.parent(of: key, at: ExploreStats.localityZoom) }
        XCTAssertNotEqual(tile(shibuya[0]), tile(shibuya[1]))
        let tokyo = ExploreRegion(administrativeArea: "Tokyo", countryCode: "JP")
        let localities = [tile(shibuya[0]): "Shibuya City", tile(shibuya[1]): "渋谷区", tile(chiba): "Chuo Ward"]
        let regions = [tile(shibuya[0]): tokyo, tile(shibuya[1]): ExploreRegion(administrativeArea: "東京都", countryCode: "JP"),
                       tile(chiba): ExploreRegion(administrativeArea: "Chiba", countryCode: "JP")]
        let walk = ExploreTrack(start: now, end: now.addingTimeInterval(600), isVisit: false, mode: .walking,
                                distance: 800, anchors: [], samples: [
                                    GeoSample(timestamp: now, latitude: 35.6580, longitude: 139.7016),
                                    GeoSample(timestamp: now.addingTimeInterval(600), latitude: 35.6640, longitude: 139.6980)])
        let timeline = ExploreStats.timeline([walk], localities: localities, regions: regions, calendar: cal)
        let report = ExploreStats.report(cells: Set(shibuya + [chiba]), firstSeen: [:], localities: localities,
                                         estimates: ["JP|chiba|chuo": 44_000_000], regions: regions,
                                         timeline: timeline, home: nil, now: now, calendar: cal)
        let byKey = Dictionary(uniqueKeysWithValues: report.districts.map { ($0.key, $0) })
        XCTAssertEqual(Set(byKey.keys), ["JP|tokyo|shibuya", "JP|chiba|chuo"])
        let ward = try! XCTUnwrap(byKey["JP|tokyo|shibuya"])
        XCTAssertEqual(ward.totalArea, 15.11 * 1_000_000)
        XCTAssertFalse(ward.isApproximate)
        XCTAssertEqual(ward.records.itemCount, 1)
        // Chiba's Chuo Ward is not Tokyo's: its own estimate, and no part of Tokyo's progress.
        XCTAssertEqual(byKey["JP|chiba|chuo"]?.totalArea, 44_000_000)
        XCTAssertEqual(byKey["JP|chiba|chuo"]?.isApproximate, true)
        let tokyoOnly = ExploreStats.report(cells: Set(shibuya), firstSeen: [:], localities: localities,
                                            estimates: [:], regions: regions, timeline: timeline, home: nil,
                                            now: now, calendar: cal)
        XCTAssertEqual(report.tokyoFraction, tokyoOnly.tokyoFraction)
        // Tiles named before regions were kept still read as Tokyo's wards.
        XCTAssertEqual(DistrictKey.make(name: "Chuo City", region: nil), "JP|tokyo|chuo")
        XCTAssertEqual(DistrictKey.make(name: "中央区", region: ExploreRegion(administrativeArea: "千葉県", countryCode: "JP")),
                       "JP|chiba|chuo")
    }

    /// EF-6: estimates cached by name move to their district keys.
    func testCachedEstimatesMigrateToDistrictKeys() {
        let localities: [UInt64: String] = [1: "Yokohama", 2: "Chuo Ward", 3: "Chuo Ward"]
        let regions: [UInt64: ExploreRegion] = [1: ExploreRegion(administrativeArea: "Kanagawa", countryCode: "JP"),
                                                2: ExploreRegion(administrativeArea: "Chiba", countryCode: "JP")]
        let migrated = DistrictKey.migrateEstimates(["Yokohama": 437_000_000, "Chuo Ward": 44_000_000],
                                                    localities: localities, regions: regions)
        XCTAssertEqual(migrated["JP|kanagawa|yokohama"], 437_000_000)
        XCTAssertEqual(migrated["JP|chiba|chuo"], 44_000_000)
    }

    func testHeatmapCountsDistinctItemsAtEveryZoomAndLatestFix() {
        let now = TestSupport.demoDay
        let point = GeoPoint(35.67, 139.70)
        let first = GeoSample(timestamp: now, latitude: point.latitude, longitude: point.longitude)
        let last = GeoSample(timestamp: now.addingTimeInterval(30), latitude: point.latitude, longitude: point.longitude)
        let visit = ExploreTrack(start: now, end: now.addingTimeInterval(60), isVisit: true, mode: .unknown,
                                 distance: 0, anchors: [point], samples: [])
        let walk = ExploreTrack(start: now, end: now.addingTimeInterval(65), isVisit: false, mode: .walking,
                                distance: 50, anchors: [point], samples: [first, last])
        let key = FogGrid.key(for: point)
        let parent = FogGrid.parent(of: key, at: ExploreStats.localityZoom)
        let result = ExploreStats.timeline([visit, walk], localities: [parent: "Shibuya"], calendar: cal)
        XCTAssertEqual(result.walkingDistance, 50)
        XCTAssertEqual(result.activeDates, [now])
        XCTAssertEqual(result.districtRecords["JP|tokyo|shibuya"], ExploreRecords(itemCount: 2, latestDate: last.timestamp))
        for zoom in HeatmapIndex.zooms {
            let cell = FogGrid.parent(of: key, at: zoom)
            XCTAssertEqual(result.heatmap.levels[zoom]?[cell]?.itemCount, 2)
        }
        let bounds = GeoBounds(minLatitude: 35.669, maxLatitude: 35.671,
                               minLongitude: 139.699, maxLongitude: 139.701)
        XCTAssertEqual(result.heatmap.visible(in: bounds).first?.key, key)
    }

    func testFogFileReadsOldKeysAndPreservesUnknownDatesOnUpgrade() throws {
        let old: UInt64 = 12
        let new: UInt64 = 23
        var legacyKey = old
        let legacyData = withUnsafeBytes(of: &legacyKey) { Data($0) }
        let decoded = try XCTUnwrap(FogCellFile.decode(legacyData))
        XCTAssertEqual(decoded.cells, [old])
        XCTAssertTrue(decoded.firstSeen.isEmpty)
        let date = TestSupport.demoDay
        let upgraded = FogCellFile.encode(cells: decoded.cells.union([new]), firstSeen: [new: date])
        let roundTrip = try XCTUnwrap(FogCellFile.decode(upgraded))
        XCTAssertEqual(roundTrip.cells, [old, new])
        XCTAssertEqual(roundTrip.firstSeen, [new: date])
        XCTAssertNil(FogCellFile.decode(upgraded.dropLast()))
    }

    func testFogTracksEarliestFixAndKeepsSilentGapsClearOfInventedCells() {
        let now = TestSupport.demoDay
        let a = GeoSample(timestamp: now, latitude: 35.67, longitude: 139.70)
        let b = GeoSample(timestamp: now.addingTimeInterval(300), latitude: 35.68, longitude: 139.71)
        let c = GeoSample(timestamp: now.addingTimeInterval(600), latitude: a.latitude, longitude: a.longitude)
        let dates = FogGrid.firstSeen(along: [a, b, c], radius: 0)
        XCTAssertEqual(dates, [FogGrid.key(for: a.point): a.timestamp, FogGrid.key(for: b.point): b.timestamp])
    }
}
