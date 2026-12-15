import Foundation
import SwiftData

/// The SwiftData store. Everything lives on the device; there is no CloudKit and no server.
enum ContourStore {
    static let schema = Schema([TimelineItem.self, LocationSample.self, Place.self, LearnedRoute.self])

    static func makeContainer(inMemory: Bool) throws -> ModelContainer {
        let config = ModelConfiguration("Contour", schema: schema, isStoredInMemoryOnly: inMemory,
                                        cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }
}

extension ModelContext {
    /// Items overlapping [start, end), oldest first.
    func items(from start: Date, to end: Date) -> [TimelineItem] {
        let descriptor = FetchDescriptor<TimelineItem>(
            predicate: #Predicate { $0.endDate > start && $0.startDate < end },
            sortBy: [SortDescriptor(\.startDate)])
        return (try? fetch(descriptor)) ?? []
    }

    func samples(from start: Date, to end: Date) -> [LocationSample] {
        let descriptor = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp >= start && $0.timestamp <= end },
            sortBy: [SortDescriptor(\.timestamp)])
        return (try? fetch(descriptor)) ?? []
    }

    func sampleCount(from start: Date, to end: Date) -> Int {
        let descriptor = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp >= start && $0.timestamp <= end })
        return (try? fetchCount(descriptor)) ?? 0
    }

    /// The stored fix closest in time to `date`, before or after it.
    func nearestSample(to date: Date) -> LocationSample? {
        var before = FetchDescriptor<LocationSample>(predicate: #Predicate { $0.timestamp <= date },
                                                     sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        before.fetchLimit = 1
        var after = FetchDescriptor<LocationSample>(predicate: #Predicate { $0.timestamp > date },
                                                    sortBy: [SortDescriptor(\.timestamp)])
        after.fetchLimit = 1
        let candidates = [(try? fetch(before))?.first, (try? fetch(after))?.first].compactMap { $0 }
        return candidates.min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
    }

    func lastClosedItem() -> TimelineItem? {
        var descriptor = FetchDescriptor<TimelineItem>(
            predicate: #Predicate { $0.isClosed == true },
            sortBy: [SortDescriptor(\.endDate, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? fetch(descriptor))?.first
    }

    func latestSample() -> LocationSample? {
        var descriptor = FetchDescriptor<LocationSample>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? fetch(descriptor))?.first
    }

    func earliestSample() -> LocationSample? {
        var descriptor = FetchDescriptor<LocationSample>(sortBy: [SortDescriptor(\.timestamp)])
        descriptor.fetchLimit = 1
        return (try? fetch(descriptor))?.first
    }

    func allPlaces() -> [Place] {
        (try? fetch(FetchDescriptor<Place>(sortBy: [SortDescriptor(\.visitCount, order: .reverse)]))) ?? []
    }

    /// Every place that could match a visit at `center`, most visited first like `allPlaces()` (AP-23: the
    /// lookups on the recording path no longer load every place). A place reaches at most its radius plus 60 m,
    /// or 150 m (`PlaceClusterer`), so this takes the places centred within 1 km and any place wider than
    /// 800 m wherever it is centred (a merged footprint).
    func places(near center: GeoPoint) -> [Place] {
        let meters = 1_000.0, wide = 800.0
        let dLat = meters / Geo.metersPerDegreeLatitude
        let dLon = meters / max(1, Geo.metersPerDegreeLongitude(at: center.latitude))
        let minLat = center.latitude - dLat, maxLat = center.latitude + dLat
        let minLon = center.longitude - dLon, maxLon = center.longitude + dLon
        let descriptor = FetchDescriptor<Place>(predicate: #Predicate {
            ($0.latitude > minLat && $0.latitude < maxLat && $0.longitude > minLon && $0.longitude < maxLon)
                || $0.radius > wide
        }, sortBy: [SortDescriptor(\.visitCount, order: .reverse)])
        return (try? fetch(descriptor)) ?? []
    }

    func neighbours(of item: TimelineItem) -> (previous: TimelineItem?, next: TimelineItem?) {
        let start = item.startDate, end = item.endDate, id = item.id
        var before = FetchDescriptor<TimelineItem>(
            predicate: #Predicate { $0.startDate < start && $0.id != id },
            sortBy: [SortDescriptor(\.startDate, order: .reverse)])
        before.fetchLimit = 1
        var after = FetchDescriptor<TimelineItem>(
            predicate: #Predicate { $0.startDate >= end && $0.id != id },
            sortBy: [SortDescriptor(\.startDate)])
        after.fetchLimit = 1
        return ((try? fetch(before))?.first, (try? fetch(after))?.first)
    }
}
