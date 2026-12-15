import Foundation
import XCTest
@testable import ContourCore

final class InsightsAggregatesTests: XCTestCase {
    private let cal = TestSupport.tokyo

    func testModeSplitAndSpeed() {
        let items = [
            trip(date(2026, 12, 2, 8), hours: 0.5, meters: 2_000, mode: .walking, maxSpeed: 2),
            trip(date(2026, 12, 2, 9), hours: 0.5, meters: 3_000, mode: .walking, maxSpeed: 3),
            trip(date(2026, 12, 2, 10), hours: 1, meters: 15_000, mode: .train, maxSpeed: 20)
        ]
        let result = InsightsCalculator.compute(items, in: month(2026, 12), calendar: cal)
        XCTAssertEqual(result.totalDistance, 20_000, accuracy: 0.001)
        XCTAssertEqual(result.movingTime, 7_200, accuracy: 0.001)
        XCTAssertEqual(result.distanceByMode.map(\.mode), [.train, .walking])
        let walking = result.distanceByMode[1]
        XCTAssertEqual(walking.distance, 5_000, accuracy: 0.001)
        XCTAssertEqual(walking.duration, 3_600, accuracy: 0.001)
        XCTAssertEqual(walking.averageSpeed, 5_000.0 / 3_600, accuracy: 0.001)
        XCTAssertEqual(walking.maxSpeed, 3)
        XCTAssertEqual(walking.distanceShare, 0.25)
        XCTAssertEqual(walking.timeShare, 0.5)
        XCTAssertEqual(result.longestTrip?.mode, .train)
    }

    func testStreaksAllowYesterdayAndResetAfterGap() {
        let dates = Set([1, 2, 3, 5, 6, 12].map { date(2026, 12, $0, 10) })
        XCTAssertEqual(InsightAggregates.streaks(dates, asOf: date(2026, 12, 7), calendar: cal),
                       ActiveStreaks(current: 2, longest: 3))
        XCTAssertEqual(InsightAggregates.streaks(dates, asOf: date(2026, 12, 8), calendar: cal),
                       ActiveStreaks(current: 0, longest: 3))
    }

    func testTrendsCompareSameElapsedTimeAndIncludeYearAgo() {
        let items = [
            trip(date(2026, 12, 4), meters: 3_000),
            trip(date(2026, 11, 3), meters: 2_000),
            trip(date(2026, 11, 5, 11), hours: 2, meters: 2_000),
            trip(date(2026, 11, 20), meters: 9_000),
            trip(date(2025, 12, 2), meters: 6_000)
        ]
        let summary = report(items, now: date(2026, 12, 5, 12))
        XCTAssertTrue(summary.isPartialPeriod)
        XCTAssertEqual(summary.comparisons.map(\.distance), [3_000, 3_000, 6_000])
        XCTAssertEqual(summary.comparisons[1].change, 0)
        XCTAssertEqual(summary.comparisons[2].change, -0.5)
        let withEmptyBaseline = report([items[0]], now: date(2026, 12, 5))
        XCTAssertNil(withEmptyBaseline.comparisons[1].change)
        XCTAssertEqual(withEmptyBaseline.comparisons[1].difference, 3_000)
        let historical = report(items, now: date(2027, 1, 1))
        XCTAssertFalse(historical.isPartialPeriod)
        XCTAssertEqual(historical.comparisons[1].distance, 13_000)
    }

    func testRollingAverageIncludesQuietDaysAndHistoryBeforeMonth() {
        XCTAssertEqual(InsightAggregates.rollingAverage([0, 6, 0, 12], window: 3), [0, 3, 2, 6])
        let summary = report([
            trip(date(2026, 11, 28), meters: 7_000),
            trip(date(2026, 12, 1), meters: 7_000),
            trip(date(2026, 12, 1, 10), meters: 14_000, mode: .train)
        ], now: date(2026, 12, 6))
        XCTAssertEqual(summary.charts[nil]?.map(\.average), [4_000, 4_000, 4_000, 4_000, 3_000])
        XCTAssertEqual(summary.charts[.walking]?.map(\.average), [2_000, 2_000, 2_000, 2_000, 1_000])
        XCTAssertEqual(summary.charts[.train]?.first?.distance, 14_000)
    }

