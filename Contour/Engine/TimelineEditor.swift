import Foundation
import SwiftData

/// One mode change, with what it replaced, so the "Changed to Cycle · Undo" toast can put everything back.
struct ModeChange: Equatable, Identifiable {
    let id = UUID()
    let itemID: UUID
    let from: TransportMode
    let to: TransportMode
    let previousDetail: String?
    let previousRouteName: String?
    let wasUserEdited: Bool
    let wasClosed: Bool
    /// The learned route this change taught, and that route as it was before (nil when it was new).
    let routeID: UUID?
    let previousRoute: RouteMemoryEntry?
}

/// Hand edits to the timeline: rename, fix mode, merge, split, delete, rebuild a day.
/// Edited items are marked so the recorder never rewrites them.
@MainActor
struct TimelineEditor {
    let context: ModelContext
    let learner: PlaceLearner
    /// Where mode corrections are remembered (issue #4); nil in previews and tests.
    var routes: RouteMemoryStore? = nil

    /// Sets a trip's mode and remembers it for the same route. Picking the mode it already has confirms it
    /// (the "?" goes and the route is remembered). Returns the change for undo.
    @discardableResult
    func setMode(_ item: TimelineItem, _ mode: TransportMode) -> ModeChange? {
        guard item.isTrip else { return nil }
        let before = (mode: item.mode, detail: item.detail, line: item.routeName, edited: item.isUserEdited,
                      closed: item.isClosed)
        item.mode = mode
        if mode != .lift { item.detail = nil }
        if !mode.isTransit { item.routeName = nil }
        let learned = mode == .unknown ? nil : routes?.learn(from: item, mode: mode)
        markEdited(item)
        save()
        return ModeChange(itemID: item.id, from: before.mode, to: mode, previousDetail: before.detail,
                          previousRouteName: before.line, wasUserEdited: before.edited, wasClosed: before.closed,
                          routeID: learned?.id, previousRoute: learned?.previous)
    }

    /// Reverts a mode change, including what it taught the route memory.
    func undo(_ change: ModeChange, on item: TimelineItem) {
        guard item.id == change.itemID else { return }
        item.mode = change.from
        item.detail = change.previousDetail
        item.routeName = change.previousRouteName
        item.isUserEdited = change.wasUserEdited
        item.isClosed = change.wasClosed
        if let id = change.routeID { routes?.restore(id: id, to: change.previousRoute) }
        save()
    }

    func rename(_ item: TimelineItem, to name: String) {
        if item.isVisit {
            learner.rename(item, to: name)
        } else {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            item.customTitle = trimmed.isEmpty ? nil : trimmed
            markEdited(item)
        }
        save()
    }

    /// Turns a trip into a visit or back (for "I didn't actually go anywhere").
    func convert(_ item: TimelineItem, to kind: SegmentDraft.Kind) {
        guard item.kind != kind else { return }
        item.kind = kind
        if kind == .visit {
            item.mode = .unknown
            learner.attach(item)
        } else {
            if let place = item.place { place.visitCount = max(0, place.visitCount - 1) }
            item.place = nil
            item.mode = .walking
        }
        item.recomputeStats(leadIn: leadIn(for: item))
        markEdited(item)
        save()
    }

    /// `keep` absorbs `other` (its neighbour): time, samples and photos.
    func merge(keep: TimelineItem, absorb other: TimelineItem) {
        keep.startDate = min(keep.startDate, other.startDate)
        keep.endDate = max(keep.endDate, other.endDate)
        for s in other.samples { s.item = keep }
        if keep.isVisit && keep.place == nil { keep.place = other.place }
        if let old = other.place, old.id != keep.place?.id { old.visitCount = max(0, old.visitCount - 1) }
        var seen = Set<String>()
        keep.photoIDs = (keep.photoIDs + other.photoIDs).filter { seen.insert($0).inserted }
        if keep.leadOut != nil && other.startDate >= keep.startDate {
            keep.leadOutLatitude = other.leadOutLatitude
            keep.leadOutLongitude = other.leadOutLongitude
        }
        context.delete(other)
        keep.recomputeStats(leadIn: leadIn(for: keep))
        markEdited(keep)
        save()
    }

    /// Splits at a moment inside the item. Returns the new second half.
    @discardableResult
    func split(_ item: TimelineItem, at date: Date) -> TimelineItem? {
        guard date.timeIntervalSince(item.startDate) > 20, item.endDate.timeIntervalSince(date) > 20 else { return nil }
        let second = TimelineItem(kind: item.kind, mode: item.mode, start: date, end: item.endDate, center: item.center,
                                  radius: item.radius)
        context.insert(second)
        for s in item.samples where s.timestamp >= date { s.item = second }
        item.endDate = date
        second.place = item.place
        second.detail = item.detail
        second.leadOutLatitude = item.leadOutLatitude
        second.leadOutLongitude = item.leadOutLongitude
        item.leadOutLatitude = nil
        item.leadOutLongitude = nil
        item.recomputeStats(leadIn: leadIn(for: item))
        second.recomputeStats(leadIn: item.sortedSamples.last?.point ?? item.center)
        markEdited(item)
        markEdited(second)
        save()
        return second
    }

