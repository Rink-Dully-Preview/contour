import Foundation

struct ExploreRegion: Codable, Equatable, Sendable {
    var administrativeArea: String?
    var countryCode: String?
}

struct ExploreDistrict: Identifiable, Sendable {
    let name: String
    let exploredArea: Double
    let totalArea: Double?
    let isApproximate: Bool
    let representativeCell: UInt64
    var records: ExploreRecords

    var id: String { name }
    var fraction: Double? { totalArea.map { min(1, exploredArea / $0) } }
}

struct ExploreRecords: Equatable, Sendable {
    var itemCount = 0
    var latestDate: Date?

    mutating func add(date: Date) {
        itemCount += 1
        latestDate = max(latestDate ?? date, date)
    }
}

struct HeatmapCell: Equatable, Identifiable, Sendable {
    let key: UInt64
    let zoom: Int
    let records: ExploreRecords
    var id: UInt64 { key }

    var level: Int {
        switch records.itemCount {
        case 0...1: return 0
        case 2...4: return 1
        case 5...9: return 2
        default: return 3
        }
    }
}

struct HeatmapIndex: Sendable {
    static let zooms = [19, 16, 13, 10, 7, 4]
    var levels: [Int: [UInt64: ExploreRecords]] = [:]

    func visible(in bounds: GeoBounds) -> [HeatmapCell] {
        let span = bounds.maxLongitude - bounds.minLongitude
        let west = wrapped(bounds.minLongitude)
        let east = wrapped(bounds.maxLongitude)
        let wraps = span < 360 && west > east
        let zoom = Self.zooms.first { Double(1 << $0) * max(span, 0) / 360 <= 36
            && abs(FogGrid.tile(for: GeoPoint(bounds.maxLatitude, west), zoom: $0).y
                   - FogGrid.tile(for: GeoPoint(bounds.minLatitude, west), zoom: $0).y) <= 36 } ?? 4
        let nw = FogGrid.tile(for: GeoPoint(bounds.maxLatitude, span >= 360 ? -180 : west), zoom: zoom)
        let se = FogGrid.tile(for: GeoPoint(bounds.minLatitude, span >= 360 ? 180 : east), zoom: zoom)
        let maxTile = (1 << zoom) - 1
        let columns = wraps ? [nw.x...maxTile, 0...se.x] : [nw.x...max(nw.x, se.x)]
        guard let records = levels[zoom], nw.y <= se.y else { return [] }
        var visible: [HeatmapCell] = []
        for column in columns {
            for y in nw.y...se.y {
                for x in column {
                    let key = FogGrid.key(x: x, y: y)
                    if let record = records[key] { visible.append(HeatmapCell(key: key, zoom: zoom, records: record)) }
                }
            }
        }
        return visible
    }

    private func wrapped(_ longitude: Double) -> Double {
        if (-180...180).contains(longitude) { return longitude }
        return ((longitude + 180).truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360) - 180
    }
}

struct ExploreTrack: Sendable {
    let start: Date
    let end: Date
    let isVisit: Bool
    let mode: TransportMode
    let distance: Double
    let anchors: [GeoPoint]
    let samples: [GeoSample]
}

enum ExploreBadge: String, CaseIterable, Identifiable, Sendable {
    case firstCell, firstWard, tenSquareKilometers, newRegion, hundredDays, newCountry

    var id: String { rawValue }
}

enum ExploreFact: Equatable, Sendable {
    case yamanoteLoops(Double)
    case tokyoFogged(Double)
    case furthestFromHome(meters: Double, cell: UInt64)
    case clearedCells(Int)
    case longestStreak(Int)
}

struct ExploreDay: Identifiable, Sendable {
    let date: Date
    let count: Int
    var id: Date { date }
}

struct ExploreReport: Sendable {
    var area = 0.0
    var cellCount = 0
    var undatedCells = 0
    var tokyoFraction: Double?
    var districts: [ExploreDistrict] = []
    var newCellsThisWeek = 0
    var dailyCells: [ExploreDay] = []
    var badges: Set<ExploreBadge> = []
    var fact: ExploreFact?
    var recentCells: [UInt64] = []
}

struct ExploreTimeline: Sendable {
    var heatmap = HeatmapIndex()
    var districtRecords: [String: ExploreRecords] = [:]
    var activeDates = Set<Date>()
    var walkingDistance = 0.0
}

enum ExploreStats {
    static let localityZoom = 16
    static let tokyoWards = Set(RegionAreaCatalog.squareKilometers.keys.filter { $0 != "hakuba" })
    static let tokyoArea = tokyoWards.sorted().reduce(0) { $0 + (RegionAreaCatalog.squareKilometers[$1] ?? 0) } * 1_000_000

