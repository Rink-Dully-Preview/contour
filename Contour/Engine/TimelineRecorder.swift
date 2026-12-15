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
/// re-segmented, so edits and selections stay stable; the trips between two stays close together
/// (`RecorderTail.closable`).
@MainActor
final class TimelineRecorder {
    private let context: ModelContext
    private let learner: PlaceLearner
    private let log = Logger(subsystem: "app.contour", category: "recorder")
    private var lastStored: GeoSample?
    private var lastProcessed = Date.distantPast
    private var fogBuffer: [GeoSample] = []
    /// Fixes stored since the last save; saved every 20 so a suspension or crash loses almost nothing.
    private var unsaved = 0
    /// What the last pass that changed nothing lasting started from (`PassKey`).
    private var settled: PassKey?

    var classifierContext: @MainActor () -> ClassifierContext = { ClassifierContext() }
    var onItemsClosed: (@MainActor ([TimelineItem]) -> Void)?
    var onLive: (@MainActor (LiveStatus) -> Void)?
    var onExplored: (@MainActor ([GeoSample]) -> Void)?

    init(context: ModelContext, learner: PlaceLearner) {
        self.context = context
        self.learner = learner
        // CoreLocation hands its cached last fix over again on every launch: without this it is stored twice.
        lastStored = context.latestSample()?.geoSample
    }

