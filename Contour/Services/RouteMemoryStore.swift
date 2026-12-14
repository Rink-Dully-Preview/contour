import Foundation
import SwiftData

/// The stored side of `RouteMemory`: learned routes in SwiftData, and a snapshot the pure classifier can use.
@MainActor
final class RouteMemoryStore {
    private let context: ModelContext
    private var snapshot: RouteMemory?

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

    /// Remembers the mode the person picked for a trip. Returns the entry as it was before (nil when new) and
    /// the id of the entry that now holds it, so the change can be undone.
    @discardableResult
    func learn(from item: TimelineItem, mode: TransportMode, label: String? = nil)
        -> (previous: RouteMemoryEntry?, id: UUID)? {
        var path = item.sortedSamples.map(\.point)
        if let lead = item.leadIn { path.insert(lead, at: 0) }
        if item.samples.isEmpty, let out = item.leadOut { path.append(out) }
        let stored = all()
        let entries = stored.map(\.entry)
        // "Seijo → Shinjuku": the places at either end, when they have names.
        let (before, after) = context.neighbours(of: item)
        let ends = [before, after].map { $0?.isVisit == true ? $0?.place?.name : nil }
        let named = ends.compactMap { $0 }.count == 2 ? "\(ends[0]!) → \(ends[1]!)" : nil
        guard let result = RouteMemory.learn(entries, path: path, mode: mode, duration: item.duration, now: Date(),
                                             label: label ?? named) else { return nil }
        let previous = entries.first { $0.id == result.entry.id }
        if let row = stored.first(where: { $0.id == result.entry.id }) {
            row.update(from: result.entry)
        } else {
            context.insert(LearnedRoute(entry: result.entry))
        }
        snapshot = nil
        try? context.save()
        return (previous, result.entry.id)
    }

    /// Puts an entry back as it was (or removes it when it was new).
    func restore(id: UUID, to previous: RouteMemoryEntry?) {
        guard let row = all().first(where: { $0.id == id }) else { return }
        if let previous { row.update(from: previous) } else { context.delete(row) }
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
