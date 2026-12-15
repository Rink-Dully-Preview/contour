import Foundation
import XCTest
@testable import ContourCore

final class CalendarActivityTests: XCTestCase {
    private func tokyo(firstWeekday: Int) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        cal.locale = Locale(identifier: "en_US_POSIX")
        cal.firstWeekday = firstWeekday
        return cal
    }

    private func date(_ cal: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    // MARK: Month grid

    func testDecemberGridSundayFirst() {
        let cal = tokyo(firstWeekday: 1)
        let grid = CalendarActivity.monthGrid(containing: date(cal, 2026, 12, 14, 15), calendar: cal)
        XCTAssertEqual(grid.count, 5)
        XCTAssertTrue(grid.allSatisfy { $0.count == 7 })
        // 1 December 2026 is a Tuesday: Sunday and Monday are empty.
        XCTAssertNil(grid[0][0])
        XCTAssertNil(grid[0][1])
        XCTAssertEqual(grid[0][2], date(cal, 2026, 12, 1))
        XCTAssertEqual(grid.flatMap { $0 }.compactMap { $0 }.count, 31)
        XCTAssertEqual(grid[4][4], date(cal, 2026, 12, 31))
        XCTAssertNil(grid[4][5])
        XCTAssertNil(grid[4][6])
    }

    func testDecemberGridMondayFirst() {
        let cal = tokyo(firstWeekday: 2)
        let grid = CalendarActivity.monthGrid(containing: date(cal, 2026, 12, 1), calendar: cal)
        XCTAssertEqual(grid.count, 5)
        XCTAssertNil(grid[0][0])
        XCTAssertEqual(grid[0][1], date(cal, 2026, 12, 1))
        // 14 December 2026 is a Monday: first column.
        XCTAssertEqual(grid[2][0], date(cal, 2026, 12, 14))
        XCTAssertEqual(grid[4][3], date(cal, 2026, 12, 31))
        XCTAssertEqual(grid[4][4...].compactMap { $0 }.count, 0)
    }

    func testFebruaryStartingOnSundayFillsFourWeeks() {
        let sunday = tokyo(firstWeekday: 1)
        let grid = CalendarActivity.monthGrid(containing: date(sunday, 2026, 2, 10), calendar: sunday)
        XCTAssertEqual(grid.count, 4)
        XCTAssertEqual(grid[0][0], date(sunday, 2026, 2, 1))
        XCTAssertEqual(grid[3][6], date(sunday, 2026, 2, 28))
        let monday = tokyo(firstWeekday: 2)
        let mGrid = CalendarActivity.monthGrid(containing: date(monday, 2026, 2, 10), calendar: monday)
        XCTAssertEqual(mGrid.count, 5)
        XCTAssertEqual(mGrid[0][6], date(monday, 2026, 2, 1))
        XCTAssertEqual(mGrid[0][0..<6].compactMap { $0 }.count, 0)
    }

    func testWeekdaySymbolsFollowFirstWeekday() {
        let sunday = CalendarActivity.weekdaySymbols(calendar: tokyo(firstWeekday: 1))
        let monday = CalendarActivity.weekdaySymbols(calendar: tokyo(firstWeekday: 2))
        XCTAssertEqual(sunday.count, 7)
        XCTAssertEqual(monday.count, 7)
        XCTAssertEqual(Array(sunday.dropFirst()) + [sunday[0]], monday)
    }

    func testMonthIntervalCoversTheWholeMonthInTokyo() {
        let cal = tokyo(firstWeekday: 1)
        let interval = CalendarActivity.monthInterval(containing: date(cal, 2026, 12, 31, 23, 30), calendar: cal)
        XCTAssertEqual(interval.start, date(cal, 2026, 12, 1))
        XCTAssertEqual(interval.end, date(cal, 2027, 1, 1))
    }

    // MARK: Day activity

    func testItemsAreCountedPerDay() {
        let cal = tokyo(firstWeekday: 1)
        let entries: [CalendarActivity.Entry] = [
            (date(cal, 2026, 12, 14, 8), date(cal, 2026, 12, 14, 9), 0, false),
            (date(cal, 2026, 12, 14, 9), date(cal, 2026, 12, 14, 9, 30), 4_000, true),
            (date(cal, 2026, 12, 14, 9, 30), date(cal, 2026, 12, 14, 18), 0, false),
            (date(cal, 2026, 12, 12, 10), date(cal, 2026, 12, 12, 11), 2_500, true),
        ]
        let days = CalendarActivity.days(for: entries, calendar: cal)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[date(cal, 2026, 12, 14)], DayActivity(items: 3, trips: 1, distance: 4_000))
        XCTAssertEqual(days[date(cal, 2026, 12, 12)], DayActivity(items: 1, trips: 1, distance: 2_500))
        XCTAssertNil(days[date(cal, 2026, 12, 13)])
    }

    func testItemCrossingMidnightCountsOnBothDays() {
        let cal = tokyo(firstWeekday: 2)
        // A night train 23:00–01:00 Tokyo time, 60 km: half the time (and distance) on each day.
        let entries: [CalendarActivity.Entry] = [
            (date(cal, 2026, 12, 13, 23), date(cal, 2026, 12, 14, 1), 60_000, true),
        ]
        let days = CalendarActivity.days(for: entries, calendar: cal)
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(days[date(cal, 2026, 12, 13)]?.items, 1)
        XCTAssertEqual(days[date(cal, 2026, 12, 14)]?.items, 1)
        XCTAssertEqual(days[date(cal, 2026, 12, 13)]?.distance ?? 0, 30_000, accuracy: 0.001)
        XCTAssertEqual(days[date(cal, 2026, 12, 14)]?.distance ?? 0, 30_000, accuracy: 0.001)
    }

    func testMultiDayVisitAndMidnightEdges() {
        let cal = tokyo(firstWeekday: 1)
        let entries: [CalendarActivity.Entry] = [
            // A stay from 20:00 on the 10th to 08:00 on the 13th covers four days.
            (date(cal, 2026, 12, 10, 20), date(cal, 2026, 12, 13, 8), 0, false),
            // Ending exactly at midnight does not touch the next day.
            (date(cal, 2026, 12, 20, 22), date(cal, 2026, 12, 21), 1_000, true),
            // A zero-length item counts on its own day.
            (date(cal, 2026, 12, 22, 12), date(cal, 2026, 12, 22, 12), 0, false),
        ]
        let days = CalendarActivity.days(for: entries, calendar: cal)
        for d in 10...13 { XCTAssertEqual(days[date(cal, 2026, 12, d)]?.items, 1, "day \(d)") }
        XCTAssertNil(days[date(cal, 2026, 12, 14)])
        XCTAssertEqual(days[date(cal, 2026, 12, 20)], DayActivity(items: 1, trips: 1, distance: 1_000))
        XCTAssertNil(days[date(cal, 2026, 12, 21)])
        XCTAssertEqual(days[date(cal, 2026, 12, 22)]?.items, 1)
    }

    func testDaysAreKeyedInTheCalendarsTimeZone() {
        // 23:30 UTC on the 13th is 08:30 on the 14th in Tokyo.
        let cal = tokyo(firstWeekday: 1)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let start = utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 23, minute: 30))!
        let days = CalendarActivity.days(for: [(start, start.addingTimeInterval(600), 500, true)], calendar: cal)
        XCTAssertEqual(Array(days.keys), [date(cal, 2026, 12, 14)])
    }

    func testIntensity() {
        XCTAssertEqual(CalendarActivity.intensity(nil), 0)
        XCTAssertEqual(CalendarActivity.intensity(DayActivity()), 0)
        let quiet = CalendarActivity.intensity(DayActivity(items: 1, trips: 0, distance: 0))
        let busy = CalendarActivity.intensity(DayActivity(items: 9, trips: 4, distance: 25_000))
        let huge = CalendarActivity.intensity(DayActivity(items: 40, trips: 20, distance: 500_000))
        XCTAssertGreaterThanOrEqual(quiet, 0.35)
        XCTAssertGreaterThan(busy, quiet)
        XCTAssertEqual(huge, 1, accuracy: 1e-9)
    }

    /// EF-16: a record that began more than 400 days before the month shown still counts in it, with its
    /// distance shared out over its whole length.
    func testLongRecordCountsInTheMonthShown() {
        let cal = TestSupport.tokyo
        let start = cal.date(from: DateComponents(year: 2025, month: 1, day: 1))!
        let end = cal.date(byAdding: .day, value: 500, to: start)!
        let month = CalendarActivity.monthInterval(containing: cal.date(byAdding: .day, value: 450, to: start)!,
                                                   calendar: cal)
        let days = CalendarActivity.days(for: [(start, end, 50_000, false)], calendar: cal, within: month)
        let inMonth = CalendarActivity.days(for: [(start, end, 50_000, false)], calendar: cal)
        XCTAssertNil(inMonth[month.start], "without the range the old 400-day cap applies")
        XCTAssertEqual(days.count, cal.range(of: .day, in: .month, for: month.start)?.count)
        XCTAssertEqual(days[month.start]?.items, 1)
        XCTAssertEqual(days[month.start]?.distance ?? 0, 100, accuracy: 0.5)
        XCTAssertTrue(days.keys.allSatisfy { month.contains($0) })
    }
}
