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
