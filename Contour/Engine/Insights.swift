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
    var maxSpeed: Double = 0
    var lifetimePlaceVisits: Int? = nil
    var hasPlaceHistory = true
}

struct ModeTotal: Equatable, Identifiable, Sendable {
    var mode: TransportMode
    var distance: Double
    var duration: TimeInterval
    var maxSpeed: Double = 0
    var distanceShare: Double = 0
    var timeShare: Double = 0
    var averageSpeed: Double { duration > 0 ? distance / duration : 0 }
    var id: String { mode.rawValue }
}

struct PlaceTotal: Equatable, Identifiable, Sendable {
    var key: String
    var name: String
    var duration: TimeInterval
    var visits: Int
    var isNew = false
    var isFirstVisit = false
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
    var placesByVisits: [PlaceTotal] = []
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
    var dailyDistanceByMode: [TransportMode: [Date: Double]] = [:]
    var activeDates: Set<Date> = []
    var hours: [HourActivity] = HourActivity.empty
}

/// Month and year summaries ("Wrapped"). Pure, so it is tested on Linux.
enum InsightsCalculator {
    static func compute(_ items: [InsightItem], in interval: DateInterval, calendar: Calendar) -> PeriodInsights {
        var out = PeriodInsights()
        var byMode: [TransportMode: ModeTotal] = [:]
        var byPlace: [String: PlaceTotal] = [:]
        var lifetimeVisits: [String: Int] = [:]
        var firstVisits: [String: Date] = [:]
        var byDay: [Date: Double] = [:]
        var dayBounds: [Date: DateInterval] = [:]
        var skiDays = Set<Date>()

        for item in items where item.isVisit {
            let key = placeKey(for: item)
            lifetimeVisits[key, default: 0] += 1
            let first = item.placeFirstSeen ?? item.start
            firstVisits[key] = min(firstVisits[key] ?? first, first)
        }

        for item in items {
            let start = max(item.start, interval.start)
            let end = min(item.end, interval.end)
            guard end > start else { continue }
            let duration = end.timeIntervalSince(start)
            let fullDuration = item.end.timeIntervalSince(item.start)
            if item.isVisit {
                out.visitCount += 1
                let key = placeKey(for: item)
                var place = byPlace[key] ?? PlaceTotal(key: key, name: item.placeName ?? "Unnamed place",
                                                      duration: 0, visits: 0)
                place.duration += duration
                place.visits += 1
                if item.hasPlaceHistory, let first = firstVisits[key] {
                    place.isNew = first >= interval.start && first < interval.end
                }
                place.isFirstVisit = place.isNew && max(item.lifetimePlaceVisits ?? 0, lifetimeVisits[key] ?? 0) == 1
                byPlace[key] = place
                continue
            }

            out.tripCount += 1
            let distance = item.distance * duration / fullDuration
            out.totalDistance += distance
            out.movingTime += duration
            var mode = byMode[item.mode] ?? ModeTotal(mode: item.mode, distance: 0, duration: 0)
            mode.distance += distance
            mode.duration += duration
            mode.maxSpeed = max(mode.maxSpeed, item.maxSpeed)
            byMode[item.mode] = mode
            if item.mode == .skiing {
                out.skiRuns += 1
                out.skiVertical += item.verticalDrop
            }
            if item.distance > (out.longestTrip?.distance ?? -1) {
                out.longestTrip = TripHighlight(mode: item.mode, distance: item.distance, start: item.start)
            }

            // Split overnight trips at local midnight. The day chart uses the same proration as period totals.
            var cursor = start
            while cursor < end, let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
                let segmentEnd = min(end, day.end)
                let segmentDistance = item.distance * segmentEnd.timeIntervalSince(cursor) / fullDuration
                byDay[day.start, default: 0] += segmentDistance
                out.dailyDistanceByMode[item.mode, default: [:]][day.start, default: 0] += segmentDistance
                let bounds = dayBounds[day.start]
                dayBounds[day.start] = DateInterval(start: min(bounds?.start ?? cursor, cursor),
                                                   end: max(bounds?.end ?? segmentEnd, segmentEnd))
                if item.mode == .skiing { skiDays.insert(day.start) }
                cursor = segmentEnd
            }
        }

        for (day, bounds) in dayBounds {
            out.hours[calendar.component(.hour, from: bounds.start)].starts += 1
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day)
            let lastInstant = bounds.end == nextDay ? bounds.end.addingTimeInterval(-0.001) : bounds.end
            out.hours[calendar.component(.hour, from: lastInstant)].ends += 1
        }
        out.newPlaces = byPlace.values.filter(\.isNew).count
        out.placeCount = byPlace.count
        out.distanceByMode = byMode.values.map { mode in
            var mode = mode
            mode.distanceShare = out.totalDistance > 0 ? mode.distance / out.totalDistance : 0
            mode.timeShare = out.movingTime > 0 ? mode.duration / out.movingTime : 0
            return mode
        }
        .sorted {
            if $0.distance != $1.distance { return $0.distance > $1.distance }
            return $0.mode.rawValue < $1.mode.rawValue
        }
        out.topPlaces = Array(byPlace.values.sorted {
            if $0.duration != $1.duration { return $0.duration > $1.duration }
            if $0.visits != $1.visits { return $0.visits > $1.visits }
            return $0.key < $1.key
        }.prefix(5))
        out.placesByVisits = Array(byPlace.values.sorted {
            if $0.visits != $1.visits { return $0.visits > $1.visits }
            if $0.duration != $1.duration { return $0.duration > $1.duration }
            return $0.key < $1.key
        }.prefix(5))
        out.activeDates = Set(dayBounds.keys)
        out.activeDays = out.activeDates.count
        out.skiDays = skiDays.count
        out.dailyDistance = InsightAggregates.days(in: interval, calendar: calendar)
            .map { DayTotal(day: $0, distance: byDay[$0, default: 0]) }
        out.busiestDay = out.dailyDistance.max { $0.distance < $1.distance }.flatMap { $0.distance > 0 ? $0 : nil }
        return out
    }

    private static func placeKey(for item: InsightItem) -> String {
        item.placeKey ?? item.placeName ?? "unnamed"
    }

    static func month(containing date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .month, for: date) ?? DateInterval(start: date, duration: 30 * 86_400)
    }

    static func year(containing date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .year, for: date) ?? DateInterval(start: date, duration: 365 * 86_400)
    }
}