    /// The first area/country establishes a baseline. A second distinct area/country earns the badge.
    static func badges(cellCount: Int, area: Double, wardFractions: [Double], regionCount: Int,
                       longestStreak: Int, countryCount: Int) -> Set<ExploreBadge> {
        let rules: [(ExploreBadge, Bool)] = [
            (.firstCell, cellCount > 0), (.firstWard, wardFractions.contains { $0 > 0.01 }),
            (.tenSquareKilometers, area >= 10_000_000), (.newRegion, regionCount >= 2),
            (.hundredDays, longestStreak >= 100), (.newCountry, countryCount >= 2)
        ]
        return Set(rules.compactMap { $0.1 ? $0.0 : nil })
    }

    static func fact(_ facts: [ExploreFact], on date: Date, calendar: Calendar) -> ExploreFact? {
        guard !facts.isEmpty else { return nil }
        let reference = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        let day = calendar.startOfDay(for: date)
        let index = calendar.dateComponents([.day], from: reference, to: day).day ?? 0
        return facts[(index % facts.count + facts.count) % facts.count]
    }

    static func timeline<S: Sequence>(_ tracks: S, localities: [UInt64: String], calendar: Calendar) -> ExploreTimeline
    where S.Element == ExploreTrack {
        var timeline = ExploreTimeline()
        for track in tracks {
            if Task.isCancelled { break }
            if !track.isVisit {
                if track.mode == .walking { timeline.walkingDistance += track.distance }
                guard track.end > track.start else { continue }
                var day = calendar.startOfDay(for: track.start)
                while day < track.end {
                    timeline.activeDates.insert(day)
                    guard let next = calendar.date(byAdding: .day, value: 1, to: day), next > day else { break }
                    day = next
                }
            }

            var cells: [UInt64: Date] = [:]
            if !track.isVisit && track.mode != .airplane {
                FogGrid.trace(along: track.samples) { point, date in
                    let key = FogGrid.key(for: point)
                    cells[key] = max(cells[key] ?? date, date)
                }
            }
            if cells.isEmpty {
                for point in track.anchors { cells[FogGrid.key(for: point)] = track.start }
            }
            var districts: [String: Date] = [:]
            for (key, date) in cells {
                if let district = localities[FogGrid.parent(of: key, at: localityZoom)] {
                    districts[district] = max(districts[district] ?? date, date)
                }
            }
            for (district, date) in districts { timeline.districtRecords[district, default: ExploreRecords()].add(date: date) }
            for zoom in HeatmapIndex.zooms {
                var parents: [UInt64: Date] = [:]
                for (key, date) in cells {
                    let parent = FogGrid.parent(of: key, at: zoom)
                    parents[parent] = max(parents[parent] ?? date, date)
                }
                for (key, date) in parents { timeline.heatmap.levels[zoom, default: [:]][key, default: ExploreRecords()].add(date: date) }
            }
        }
        return timeline
    }

