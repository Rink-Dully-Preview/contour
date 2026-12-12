import CoreLocation
import Foundation
import SwiftData
import os

/// What is happening right now, for the live strip, the map HUD and the widget.
struct LiveStatus: Equatable {
    var isTracking = false
    var powerState: PowerState = .active
    /// Nil while at a visit.
    var mode: TransportMode?
    var placeName: String?
    var since: Date?
    var speed: Double = 0
    var tripDistance: Double = 0
    var todayDistance: Double = 0
    var altitude: Double?
}

/// Writes segmenter drafts into SwiftData and links samples to items by time.
@MainActor
enum TimelineWriter {
    static func insert(_ drafts: [SegmentDraft], samples: [LocationSample], closed: Bool,
                       into context: ModelContext) -> [TimelineItem] {
        var items: [TimelineItem] = []
        for d in drafts {
            let item = TimelineItem(kind: d.kind, mode: d.mode, start: d.start, end: d.end, center: d.center,
                                    radius: d.radius)
            item.apply(d)
            item.isClosed = closed
            context.insert(item)
            items.append(item)
        }
        assign(samples, to: items)
        return items
    }

    /// Every sample goes to the item whose [start, end) holds it (the last item also takes its end instant).
    /// Samples are grouped first and handed to each item in one go: setting the to-one side one sample at a time
    /// makes SwiftData update the item's sample array thousands of times.
    static func assign(_ samples: [LocationSample], to items: [TimelineItem]) {
        guard !items.isEmpty else { return }
        var groups = Array(repeating: [LocationSample](), count: items.count)
        var i = 0
        for s in samples {
            while i < items.count - 1 && s.timestamp >= items[i].endDate { i += 1 }
            guard s.timestamp >= items[i].startDate || i == 0 else { continue }
            groups[i].append(s)
        }
        for (item, group) in zip(items, groups) where !group.isEmpty {
            let current = item.samples
            if current.isEmpty {
                item.samples = group
            } else {
                let owned = Set(current.map(ObjectIdentifier.init))
                let missing = group.filter { !owned.contains(ObjectIdentifier($0)) }
                if !missing.isEmpty { item.samples.append(contentsOf: missing) }
            }
        }
    }
}

/// Turns filtered fixes into the timeline as they arrive.
///
/// Fixes are stored (sparsely when still), and every 45 s the "open tail" (everything after the last closed item)
/// is segmented again. Items that ended more than ten minutes before the newest fix are closed and never
/// re-segmented, so edits and selections stay stable.
@MainActor
final class TimelineRecorder {
    private let context: ModelContext
    private let learner: PlaceLearner
    private let log = Logger(subsystem: "app.contour", category: "recorder")
    private var lastStored: GeoSample?
    private var lastProcessed = Date.distantPast
    private var fogBuffer: [GeoSample] = []

    var classifierContext: @MainActor () -> ClassifierContext = { ClassifierContext() }
    var onItemsClosed: (@MainActor ([TimelineItem]) -> Void)?
    var onLive: (@MainActor (LiveStatus) -> Void)?
    var onExplored: (@MainActor ([GeoSample]) -> Void)?

    init(context: ModelContext, learner: PlaceLearner) {
        self.context = context
        self.learner = learner
    }

    func ingest(_ s: GeoSample) {
        if shouldStore(s) {
            context.insert(LocationSample(s))
            lastStored = s
            fogBuffer.append(s)
            if fogBuffer.count >= 30 {
                onExplored?(fogBuffer)
                fogBuffer = [fogBuffer.last!]
            }
        }
        if s.timestamp.timeIntervalSince(lastProcessed) >= 45 {
            processTail()
        }
    }

    private func shouldStore(_ s: GeoSample) -> Bool {
        guard let last = lastStored else { return true }
        let dt = s.timestamp.timeIntervalSince(last.timestamp)
        guard dt > 0 else { return false }
        let moved = Geo.distance(last.point, s.point)
        if s.speed > 0.8 || moved > 30 { return true }
        return dt >= 60 || moved >= 25
    }

    /// Re-segments everything after the last closed item.
    func processTail() {
        lastProcessed = Date()
        try? context.save()
        guard let tailStart = context.lastClosedItem()?.endDate ?? context.earliestSample()?.timestamp else { return }
        let samples = context.samples(from: tailStart, to: .distantFuture)
        guard let newest = samples.last else { return }
        let existing = context.items(from: tailStart, to: .distantFuture)
        // Hand-edited items in the tail are kept; only fixes after them are re-segmented.
        let editedEnd = existing.filter(\.isUserEdited).map(\.endDate).max()
        let start = max(tailStart, editedEnd ?? tailStart)
        let free = samples.filter { $0.timestamp >= start }
        guard !free.isEmpty else { return }
        let drafts = TimelineSegmenter.segment(free.map(\.geoSample), context: classifierContext())
        guard !drafts.isEmpty else { return }

        var reusable = existing.filter { !$0.isClosed && !$0.isUserEdited && $0.endDate > start }
            .sorted { $0.startDate < $1.startDate }
        var items: [TimelineItem] = []
        for d in drafts {
            let item: TimelineItem
            if let first = reusable.first, first.kind == d.kind {
                item = reusable.removeFirst()
            } else {
                item = TimelineItem(kind: d.kind, mode: d.mode, start: d.start, end: d.end, center: d.center)
                context.insert(item)
            }
            item.apply(d)
            items.append(item)
        }
        for leftover in reusable {
            for s in leftover.samples { s.item = nil }
            context.delete(leftover)
        }
        TimelineWriter.assign(free, to: items)

        var closed: [TimelineItem] = []
        for item in items.dropLast(2) where newest.timestamp.timeIntervalSince(item.endDate) > 600 {
            item.isClosed = true
            closed.append(item)
        }
        for visit in closed where visit.isVisit { learner.attach(visit) }
        do { try context.save() } catch { log.error("save failed: \(error.localizedDescription, privacy: .public)") }
        if !closed.isEmpty { onItemsClosed?(closed) }
        publishLive(current: items.last, newest: newest.geoSample)
    }

    func flushExplored() {
        guard fogBuffer.count > 1 else { return }
        onExplored?(fogBuffer)
        fogBuffer = [fogBuffer.last!]
    }

    private func publishLive(current: TimelineItem?, newest: GeoSample) {
        var live = LiveStatus()
        live.isTracking = true
        if let item = current {
            live.since = item.startDate
            if item.isVisit {
                live.placeName = item.place?.name ?? learner.nearestName(to: item.center)
            } else {
                live.mode = item.mode
                live.tripDistance = item.distance
            }
        }
        live.speed = max(0, newest.speed)
        live.altitude = newest.altitude
        let today = Calendar.current.startOfDay(for: Date())
        live.todayDistance = context.items(from: today, to: today.addingTimeInterval(86_400))
            .filter(\.isTrip).reduce(0) { $0 + $1.distance }
        onLive?(live)
    }
}
