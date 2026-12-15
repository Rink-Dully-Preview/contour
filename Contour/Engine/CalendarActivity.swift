import Foundation

/// What was recorded on one calendar day, for the dots in the calendar sheet (issue #6).
struct DayActivity: Equatable, Sendable {
    /// Visits and trips that overlap the day (an item crossing midnight counts on both days).
    var items = 0
    var trips = 0
    /// Metres travelled that day; an item crossing midnight is shared out by time.
    var distance: Double = 0
}

/// Pure maths behind the Contour month grid: which days have data, and how a month is laid out in weeks.
enum CalendarActivity {
    typealias Entry = (start: Date, end: Date, distance: Double, isTrip: Bool)

    /// Activity per day (keyed by the day's start in `calendar`). An item counts on every day it overlaps
    /// (end > day start and start < day end, like the day's own query); a zero-length item counts on its start day.
    ///
    /// `within` (the month on screen) limits the days worked out (EF-16): an item that began long before it
    /// still counts on the days shown, its distance shared out over its whole length. Without it the days run
    /// from each item's start, at most 400 of them.
    static func days(for items: [Entry], calendar: Calendar, within range: DateInterval? = nil) -> [Date: DayActivity] {
        var out: [Date: DayActivity] = [:]
        for item in items {
            let end = max(item.start, item.end)
            let length = end.timeIntervalSince(item.start)
            if let range, end < range.start || item.start >= range.end { continue }
            let first = range.map { max(item.start, $0.start) } ?? item.start
            var day = calendar.startOfDay(for: first)
            // A runaway item (bad clock) must not walk the loop for years.
            for _ in 0..<400 {
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                let overlap = min(end, next).timeIntervalSince(max(item.start, day))
                if overlap > 0 || (length == 0 && day <= item.start && item.start < next) {
                    var a = out[day] ?? DayActivity()
                    a.items += 1
                    if item.isTrip { a.trips += 1 }
                    a.distance += length > 0 ? item.distance * overlap / length : item.distance
                    out[day] = a
                }
                if next >= end || range.map({ next >= $0.end }) == true { break }
                day = next
            }
        }
        return out
    }

    /// The first day of the month that contains `date`.
    static func monthStart(containing date: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: parts).map { calendar.startOfDay(for: $0) } ?? calendar.startOfDay(for: date)
    }

    /// The month containing `date`, from its first day to the first day of the next month (for one ranged fetch).
    static func monthInterval(containing date: Date, calendar: Calendar) -> DateInterval {
        let start = monthStart(containing: date, calendar: calendar)
        let end = calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(31 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// The month as weeks of seven days starting on `calendar.firstWeekday`; days outside the month are nil.
    static func monthGrid(containing date: Date, calendar: Calendar) -> [[Date?]] {
        let start = monthStart(containing: date, calendar: calendar)
        let count = calendar.range(of: .day, in: .month, for: start)?.count ?? 30
        let lead = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: lead)
        for offset in 0..<count {
            cells.append(calendar.date(byAdding: .day, value: offset, to: start))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<($0 + 7)]) }
    }

    /// Very short weekday names in grid order (starting on `calendar.firstWeekday`).
    static func weekdaySymbols(calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return symbols }
        let first = (calendar.firstWeekday - 1 + 7) % 7
        return Array(symbols[first...] + symbols[..<first])
    }

    /// Dot strength from 0 (nothing recorded) to 1 (the busiest kind of day). Any recorded day starts at 0.35 so
    /// it always reads; more items and more distance make it stronger, against fixed everyday scales so a quiet
    /// month does not look busy.
    static func intensity(_ activity: DayActivity?) -> Double {
        guard let a = activity, a.items > 0 else { return 0 }
        let byItems = min(1, log(1 + Double(a.items)) / log(1 + 12))
        let byDistance = min(1, log(1 + max(0, a.distance) / 1_000) / log(1 + 40))
        return 0.35 + 0.65 * max(byItems, byDistance)
    }
}