    static func report(cells: Set<UInt64>, firstSeen: [UInt64: Date], localities: [UInt64: String],
                       estimates: [String: Double], regions: [UInt64: ExploreRegion], timeline: ExploreTimeline,
                       home: GeoPoint?, now: Date, calendar: Calendar) -> ExploreReport {
        var report = ExploreReport()
        report.cellCount = cells.count
        report.undatedCells = cells.count - firstSeen.count
        var areaByName: [String: Double] = [:]
        var representatives: [String: UInt64] = [:]
        var furthest: (distance: Double, key: UInt64)?
        var visitedParents = Set<UInt64>()
        var tokyoAreaCleared = 0.0
        for key in cells {
            let c = FogGrid.coordinates(of: key)
            let area = FogGrid.area(x: c.x, y: c.y)
            report.area += area
            let parent = FogGrid.parent(of: key, at: localityZoom)
            visitedParents.insert(parent)
            if let name = localities[parent] {
                areaByName[name, default: 0] += area
                if tokyoWards.contains(RegionAreaCatalog.normalize(name)) { tokyoAreaCleared += area }
                let current = representatives[name]
                let count = timeline.heatmap.levels[19]?[key]?.itemCount ?? 0
                let currentCount = current.flatMap { timeline.heatmap.levels[19]?[$0]?.itemCount } ?? 0
                if count > currentCount || (count == currentCount && key < (current ?? .max)) {
                    representatives[name] = key
                }
            }
            if let home {
                let distance = Geo.distance(home, FogGrid.center(of: key))
                if distance > (furthest?.distance ?? -1)
                    || (distance == furthest?.distance && key < (furthest?.key ?? .max)) {
                    furthest = (distance, key)
                }
            }
        }

        report.districts = areaByName.compactMap { name, area in
            guard let cell = representatives[name] else { return nil }
            let known = RegionAreaCatalog.area(for: name)
            return ExploreDistrict(name: name, exploredArea: area, totalArea: known ?? estimates[name],
                                   isApproximate: known == nil, representativeCell: cell,
                                   records: timeline.districtRecords[name] ?? ExploreRecords())
        }
        .sorted {
            let lhs = $0.fraction ?? 0
            let rhs = $1.fraction ?? 0
            if lhs != rhs { return lhs > rhs }
            if $0.exploredArea != $1.exploredArea { return $0.exploredArea > $1.exploredArea }
            return $0.name < $1.name
        }
        if tokyoAreaCleared > 0 { report.tokyoFraction = min(1, tokyoAreaCleared / tokyoArea) }

        let recent = discoveries(firstSeen, now: now, calendar: calendar)
        report.dailyCells = recent.days
        report.newCellsThisWeek = recent.thisWeek
        report.recentCells = recent.cells
        let knownRegions = visitedParents.compactMap { parent -> ExploreRegion? in
            if let region = regions[parent] { return region }
            guard let name = localities[parent] else { return nil }
            let locality = RegionAreaCatalog.normalize(name)
            if tokyoWards.contains(locality) { return ExploreRegion(administrativeArea: "Tokyo", countryCode: "JP") }
            if locality == "hakuba" { return ExploreRegion(administrativeArea: "Nagano", countryCode: "JP") }
            return nil
        }
        let countries = Set(knownRegions.compactMap(\.countryCode))
        let administrativeAreas = Set(knownRegions.compactMap { region in
            region.administrativeArea.map { (region.countryCode ?? "") + "|" + normalizedRegion($0) }
        })
        let longest = InsightAggregates.streaks(timeline.activeDates, asOf: now, calendar: calendar).longest
        var knownWardAreas: [String: Double] = [:]
        for district in report.districts {
            let ward = RegionAreaCatalog.normalize(district.name)
            if tokyoWards.contains(ward) { knownWardAreas[ward, default: 0] += district.exploredArea }
        }
        let wardFractions = knownWardAreas.compactMap { name, area in RegionAreaCatalog.area(for: name).map { area / $0 } }
        report.badges = badges(cellCount: cells.count, area: report.area, wardFractions: wardFractions,
                               regionCount: administrativeAreas.count, longestStreak: longest, countryCount: countries.count)
        var facts: [ExploreFact] = []
        if timeline.walkingDistance > 0 { facts.append(.yamanoteLoops(timeline.walkingDistance / 34_500)) }
        if let fraction = report.tokyoFraction { facts.append(.tokyoFogged(1 - fraction)) }
        if let furthest { facts.append(.furthestFromHome(meters: furthest.distance, cell: furthest.key)) }
        if !cells.isEmpty { facts.append(.clearedCells(cells.count)) }
        if longest > 0 { facts.append(.longestStreak(longest)) }
        report.fact = fact(facts, on: now, calendar: calendar)
        return report
    }

    private static func discoveries(_ firstSeen: [UInt64: Date], now: Date, calendar: Calendar)
    -> (days: [ExploreDay], thisWeek: Int, cells: [UInt64]) {
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let monthStart = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        var byDay: [Date: Int] = [:]
        var thisWeek = 0
        var recent: [(UInt64, Date)] = []
        for (key, date) in firstSeen where date >= monthStart && date <= now {
            byDay[calendar.startOfDay(for: date), default: 0] += 1
            if date >= weekStart { thisWeek += 1 }
            recent.append((key, date))
        }
        let days = InsightAggregates.days(in: DateInterval(start: monthStart, end: tomorrow), calendar: calendar)
        return (days.map { ExploreDay(date: $0, count: byDay[$0, default: 0]) }, thisWeek,
                recent.sorted {
                    if $0.1 != $1.1 { return $0.1 > $1.1 }
                    return $0.0 < $1.0
                }.prefix(6).map(\.0))
    }

    private static func normalizedRegion(_ name: String) -> String {
        switch name {
        case "東京都": return "tokyo"
        case "長野県": return "nagano"
        default:
            return name.lowercased().replacingOccurrences(of: " prefecture", with: "")
                .replacingOccurrences(of: " metropolis", with: "")
        }
    }
}