    func ingest(_ s: GeoSample) {
        if shouldStore(s) {
            context.insert(LocationSample(s))
            lastStored = s
            unsaved += 1
            if unsaved >= 20 { flush() }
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

    /// Writes stored fixes to disk now (going to the background, a wake from a significant change).
    func flush() {
        unsaved = 0
        do { try context.save() } catch { log.error("save failed: \(error.localizedDescription, privacy: .public)") }
    }

    /// A `CLVisit` tells when the person arrived and left even while the GPS slept. Those moments become fixes
    /// at the visit's place (unless real fixes already cover them), so the stay gets its true boundaries.
    func ingest(visit: CLVisit) {
        let accuracy = max(20, visit.horizontalAccuracy)
        guard accuracy <= 250, CLLocationCoordinate2DIsValid(visit.coordinate) else { return processTail() }
        let tailStart = context.lastClosedItem()?.endDate ?? .distantPast
        for date in [visit.arrivalDate, visit.departureDate]
        where date != .distantPast && date != .distantFuture && date > tailStart
            && abs(date.timeIntervalSinceNow) < 86_400 {
            guard context.sampleCount(from: date.addingTimeInterval(-120), to: date.addingTimeInterval(120)) == 0
            else { continue }
            // AP-14: CLVisit has no altitude. Borrow the nearest fix's only when it was taken at this place;
            // otherwise the height is unknown (0 m with no vertical accuracy), never another place's.
            let place = GeoPoint(visit.coordinate.latitude, visit.coordinate.longitude)
            let nearest: GeoSample? = context.nearestSample(to: date)?.geoSample
            let altitude: GeoSample? = nearest.flatMap { Geo.distance($0.point, place) <= max(300, accuracy) ? $0 : nil }
            let fix = GeoSample(timestamp: date, latitude: visit.coordinate.latitude,
                                longitude: visit.coordinate.longitude, altitude: altitude?.altitude ?? 0,
                                horizontalAccuracy: accuracy, verticalAccuracy: altitude?.verticalAccuracy ?? -1,
                                speed: 0, course: -1, motion: .stationary, motionConfidence: 0.6)
            context.insert(LocationSample(fix))
        }
        flush()
        processTail()
    }

    private func shouldStore(_ s: GeoSample) -> Bool {
        guard let last = lastStored else { return true }
        let dt = s.timestamp.timeIntervalSince(last.timestamp)
        guard dt > 0 else { return false }
        // Every fix while moving; while still, one a minute or after 25 m of drift.
        return s.speed > 0.8 || Geo.distance(last.point, s.point) >= 25 || dt >= 60
    }

    /// Everything a pass reads (EP-15). After a pass that closed nothing and did not extend the closed visit,
    /// the store holds exactly the drafts that pass made: another pass over the same key would make the same
    /// drafts again and change nothing, so it is skipped.
    private struct PassKey: Equatable {
        struct Item: Equatable {
            let id: UUID
            let kind: String
            let start: Date
            let end: Date
            let isUserEdited: Bool
            let isClosed: Bool
        }
        let anchor: Item?
        let anchorCenter: GeoPoint?
        let anchorRadius: Double?
        let anchorLeadOut: GeoPoint?
        let tailStart: Date
        let sampleCount: Int
        let newest: Date
        let items: [Item]
        /// A new decoder cache means a new classifier context (stations or remembered routes changed).
        let classifier: UUID?
    }

    private static func key(_ item: TimelineItem) -> PassKey.Item {
        PassKey.Item(id: item.id, kind: item.kindRaw, start: item.startDate, end: item.endDate,
                     isUserEdited: item.isUserEdited, isClosed: item.isClosed)
    }

    /// Re-segments everything after the last closed item.
    ///
    /// The classifier context carries a decoder cache (`ModeDecoder.Cache`), so the journey that is still open
    /// is not decoded from scratch every 45 s; and a pass over exactly what the last quiet pass saw is skipped.
    func processTail() {
        lastProcessed = Date()
        flush()
        let anchorItem = context.lastClosedItem()
        guard let tailStart = anchorItem?.endDate ?? context.earliestSample()?.timestamp else { return }
        let existing = context.items(from: tailStart, to: .distantFuture)
        let classifier = classifierContext()
        let count = (try? context.fetchCount(FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp >= tailStart }))) ?? -1
        let latest = context.latestSample()
        func passKey(_ items: [TimelineItem]) -> PassKey? {
            guard let latest, count >= 0 else { return nil }
            return PassKey(anchor: anchorItem.map { TimelineRecorder.key($0) }, anchorCenter: anchorItem?.center,
                           anchorRadius: anchorItem?.radius, anchorLeadOut: anchorItem?.leadOut,
                           tailStart: tailStart, sampleCount: count, newest: latest.timestamp,
                           items: items.map { TimelineRecorder.key($0) }, classifier: classifier.decoderCache?.id)
        }
        if let settled, let latest, passKey(existing) == settled {
            publishLive(current: existing.last ?? anchorItem, newest: latest.geoSample)
            return
        }
        settled = nil
        // Fixes a closed item owns are never segmented again.
        let samples = context.samples(from: tailStart, to: .distantFuture).filter { $0.item?.isClosed != true }
        guard let newest = samples.last else { return }
        // Hand-edited items in the tail are kept; only fixes after them are re-segmented.
        let editedEnd = existing.filter(\.isUserEdited).map(\.endDate).max()
        let start = max(tailStart, editedEnd ?? tailStart)
        var free = samples.filter { $0.timestamp >= start }
        guard !free.isEmpty else { return }
        var extended = false
        let segmented = TimelineSegmenter.segment(free.map(\.geoSample), context: classifier)
        // A stay that simply goes on extends the closed visit before it instead of starting a new row, and a
        // silence across the seam is judged as if both sides were one stretch (`RecorderTail`).
        var drafts = segmented
        if let anchorItem, editedEnd == nil {
            let anchor = RecorderTail.Anchor(kind: anchorItem.kind, center: anchorItem.center,
                                             radius: anchorItem.radius, end: anchorItem.endDate,
                                             tail: Array(anchorItem.sortedSamples.suffix(32).map(\.geoSample)),
                                             leadOut: anchorItem.isTrip ? anchorItem.leadOut : nil)
            let plan = RecorderTail.plan(segmented, after: anchor, context: classifier)
            drafts = plan.drafts
            if let end = plan.anchorEnd {
                extended = true
                let taken = Set(plan.anchorSamples.map(\.timestamp))
                let moving = free.filter { taken.contains($0.timestamp) }
                if !moving.isEmpty { anchorItem.samples.append(contentsOf: moving) }
                free.removeAll { taken.contains($0.timestamp) }
                anchorItem.endDate = end
                anchorItem.stats = ItemStats.compute(samples: anchorItem.sortedSamples.map(\.geoSample),
                                                     start: anchorItem.startDate, end: end, isVisit: true)
            }
        }
        guard !drafts.isEmpty else {
            flush()
            publishLive(current: anchorItem, newest: newest.geoSample)
            return
        }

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

        // Whole stretches between stays close together, by the rule the replay uses (`RecorderTail.closable`).
        let closed = Array(items.prefix(RecorderTail.closable(drafts, newest: newest.timestamp)))
        for item in closed { item.isClosed = true }
        for visit in closed where visit.isVisit { learner.attach(visit) }
        do { try context.save() } catch { log.error("save failed: \(error.localizedDescription, privacy: .public)") }
        if closed.isEmpty && !extended { settled = passKey(context.items(from: tailStart, to: .distantFuture)) }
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