    func testHourHistogramUsesFirstAndLastMovementAndSplitsMidnight() {
        let items = [
            trip(date(2026, 12, 1, 6), meters: 1_000),
            trip(date(2026, 12, 1, 12), meters: 1_000),
            trip(date(2026, 12, 1, 23), hours: 2, meters: 2_000),
            trip(date(2026, 12, 2, 18), meters: 3_000)
        ]
        let result = InsightsCalculator.compute(items, in: month(2026, 12), calendar: cal)
        XCTAssertEqual(result.dailyDistance.prefix(2).map(\.distance), [3_000, 4_000])
        XCTAssertEqual(result.hours[6].starts, 1)
        XCTAssertEqual(result.hours[0].starts, 1)
        XCTAssertEqual(result.hours[12].starts, 0)
        XCTAssertEqual(result.hours[23].ends, 1)
        XCTAssertEqual(result.hours[19].ends, 1)
        XCTAssertEqual(result.hours.map(\.ends).reduce(0, +), 2)
    }

    func testPlacesRankAndFirstVisitUsesLifetimeCount() {
        let first = date(2026, 12, 1)
        func visit(_ key: String, at start: Date, hours: Double, first: Date, lifetimeCount: Int) -> InsightItem {
            InsightItem(isVisit: true, mode: .unknown, start: start, end: start.addingTimeInterval(hours * 3_600),
                        distance: 0, placeKey: key, placeName: key, placeFirstSeen: first, lifetimePlaceVisits: lifetimeCount)
        }
        let items = [
            visit("Park", at: first, hours: 2, first: first, lifetimeCount: 1),
            visit("Station", at: first, hours: 0.25, first: date(2026, 11, 2), lifetimeCount: 9),
            visit("Station", at: date(2026, 12, 2), hours: 0.25, first: date(2026, 11, 2), lifetimeCount: 9),
            visit("Museum", at: first, hours: 1, first: first, lifetimeCount: 2)
        ]
        let summary = InsightsCalculator.compute(items, in: month(2026, 12), calendar: cal)
        XCTAssertEqual(summary.topPlaces.map(\.name), ["Park", "Museum", "Station"])
        XCTAssertEqual(summary.placesByVisits.first?.name, "Station")
        XCTAssertEqual(summary.topPlaces.filter(\.isNew).map(\.name), ["Park", "Museum"])
        XCTAssertEqual(summary.topPlaces.filter(\.isFirstVisit).map(\.name), ["Park"])
    }

    func testPeriodExcludesFutureAndUndatedFogCells() {
        let now = date(2026, 12, 11)
        let dates = [1: date(2026, 11, 30), 2: date(2026, 12, 1), 3: date(2026, 12, 10), 4: now] as [UInt64: Date]
        let result = InsightAggregates.report([], period: month(2026, 12), annual: false, now: now,
                                              datedCells: dates, undatedCells: 9, calendar: cal)
        XCTAssertEqual(result.newCells, 2)
        XCTAssertEqual(result.undatedCells, 9)
        XCTAssertEqual(result.dayCount, 31)
        XCTAssertEqual(result.charts[nil]?.count, 10)
    }

    func testYearReportWithDenseFixture() {
        let year = InsightsCalculator.year(containing: date(2026, 1, 1), calendar: cal)
        let days = InsightAggregates.days(in: year, calendar: cal)
        let items = days.flatMap { day in
            (0..<24).map { hour in trip(day.addingTimeInterval(Double(hour) * 3_600), meters: 1_000) }
        }
        let dates = Dictionary(uniqueKeysWithValues: (0..<20_000).map { (UInt64($0), days[$0 % days.count]) })
        let start = Date()
        let report = InsightAggregates.report(items, period: year, annual: true, now: year.end,
                                              datedCells: dates, undatedCells: 0, calendar: cal)
        print("Year aggregate fixture (\(items.count) trips, \(dates.count) fog cells): \(Date().timeIntervalSince(start)) s")
        XCTAssertEqual(report.summary.tripCount, 8_760)
        XCTAssertEqual(report.newCells, 20_000)
        XCTAssertEqual(report.streaks.longest, 365)
    }

    private func month(_ year: Int, _ month: Int) -> DateInterval {
        InsightsCalculator.month(containing: date(year, month, 1), calendar: cal)
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func trip(_ start: Date, hours: Double = 1, meters: Double, mode: TransportMode = .walking,
                      maxSpeed: Double = 0) -> InsightItem {
        InsightItem(isVisit: false, mode: mode, start: start, end: start.addingTimeInterval(hours * 3_600),
                    distance: meters, placeKey: nil, placeName: nil, placeFirstSeen: nil, maxSpeed: maxSpeed)
    }

    private func report(_ items: [InsightItem], now: Date) -> InsightReport {
        InsightAggregates.report(items, period: month(2026, 12), annual: false, now: now,
                                 datedCells: [:], undatedCells: 0, calendar: cal)
    }
}
