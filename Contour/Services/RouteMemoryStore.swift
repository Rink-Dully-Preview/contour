import Foundation
import SwiftData

/// The stored side of `RouteMemory`: learned routes in SwiftData, and a snapshot the pure classifier can use.
@MainActor
final class RouteMemoryStore {
    private let context: ModelContext
    private var snapshot: RouteMemory? {
        didSet { if snapshot == nil { revision += 1 } }
    }
    /// Goes up whenever the remembered routes change, so a classifier context built from them knows to renew.
    private(set) var revision = 0

    init(context: ModelContext) {
        self.context = context
    }

    func all() -> [LearnedRoute] {
        (try? context.fetch(FetchDescriptor<LearnedRoute>(sortBy: [SortDescriptor(\.lastUsed, order: .reverse)]))) ?? []
    }

    /// The memory for the classifier, rebuilt only after a change.
    func memory() -> RouteMemory {
        if let snapshot { return snapshot }
        let m = RouteMemory(entries: all().map(\.entry))
        snapshot = m
        return m
    }

    /// Remembers the mode the person picked for a trip (the same leg with another mode counts one hit less).
    /// Returns the remembered routes as they were before, so the change can be undone.
    @discardableResult
    func learn(from item: TimelineItem, mode: TransportMode, label: String? = nil) -> [RouteMemoryEntry]? {
        var path = item.sortedSamples.map(\.point)
        if let lead = item.leadIn { path.insert(lead, at: 0) }
        if let out = item.leadOut { path.append(out) }
        let before = all().map(\.entry)
        // "Shibuya → Shinjuku": the places at either end, when they have names.
        let (previous, next) = context.neighbours(of: item)
        let ends = [previous, next].map { $0?.isVisit == true ? $0?.place?.name : nil }
        let named = ends.compactMap { $0 }.count == 2 ? "\(ends[0]!) → \(ends[1]!)" : nil
        guard let result = RouteMemory.learn(before, path: path, mode: mode, duration: item.duration, now: Date(),
                                             label: label ?? named) else { return nil }
        sync(to: result.entries)
        return before
    }

    /// Puts the remembered routes back as they were.
    func restore(_ entries: [RouteMemoryEntry]) {
        sync(to: entries)
    }

    private func sync(to entries: [RouteMemoryEntry]) {
        let stored = all()
        var wanted: [UUID: RouteMemoryEntry] = [:]
        for e in entries { wanted[e.id] = e }
        for row in stored {
            if let e = wanted[row.id] { row.update(from: e) } else { context.delete(row) }
        }
        let have = Set(stored.map(\.id))
        for e in entries where !have.contains(e.id) { context.insert(LearnedRoute(entry: e)) }
        snapshot = nil
        try? context.save()
    }

    func forget(_ route: LearnedRoute) {
        context.delete(route)
        snapshot = nil
        try? context.save()
    }

    func forgetAll() {
        for r in all() { context.delete(r) }
        snapshot = nil
        try? context.save()
    }
}
