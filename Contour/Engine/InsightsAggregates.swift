import Foundation

struct HourActivity: Equatable, Identifiable, Sendable {
    let hour: Int
    var starts = 0
    var ends = 0
    var id: Int { hour }

    static var empty: [HourActivity] { (0..<24).map { HourActivity(hour: $0) } }
}

struct ActiveStreaks: Equatable, Sendable {
    var current = 0
    var longest = 0
}

struct InsightComparison: Equatable, Identifiable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case selected, previous, yearAgo
    }

    let id: Kind
    let start: Date
    let distance: Double
    /// Relative change of the selected period against this baseline.
    let change: Double?
    /// A zero baseline still has a direction, even when its relative change is undefined.
    let difference: Double
}

struct InsightChartDay: Identifiable, Sendable {
    let day: Date
    let position: Int
    let weekday: Int
    let week: Int
    let distance: Double
    let average: Double
    var id: Date { day }
}

struct InsightReport: Sendable {
    var summary = PeriodInsights()
    var comparisons: [InsightComparison] = []
    var charts: [TransportMode?: [InsightChartDay]] = [:]
    var streaks = ActiveStreaks()
    var newCells = 0
    var undatedCells = 0
    var isPartialPeriod = false
    var dayCount = 0
    var weekCount = 0
}

enum InsightAggregates {
    static func days(in interval: DateInterval, calendar: Calendar) -> [Date] {
        var days: [Date] = []
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            days.append(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
            day = next
        }
        return days
    }

    static func streaks(_ dates: Set<Date>, asOf now: Date, calendar: Calendar) -> ActiveStreaks {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        var streaks = ActiveStreaks()
        var last: Date?
        var run = 0
        for day in Set(dates.map { calendar.startOfDay(for: $0) }).sorted() where day <= today {
            let previous = calendar.date(byAdding: .day, value: -1, to: day)
            run = run > 0 && previous == last ? run + 1 : 1
            streaks.longest = max(streaks.longest, run)
            last = day
        }
        if last == today || last == yesterday { streaks.current = run }
        return streaks
    }

    static func rollingAverage(_ values: [Double], window: Int = 7) -> [Double] {
        guard window > 0 else { return values }
        var sum = 0.0
        return values.enumerated().map { index, value in
            sum += value
            if index >= window { sum -= values[index - window] }
            return sum / Double(min(window, index + 1))
        }
    }

    static func interval(containing date: Date, annual: Bool, calendar: Calendar) -> DateInterval {
        annual ? InsightsCalculator.year(containing: date, calendar: calendar)
            : InsightsCalculator.month(containing: date, calendar: calendar)
    }

    static func baselines(for period: DateInterval, annual: Bool, calendar: Calendar) -> [(InsightComparison.Kind, DateInterval)] {
        let previous = calendar.date(byAdding: annual ? .year : .month, value: -1, to: period.start)
        let yearAgo = annual ? nil : calendar.date(byAdding: .year, value: -1, to: period.start)
        return [(InsightComparison.Kind.previous, previous), (.yearAgo, yearAgo)].compactMap { kind, date in
            date.map { (kind, interval(containing: $0, annual: annual, calendar: calendar)) }
        }
    }

    static func report(_ items: [InsightItem], period: DateInterval, annual: Bool, now: Date,
                       datedCells: [UInt64: Date], undatedCells: Int, calendar: Calendar) -> InsightReport {
        let cutoff = min(period.end, max(period.start, now))
        let observed = DateInterval(start: period.start, end: cutoff)
        let summary = InsightsCalculator.compute(items, in: observed, calendar: calendar)
        let isPartial = cutoff < period.end
        let elapsedDays = calendar.dateComponents([.day], from: period.start, to: cutoff).day ?? 0
        let comparisons = [InsightComparison(id: .selected, start: period.start, distance: summary.totalDistance,
                                             change: nil, difference: 0)]
            + baselines(for: period, annual: annual, calendar: calendar).map { kind, baseline in
                let elapsed = calendar.date(byAdding: .day, value: elapsedDays, to: period.start) ?? cutoff
                let baselineDay = calendar.date(byAdding: .day, value: elapsedDays, to: baseline.start) ?? baseline.end
                let comparableEnd = isPartial ? min(baseline.end, baselineDay.addingTimeInterval(cutoff.timeIntervalSince(elapsed)))
                    : baseline.end
                let distance = distance(in: DateInterval(start: baseline.start, end: comparableEnd), items: items)
                let difference = summary.totalDistance - distance
                return InsightComparison(id: kind, start: baseline.start, distance: distance,
                                         change: distance > 0 ? difference / distance : nil, difference: difference)
            }

        // Include six preceding dates so the line is a true seven-day average from the first visible day.
        let lookback = calendar.date(byAdding: .day, value: -6, to: period.start) ?? period.start
        let leadIn = InsightsCalculator.compute(items, in: DateInterval(start: lookback, end: period.start), calendar: calendar)
        let observedDays = summary.dailyDistance.map(\.day)
        let allDays = days(in: period, calendar: calendar)
        let firstWeekday = weekday(period.start, calendar: calendar)
        let modes: [TransportMode?] = [nil] + summary.distanceByMode.map { Optional($0.mode) }
        var charts: [TransportMode?: [InsightChartDay]] = [:]
        for mode in modes {
            let prior = distances(in: leadIn, mode: mode)
            let values = distances(in: summary, mode: mode)
            let average = rollingAverage(prior + values).dropFirst(prior.count)
            charts[mode] = zip(zip(observedDays, values), average).enumerated().map { index, point in
                InsightChartDay(day: point.0.0, position: index + 1, weekday: (index + firstWeekday) % 7,
                                week: (index + firstWeekday) / 7, distance: point.0.1, average: point.1)
            }
        }
        return InsightReport(summary: summary, comparisons: comparisons, charts: charts,
                             streaks: streaks(summary.activeDates, asOf: cutoff.addingTimeInterval(-0.001), calendar: calendar),
                             newCells: datedCells.values.filter { $0 >= period.start && $0 < cutoff }.count,
                             undatedCells: undatedCells, isPartialPeriod: isPartial, dayCount: allDays.count,
                             weekCount: (allDays.count + firstWeekday + 6) / 7)
    }

    private static func weekday(_ date: Date, calendar: Calendar) -> Int {
        (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
    }

    private static func distances(in summary: PeriodInsights, mode: TransportMode?) -> [Double] {
        guard let mode else { return summary.dailyDistance.map(\.distance) }
        let byDay = summary.dailyDistanceByMode[mode] ?? [:]
        return summary.dailyDistance.map { byDay[$0.day, default: 0] }
    }

    private static func distance(in interval: DateInterval, items: [InsightItem]) -> Double {
        items.reduce(0) { sum, item in
            guard !item.isVisit else { return sum }
            let overlap = min(item.end, interval.end).timeIntervalSince(max(item.start, interval.start))
            guard overlap > 0 else { return sum }
            return sum + item.distance * overlap / item.end.timeIntervalSince(item.start)
        }
    }
}
