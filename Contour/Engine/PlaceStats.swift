import Foundation

/// One visit to a place as plain values, copied out of SwiftData once when the place screen opens.
struct PlaceVisit: Equatable, Sendable {
    var start: Date
    var end: Date
    var steps: Int?
    var activeEnergy: Double?

    init(start: Date, end: Date, steps: Int? = nil, activeEnergy: Double? = nil) {
        self.start = start
        self.end = end
        self.steps = steps
        self.activeEnergy = activeEnergy
    }

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// Visits that began in one calendar month.
struct PlaceMonth: Equatable, Identifiable, Sendable {
    /// The first instant of the month in the calendar used.
    var month: Date
    var count: Int
    var duration: TimeInterval
    var id: Date { month }
}

/// Visit statistics for the place screen (issue #8).
struct PlaceStats: Equatable, Sendable {
    var visitCount = 0
    var totalDuration: TimeInterval = 0
    var averageDuration: TimeInterval = 0
    var firstVisit: Date?
    var lastVisit: Date?
    var longestVisit: PlaceVisit?
    /// The last `months` calendar months, oldest first, ending with the month containing `now`. Months
    /// without a visit are present with a count of zero, so a chart has a steady axis.
    var monthly: [PlaceMonth] = []
    /// The hour of day (0–23) visits most often start in; nil below three visits.
    var typicalArrivalHour: Int?
    /// Sums over the visits that have the number; nil when no visit has it.
    var steps: Int?
    var activeEnergy: Double?

    static let empty = PlaceStats()

    /// A visit counts in the month (and hour) it starts in; a visit across midnight is still one visit with its
    /// whole duration.
    static func compute(_ visits: [PlaceVisit], now: Date, calendar: Calendar, months: Int = 12) -> PlaceStats {
        var s = PlaceStats()
        s.monthly = monthSkeleton(now: now, calendar: calendar, months: months)
        guard !visits.isEmpty else { return s }
        s.visitCount = visits.count
        s.totalDuration = visits.reduce(0) { $0 + $1.duration }
        s.averageDuration = s.totalDuration / Double(visits.count)
        s.firstVisit = visits.map(\.start).min()
        s.lastVisit = visits.map(\.end).max()
        s.longestVisit = visits.max { a, b in
            a.duration != b.duration ? a.duration < b.duration : a.start > b.start // ties: the earlier one
        }

        var index: [Date: Int] = [:]
        for (i, m) in s.monthly.enumerated() { index[m.month] = i }
        var hours = [Int](repeating: 0, count: 24)
        for v in visits {
            if let m = calendar.dateInterval(of: .month, for: v.start)?.start, let i = index[m] {
                s.monthly[i].count += 1
                s.monthly[i].duration += v.duration
            }
            hours[calendar.component(.hour, from: v.start)] += 1
        }
        if visits.count >= 3, let best = hours.max(), best > 0 {
            s.typicalArrivalHour = hours.firstIndex(of: best)
        }

        let withSteps = visits.compactMap(\.steps)
        if !withSteps.isEmpty { s.steps = withSteps.reduce(0, +) }
        let withEnergy = visits.compactMap(\.activeEnergy)
        if !withEnergy.isEmpty { s.activeEnergy = withEnergy.reduce(0, +) }
        return s
    }

    static func monthSkeleton(now: Date, calendar: Calendar, months: Int) -> [PlaceMonth] {
        guard months > 0, let current = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        return (0..<months).reversed().compactMap { back in
            calendar.date(byAdding: .month, value: -back, to: current).map { PlaceMonth(month: $0, count: 0, duration: 0) }
        }
    }
}

/// Places that are really one place: the same folded name (`PlaceNames.key`) and within reach of each other.
enum PlaceGrouping {
    struct Entry: Equatable, Sendable {
        var name: String
        var center: GeoPoint
    }

    /// Groups of indices into `entries`, in the order of each group's first member; members keep input order.
    /// Within one name key, places are linked when any two are within `reach` metres (single linkage), so a
    /// chain of drifting pins stays one place.
    static func groups(_ entries: [Entry], reach: Double = 150) -> [[Int]] {
        var parent = Array(entries.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        var byKey: [String: [Int]] = [:]
        for (i, e) in entries.enumerated() { byKey[PlaceNames.key(e.name), default: []].append(i) }
        for members in byKey.values where members.count > 1 {
            for a in 0..<members.count {
                for b in (a + 1)..<members.count {
                    let i = members[a], j = members[b]
                    guard Geo.distance(entries[i].center, entries[j].center) <= reach else { continue }
                    let ri = root(i), rj = root(j)
                    if ri != rj { parent[max(ri, rj)] = min(ri, rj) }
                }
            }
        }
        var order: [Int] = []
        var members: [Int: [Int]] = [:]
        for i in entries.indices {
            let r = root(i)
            if members[r] == nil { order.append(r) }
            members[r, default: []].append(i)
        }
        return order.map { members[$0] ?? [] }
    }
}

/// What a merged place becomes, from the values of the places it absorbs.
enum PlaceMerge {
    struct Source: Equatable, Sendable {
        var name: String
        var center: GeoPoint
        var radius: Double
        var isUserNamed: Bool
        var visitCount: Int
        var totalDuration: TimeInterval
        var firstVisit: Date?
        var lastVisit: Date?
        var photoIDs: [String]
        var aliases: [String]
    }

