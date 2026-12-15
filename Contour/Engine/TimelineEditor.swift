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
    let previousOverride: String?
    let start: Date
    let end: Date
    /// The remembered routes as they were before this change taught them (nil when it taught nothing).
    let previousRoutes: [RouteMemoryEntry]?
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
        let previousOverride = Self.overrides[item.id.uuidString]
        item.mode = mode
        if mode != .lift { item.detail = nil }
        if !mode.isTransit { item.routeName = nil }
        let learned = mode == .unknown ? nil : routes?.learn(from: item, mode: mode)
        if item.isClosed {
            markEdited(item)
        } else {
            // isUserEdited is a segmentation boundary. Remember the choice separately until closure.
            Self.overrides[item.id.uuidString] = mode.rawValue
        }
        save()
        return ModeChange(itemID: item.id, from: before.mode, to: mode, previousDetail: before.detail,
                          previousRouteName: before.line, wasUserEdited: before.edited, wasClosed: before.closed,
                          previousOverride: previousOverride, start: item.startDate, end: item.endDate,
                          previousRoutes: learned)
    }

    /// Reverts a mode change, including what it taught the route memory.
    func undo(_ change: ModeChange, on item: TimelineItem) {
        guard item.id == change.itemID, item.isTrip, item.mode == change.to,
              item.isClosed == change.wasClosed, item.startDate == change.start, item.endDate == change.end else { return }
        item.mode = change.from
        item.detail = change.previousDetail
        item.routeName = change.previousRouteName
        item.isUserEdited = change.wasUserEdited
        if !item.isClosed { Self.overrides[item.id.uuidString] = change.previousOverride }
        if let previous = change.previousRoutes { routes?.restore(previous) }
        save()
    }

    private static var overrides: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "ContourOpenModes") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "ContourOpenModes") }
    }

    /// The recorder reuses open rows and writes the classifier's mode before publishing live status.
    func applyOpenModes(to status: inout LiveStatus) {
        let choices = Self.overrides
        guard !choices.isEmpty else { return }
        for (key, raw) in choices {
            guard let id = UUID(uuidString: key), let mode = TransportMode(rawValue: raw) else { continue }
            let descriptor = FetchDescriptor<TimelineItem>(predicate: #Predicate { $0.id == id })
            guard let rows = try? context.fetch(descriptor) else { continue }
            guard let item = rows.first, item.isTrip else {
                Self.overrides[key] = nil
                continue
            }
            item.mode = mode
            if mode != .lift { item.detail = nil }
            if !mode.isTransit { item.routeName = nil }
            if status.since == item.startDate && status.mode != nil { status.mode = mode }
            if item.isClosed {
                item.isUserEdited = true
                if (try? context.save()) != nil { Self.overrides[key] = nil }
            }
        }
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
        guard item.isClosed, item.kind != kind else { return }
        let original = item.place
        item.kind = kind
        if kind == .visit {
            item.mode = .unknown
            let places = context.allPlaces()
            let match = PlaceClusterer.match(center: item.center, radius: item.radius, in: places.map(\.known))
            item.place = places.first { $0.id == match?.id }
        } else {
            if let place = item.place { place.visitCount = max(0, place.visitCount - 1) }
            item.place = nil
            item.mode = .walking
        }
        item.recomputeStats(leadIn: leadIn(for: item))
        if let original { learner.refreshTotals(original) }
        if let place = item.place { learner.refreshTotals(place) }
        markEdited(item)
        save()
    }

    /// `keep` absorbs `other` (its neighbour): time, samples and photos.
    func merge(keep: TimelineItem, absorb other: TimelineItem) {
        guard keep.isClosed, other.isClosed else { return }
        let oldPlace = other.place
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
        other.place = nil
        context.delete(other)
        if let oldPlace { learner.refreshTotals(oldPlace) }
        if let place = keep.place { learner.refreshTotals(place) }
        keep.recomputeStats(leadIn: leadIn(for: keep))
        markEdited(keep)
        save()
    }

    /// Splits at a moment inside the item. Returns the new second half.
    @discardableResult
    func split(_ item: TimelineItem, at date: Date) -> TimelineItem? {
        guard item.isClosed, date.timeIntervalSince(item.startDate) > 20, item.endDate.timeIntervalSince(date) > 20 else { return nil }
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
        if let place = item.place { learner.refreshTotals(place) }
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

    /// Only replace runs of complete, closed recordings. Never borrow fixes across a protected boundary.
    func rebuild(day: Date, context classifier: ClassifierContext) throws -> [TimelineItem] {
        guard let dayRange = Calendar.current.dateInterval(of: .day, for: day) else { return [] }
        let start = dayRange.start, end = dayRange.end
        let rows = try context.fetch(FetchDescriptor<TimelineItem>(
            predicate: #Predicate { $0.endDate >= start && $0.startDate < end },
            sortBy: [SortDescriptor(\.startDate)]))
        var runs: [[TimelineItem]] = []
        var run: [TimelineItem] = []
        for item in rows {
            if item.isClosed && !item.isUserEdited && item.importSource == nil &&
                item.startDate >= start && item.endDate <= end && !item.samples.isEmpty &&
                item.samples.allSatisfy({ $0.timestamp >= start && $0.timestamp < end }) {
                run.append(item)
            } else if !run.isEmpty {
                runs.append(run)
                run = []
            }
        }
        if !run.isEmpty { runs.append(run) }
        // Persist recorder changes first. Nothing can interleave with this synchronous edit.
        try context.save()
        var rebuilt: [TimelineItem] = []
        do {
            for originals in runs {
                let samples = originals.flatMap(\.samples).sorted { $0.timestamp < $1.timestamp }
                var drafts = TimelineSegmenter.segment(samples.map(\.geoSample), context: classifier)
                guard !drafts.isEmpty else { continue }
                if drafts[0].kind == .trip, let lead = leadIn(for: originals[0]) ?? originals[0].leadIn {
                    let first = drafts[0]
                    drafts[0].leadIn = lead
                    drafts[0].stats = ItemStats.compute(samples: first.samples, start: first.start, end: first.end,
                                                       leadIn: lead, leadOut: first.leadOut)
                }
                let created = TimelineWriter.insert(drafts, samples: samples, closed: true, into: context)
                guard samples.allSatisfy({ sample in created.contains { $0 === sample.item } }) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let dates = PhotoMatcher().creationDates(for: originals.flatMap(\.photoIDs))
                var affected = Set(originals.compactMap(\.place))
                for old in originals {
                    for id in old.photoIDs {
                        let date = dates[id] ?? old.startDate
                        let target = created.last(where: { $0.startDate <= date }) ?? created[0]
                        if !target.photoIDs.contains(id) { target.photoIDs.append(id) }
                    }
                    // Health totals are valid only for the exact interval. Re-query changed spans after saving.
                    if let same = created.first(where: { $0.startDate == old.startDate && $0.endDate == old.endDate }) {
                        same.steps = old.steps
                        same.activeEnergy = old.activeEnergy
                        same.flightsClimbed = old.flightsClimbed
                        same.heartRateAverage = old.heartRateAverage
                        same.heartRateMax = old.heartRateMax
                        same.healthFetchedAt = old.healthFetchedAt
                    }
                    old.place = nil
                    context.delete(old)
                }
                for visit in created where visit.isVisit {
                    if let place = learner.attach(visit) { affected.insert(place) }
                }
                for place in affected { learner.refreshTotals(place) }
                rebuilt += created
            }
            try context.save()
            return rebuilt
        } catch {
            context.rollback()
            throw error
        }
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
            guard item.isClosed, previous.isClosed, !item.isUserEdited, !previous.isUserEdited,
                  item.importSource == nil, previous.importSource == nil,
                  previous.isVisit, !item.samples.isEmpty, !previous.samples.isEmpty,
                  abs(item.startDate.timeIntervalSince(previous.endDate)) <= 30 else {
                i += 1
                continue
            }
            let ghost = item.isTrip
                && (item.duration < 30 || item.distance < 25)
            let samePlace = item.isVisit && item.place != nil && item.place?.id == previous.place?.id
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

/// A short-lived inverse for a structural edit. Recreate a deleted row from values, never a deleted model.
/// A closed anchor can still grow, so reject Undo if any affected range or sample membership changed.
@MainActor
struct ItemEditUndo: Identifiable {
    let id = UUID()
    let itemID: UUID
    private let restore: (TimelineEditor) -> Void

    private static func snapshot(_ item: TimelineItem) -> (TimelineItem) -> Void {
        var setters: [(TimelineItem) -> Void] = []
        func capture<T>(_ path: ReferenceWritableKeyPath<TimelineItem, T>) {
            let value = item[keyPath: path]
            setters.append { $0[keyPath: path] = value }
        }
        capture(\.id)
        capture(\.kindRaw)
        capture(\.modeRaw)
        capture(\.startDate)
        capture(\.endDate)
        capture(\.customTitle)
        capture(\.detail)
        capture(\.importSource)
        capture(\.latitude)
        capture(\.longitude)
        capture(\.radius)
        capture(\.leadInLatitude)
        capture(\.leadInLongitude)
        capture(\.leadOutLatitude)
        capture(\.leadOutLongitude)
        capture(\.stats)
        capture(\.confidence)
        capture(\.isClosed)
        capture(\.isUserEdited)
        capture(\.steps)
        capture(\.heartRateAverage)
        capture(\.heartRateMax)
        capture(\.activeEnergy)
        capture(\.flightsClimbed)
        capture(\.healthFetchedAt)
        capture(\.photoIDs)
        capture(\.photosFetchedAt)
        capture(\.hasEstimatedSegments)
        capture(\.estimatedDistance)
        capture(\.routeName)
        capture(\.routeConfidence)
        capture(\.modeCandidatesRaw)
        capture(\.namingFailure)
        capture(\.namingAttempts)
        capture(\.namingAttemptedAt)
        capture(\.place)
        capture(\.samples)
        return { row in for set in setters { set(row) } }
    }

    private static func unchanged(_ item: TimelineItem) -> (ModelContext) -> Bool {
        let start = item.startDate, end = item.endDate, kind = item.kind, mode = item.mode
        let samples = Set(item.samples.map(ObjectIdentifier.init))
        let place = item.place, title = item.customTitle, health = item.healthFetchedAt, photos = item.photoIDs
        return { context in
            item.modelContext === context && !item.isDeleted && item.isClosed &&
            item.startDate == start && item.endDate == end && item.kind == kind && item.mode == mode &&
            item.place === place && item.customTitle == title && item.healthFetchedAt == health &&
            item.photoIDs == photos && Set(item.samples.map(ObjectIdentifier.init)) == samples
        }
    }

    init(item: TimelineItem, merging other: TimelineItem? = nil, edit: () -> TimelineItem?) {
        itemID = item.id
        let original = Self.snapshot(item)
        let absorbed = other.map { Self.snapshot($0) }
        let places = [item.place, other?.place].compactMap { $0 }
        let second = edit()
        let current = Self.unchanged(item)
        let split = second.map { Self.unchanged($0) }
        restore = { editor in
            let context = editor.context
            guard current(context), split?(context) ?? true,
                  places.allSatisfy({ $0.modelContext === context && !$0.isDeleted }) else { return }
            let changed = item.place
            original(item)
            if let second { second.place = nil; context.delete(second) }
            if let absorbed {
                let row = TimelineItem(kind: item.kind, mode: item.mode, start: item.startDate,
                                       end: item.endDate, center: item.center)
                context.insert(row)
                absorbed(row)
            }
            if let changed { editor.learner.refreshTotals(changed) }
            for place in places { editor.learner.refreshTotals(place) }
            try? context.save()
        }
    }

    func undo(using editor: TimelineEditor) { restore(editor) }
}