    /// Deletes the item and its samples; the neighbour before it (or after it) takes over its time.
    func delete(_ item: TimelineItem) {
        let (previous, next) = context.neighbours(of: item)
        for s in item.samples { context.delete(s) }
        if let p = previous, abs(p.endDate.timeIntervalSince(item.startDate)) < 60 {
            p.endDate = item.endDate
        } else if let n = next, abs(n.startDate.timeIntervalSince(item.endDate)) < 60 {
            n.startDate = item.startDate
        }
        if let place = item.place { place.visitCount = max(0, place.visitCount - 1) }
        context.delete(item)
        save()
    }

    /// Re-segments a day from its samples, keeping hand-edited items exactly as they are.
    func rebuild(day: Date, context classifier: ClassifierContext) {
        let start = Calendar.current.startOfDay(for: day)
        let end = start.addingTimeInterval(86_400)
        let items = context.items(from: start, to: end)
        let locked = items.filter(\.isUserEdited).sorted { $0.startDate < $1.startDate }
        // Rebuild the stretches between locked items.
        var bounds: [(Date, Date)] = []
        var cursor = items.first.map { max(start, $0.startDate) } ?? start
        for l in locked {
            if l.startDate > cursor { bounds.append((cursor, l.startDate)) }
            cursor = max(cursor, l.endDate)
        }
        let last = items.last.map { min(end, $0.endDate) } ?? end
        if last > cursor { bounds.append((cursor, last)) }
        for (a, b) in bounds {
            for old in items where !old.isUserEdited && old.startDate >= a && old.endDate <= b {
                for s in old.samples { s.item = nil }
                if let place = old.place { place.visitCount = max(0, place.visitCount - 1) }
                context.delete(old)
            }
            let samples = context.samples(from: a, to: b).filter { $0.item == nil || $0.item?.isUserEdited == false }
            guard !samples.isEmpty else { continue }
            let drafts = TimelineSegmenter.segment(samples.map(\.geoSample), context: classifier)
            let created = TimelineWriter.insert(drafts, samples: samples, closed: true, into: context)
            for v in created where v.isVisit { learner.attach(v) }
        }
        save()
    }

    /// Folds stored ghost trips (under 30 s or 25 m, left by older builds) into the visit before them, and
    /// joins visits in a row at the same place. Hand-edited items are left alone. Returns how many items went.
    @discardableResult
    func repairGhosts(from start: Date, to end: Date) -> Int {
        var items = context.items(from: start, to: end)
        var removed = 0
        var i = 1
        while i < items.count {
            let item = items[i], previous = items[i - 1]
            let ghost = item.isTrip && !item.isUserEdited && previous.isVisit
                && (item.duration < 30 || item.distance < 25)
            let samePlace = item.isVisit && previous.isVisit && !item.isUserEdited
                && ((item.place != nil && item.place?.id == previous.place?.id)
                    || Geo.distance(item.center, previous.center) <= 120)
            if ghost || samePlace {
                absorb(item, into: previous)
                items.remove(at: i)
                removed += 1
            } else {
                i += 1
            }
        }
        if removed > 0 { save() }
        return removed
    }

    /// `keep` takes over `other`'s time, fixes and photos without being marked as edited (an automatic repair).
    private func absorb(_ other: TimelineItem, into keep: TimelineItem) {
        keep.endDate = max(keep.endDate, other.endDate)
        let moving = other.samples
        if !moving.isEmpty { keep.samples.append(contentsOf: moving) }
        var seen = Set<String>()
        keep.photoIDs = (keep.photoIDs + other.photoIDs).filter { seen.insert($0).inserted }
        if other.isVisit, let place = other.place {
            if keep.place == nil {
                keep.place = place // the place keeps its one visit
            } else {
                place.visitCount = max(0, place.visitCount - 1)
            }
        }
        context.delete(other)
        keep.stats = ItemStats.compute(samples: keep.sortedSamples.map(\.geoSample), start: keep.startDate,
                                       end: keep.endDate)
    }

    private func leadIn(for item: TimelineItem) -> GeoPoint? {
        guard let previous = context.neighbours(of: item).previous else { return nil }
        return previous.isVisit ? previous.center : previous.sortedSamples.last?.point ?? previous.leadOut
    }

    private func markEdited(_ item: TimelineItem) {
        item.isUserEdited = true
        item.isClosed = true
    }

    private func save() {
        try? context.save()
    }
}
