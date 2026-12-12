import Foundation

/// One visit or trip, flattened for the insights maths.
struct InsightItem: Sendable {
    var isVisit: Bool
    var mode: TransportMode
    var start: Date
    var end: Date
    var distance: Double
    var placeKey: String?
    var placeName: String?
    /// When this place was first visited ever, to count new places.
    var placeFirstSeen: Date?
    var verticalDrop: Double = 0
}

struct ModeTotal: Equatable, Identifiable, Sendable {
    var mode: TransportMode
    var distance: Double
    var duration: TimeInterval
    var id: String { mode.rawValue }
}

struct PlaceTotal: Equatable, Identifiable, Sendable {
    var key: String
    var name: String
    var duration: TimeInterval
    var visits: Int
    var id: String { key }
}

struct DayTotal: Equatable, Identifiable, Sendable {
    var day: Date
    var distance: Double
    var id: Date { day }
}

struct TripHighlight: Equatable, Sendable {
    var mode: TransportMode
    var distance: Double
    var start: Date
}

struct PeriodInsights: Equatable, Sendable {
    var totalDistance: Double = 0
    var movingTime: TimeInterval = 0
    var distanceByMode: [ModeTotal] = []
    var topPlaces: [PlaceTotal] = []
    var visitCount = 0
    var tripCount = 0
    var placeCount = 0
    var newPlaces = 0
    var activeDays = 0
    var skiDays = 0
    var skiRuns = 0
    var skiVertical: Double = 0
    var longestTrip: TripHighlight?
    var busiestDay: DayTotal?
    var dailyDistance: [DayTotal] = []
}

/// Month and year summaries ("Wrapped"). Pure, so it is tested on Linux.
enum InsightsCalculator {
    static func compute(_ items: [InsightItem], in interval: DateInterval, calendar: Calendar) -> PeriodInsights {
        var out = PeriodInsights()
        var byMode: [TransportMode: (Double, TimeInterval)] = [:]
        var byPlace: [String: PlaceTotal] = [:]
        var byDay: [Date: Double] = [:]
        var skiDays = Set<Date>()
        var activeDays = Set<Date>()

        for item in items {
            let start = max(item.start, interval.start), end = min(item.end, interval.end)
            guard end > start else { continue }
            let full = item.end.timeIntervalSince(item.start)
            let share = full > 0 ? end.timeIntervalSince(start) / full : 1
            let day = calendar.startOfDay(for: start)
            if item.isVisit {
                out.visitCount += 1
                let key = item.placeKey ?? item.placeName ?? "unnamed"
                var p = byPlace[key] ?? PlaceTotal(key: key, name: item.placeName ?? "Unnamed place", duration: 0, visits: 0)
                p.duration += end.timeIntervalSince(start)
                p.visits += 1
                byPlace[key] = p
            } else {
                out.tripCount += 1
                let d = item.distance * share
                out.totalDistance += d
                out.movingTime += end.timeIntervalSince(start)
                var m = byMode[item.mode] ?? (0, 0)
                m.0 += d
                m.1 += end.timeIntervalSince(start)
                byMode[item.mode] = m
                byDay[day, default: 0] += d
                activeDays.insert(day)
                if item.mode == .skiing {
                    out.skiRuns += 1
                    out.skiVertical += item.verticalDrop
                    skiDays.insert(day)
                }
                if out.longestTrip == nil || item.distance > out.longestTrip!.distance {
                    out.longestTrip = TripHighlight(mode: item.mode, distance: item.distance, start: item.start)
                }
            }
        }
        // New places: those whose first visit ever falls inside this period.
        var seenNew = Set<String>()
        for item in items where item.isVisit {
            if let first = item.placeFirstSeen, interval.contains(first), let key = item.placeKey {
                seenNew.insert(key)
            }
        }
        out.newPlaces = seenNew.count
        out.placeCount = byPlace.count
        out.distanceByMode = byMode.map { ModeTotal(mode: $0.key, distance: $0.value.0, duration: $0.value.1) }
            .sorted { $0.distance > $1.distance }
        out.topPlaces = byPlace.values.sorted { $0.duration > $1.duration }.prefix(5).map { $0 }
        out.activeDays = activeDays.count
        out.skiDays = skiDays.count

        var days: [DayTotal] = []
        var cursor = calendar.startOfDay(for: interval.start)
        while cursor < interval.end {
            days.append(DayTotal(day: cursor, distance: byDay[cursor] ?? 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        out.dailyDistance = days
        out.busiestDay = days.max { $0.distance < $1.distance }.flatMap { $0.distance > 0 ? $0 : nil }
        return out
    }

    static func month(containing date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 30 * 86_400)
    }

    static func year(containing date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .year, for: date) ?? DateInterval(start: date, duration: 365 * 86_400)
    }
}