    struct Result: Equatable, Sendable {
        /// Index into the sources of the place that survives (user-named first, then the busiest, then first).
        var keep: Int
        var name: String
        var center: GeoPoint
        var radius: Double
        var isUserNamed: Bool
        var visitCount: Int
        var totalDuration: TimeInterval
        var firstVisit: Date?
        var lastVisit: Date?
        var photoIDs: [String]
        var aliases: [String]
    }

    static func combine(_ sources: [Source]) -> Result? {
        guard !sources.isEmpty else { return nil }
        let keep = sources.indices.max { a, b in
            let x = sources[a], y = sources[b]
            if x.isUserNamed != y.isUserNamed { return !x.isUserNamed }
            if x.visitCount != y.visitCount { return x.visitCount < y.visitCount }
            return a > b
        } ?? 0
        let userNamed = sources.filter(\.isUserNamed).map(\.name)
        let name = PlaceNames.preferred(userNamed.isEmpty ? sources.map(\.name) : userNamed) ?? sources[keep].name

        // Centre weighted by visits (each place counts at least once), so the merged cluster sits where the
        // person actually goes.
        var lat = 0.0, lon = 0.0, weight = 0.0
        for s in sources {
            let w = Double(max(1, s.visitCount))
            lat += s.center.latitude * w
            lon += s.center.longitude * w
            weight += w
        }
        let center = GeoPoint(latitude: lat / weight, longitude: lon / weight)

        var photos: [String] = []
        var seenPhotos = Set<String>()
        for s in sources { for id in s.photoIDs where seenPhotos.insert(id).inserted { photos.append(id) } }

        var aliases: [String] = []
        var seenAliases: Set<String> = [PlaceNames.clean(name)]
        for s in sources {
            for alias in [s.name] + s.aliases {
                let clean = PlaceNames.clean(alias)
                if !clean.isEmpty, seenAliases.insert(clean).inserted { aliases.append(clean) }
            }
        }

        // A chain can extend well beyond the largest individual radius.
        let extent = sources.map { Geo.distance(center, $0.center) }.max() ?? 0
        let radius = max(extent, sources.map(\.radius).max() ?? 50)
        return Result(keep: keep, name: name, center: center,
                      radius: radius,
                      isUserNamed: sources.contains(where: \.isUserNamed),
                      visitCount: sources.reduce(0) { $0 + $1.visitCount },
                      totalDuration: sources.reduce(0) { $0 + $1.totalDuration },
                      firstVisit: sources.compactMap(\.firstVisit).min(),
                      lastVisit: sources.compactMap(\.lastVisit).max(),
                      photoIDs: photos, aliases: aliases)
    }
}

/// The photos of a place: the union of its visits' photo identifiers.
enum PlacePhotos {
    /// De-duplicated identifiers, newest first by `dates` (capture time); an identifier without a date sorts as
    /// `fallback` gives it (the start of its visit), then by first appearance.
    static func union(_ perVisit: [[String]], dates: [String: Date], fallback: [String: Date] = [:]) -> [String] {
        var order: [String: Int] = [:]
        var ids: [String] = []
        for list in perVisit {
            for id in list where order[id] == nil {
                order[id] = ids.count
                ids.append(id)
            }
        }
        let distantPast = Date.distantPast
        return ids.sorted { a, b in
            let da = dates[a] ?? fallback[a] ?? distantPast, db = dates[b] ?? fallback[b] ?? distantPast
            if da != db { return da > db }
            return (order[a] ?? 0) < (order[b] ?? 0)
        }
    }

    /// A visit needs a (new) look in the library when it was never searched, or was searched before it ended
    /// (it was still going on, so later photos could be missing).
    static func visitNeedsFetch(end: Date, fetchedAt: Date?) -> Bool {
        guard let fetchedAt else { return true }
        return fetchedAt < end
    }
}
