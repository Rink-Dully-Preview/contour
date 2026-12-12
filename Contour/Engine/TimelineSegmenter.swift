import Foundation

/// A visit or trip proposed by the segmenter, before it is stored.
struct SegmentDraft: Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case visit, trip }

    var kind: Kind
    /// For trips; visits use `.unknown`.
    var mode: TransportMode
    var start: Date
    var end: Date
    /// The fixes this item owns. Every fix belongs to exactly one item.
    var samples: [GeoSample]
    /// Visit centre, or the middle of a trip.
    var center: GeoPoint
    var radius: Double
    var confidence: Double
    var stats = ItemStats()
    /// The previous item's last position, so a trip's line and distance start where the last item ended.
    var leadIn: GeoPoint?
    /// Where a silent leg (no fixes, e.g. under ground) came back up. Only set when `samples` is empty.
    var leadOut: GeoPoint?
    /// "Chairlift" or "Gondola" for lift legs.
    var detail: String?
}

struct SegmenterConfig: Sendable {
    var visitRadius = 75.0
    var minimumVisitDuration: TimeInterval = 4 * 60
    /// After a silent gap of `silentGapDuration`, a fix this close still counts as the same stay.
    var silentGapStayDistance = 250.0
    var silentGapDuration: TimeInterval = 300
    var mergeVisitDistance = 120.0
    var mergeTripMaxDuration: TimeInterval = 150
    var mergeTripMaxDistance = 220.0
    /// A silence at least this long and far inside a trip becomes its own leg (subway, flight).
    var gapLegMinimumDistance = 600.0
    var gapLegMinimumDuration: TimeInterval = 100
    var maximumAccuracy = 250.0
    /// Fixes at or below this speed (m/s) count as standing still when trimming a stay.
    var slowSpeed = 0.8
}

/// Turns a day of fixes into stationary visits and moving trips, and splits trips by transport mode.
enum TimelineSegmenter {
    struct StayRange: Equatable { var start: Int; var end: Int }

    static func segment(_ input: [GeoSample], config: SegmenterConfig = SegmenterConfig(),
                        context: ClassifierContext = ClassifierContext()) -> [SegmentDraft] {
        let samples = input
            .filter { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= config.maximumAccuracy }
            .sorted { $0.timestamp < $1.timestamp }
        guard !samples.isEmpty else { return [] }

        let stays = mergeStays(detectStays(samples, config), samples, config)
        var drafts: [SegmentDraft] = []
        var cursor = 0
        for stay in stays {
            if stay.start > cursor {
                drafts += tripDrafts(Array(samples[cursor..<stay.start]), config: config, context: context)
            }
            drafts.append(visitDraft(Array(samples[stay.start...stay.end])))
            cursor = stay.end + 1
        }
        if cursor < samples.count {
            drafts += tripDrafts(Array(samples[cursor...]), config: config, context: context)
        }
        return stitch(insertBoundaryGaps(drafts, config: config, context: context))
    }

    /// A silence between two items that covers real distance (the subway between two visits) becomes a leg.
    static func insertBoundaryGaps(_ drafts: [SegmentDraft], config: SegmenterConfig,
                                   context: ClassifierContext) -> [SegmentDraft] {
        var out: [SegmentDraft] = []
        for d in drafts {
            if let prev = out.last, let a = prev.samples.last, let b = d.samples.first {
                let dt = b.timestamp.timeIntervalSince(a.timestamp)
                if dt >= config.gapLegMinimumDuration && Geo.distance(a, b) >= config.gapLegMinimumDistance {
                    out.append(gapLeg(from: a, to: b, context: context))
                }
            }
            out.append(d)
        }
        return out
    }

    /// Makes the timeline continuous (each item ends where the next begins) and fills in lead-ins and stats.
    static func stitch(_ input: [SegmentDraft]) -> [SegmentDraft] {
        var drafts = mergeSameModeTrips(input)
        guard !drafts.isEmpty else { return drafts }
        for i in drafts.indices {
            if i + 1 < drafts.count { drafts[i].end = max(drafts[i].start, drafts[i + 1].start) }
            if i > 0 {
                let prev = drafts[i - 1]
                drafts[i].leadIn = prev.kind == .visit
                    ? prev.center : prev.samples.last?.point ?? prev.leadOut ?? prev.leadIn
            }
            let lead = drafts[i].kind == .trip ? drafts[i].leadIn : nil
            drafts[i].stats = ItemStats.compute(samples: drafts[i].samples, start: drafts[i].start,
                                                end: drafts[i].end, leadIn: lead, leadOut: drafts[i].leadOut)
            if drafts[i].kind == .trip {
                var pts = drafts[i].samples.map(\.point)
                if let l = lead { pts.insert(l, at: 0) }
                if drafts[i].samples.isEmpty, let o = drafts[i].leadOut { pts.append(o) }
                drafts[i].center = Geo.point(along: pts, at: 0.5) ?? drafts[i].center
            }
        }
        return drafts
    }

    static func detectStays(_ s: [GeoSample], _ c: SegmenterConfig) -> [StayRange] {
        var stays: [StayRange] = []
        let n = s.count
        var i = 0
        while i < n {
            let proj = LocalProjection(origin: s[i].point)
            var sumX = 0.0, sumY = 0.0, count = 1.0
            var cx = 0.0, cy = 0.0
            var lastInside = i
            var misses = 0
            var k = i + 1
            while k < n {
                let (x, y) = proj.project(s[k].point)
                let d = hypot(x - cx, y - cy)
                let gap = s[k].timestamp.timeIntervalSince(s[k - 1].timestamp)
                var limit = c.visitRadius + min(s[k].horizontalAccuracy, 100) * 0.5
                if gap >= c.silentGapDuration { limit = max(limit, c.silentGapStayDistance) }
                if d <= limit {
                    sumX += x
                    sumY += y
                    count += 1
                    cx = sumX / count
                    cy = sumY / count
                    lastInside = k
                    misses = 0
                } else {
                    misses += 1
                    if misses > 2 || s[k].timestamp.timeIntervalSince(s[lastInside].timestamp) > 90 { break }
                }
                k += 1
            }
            if s[lastInside].timestamp.timeIntervalSince(s[i].timestamp) >= c.minimumVisitDuration,
               let stay = trimmedStay(s, i, lastInside, c) {
                stays.append(stay)
                i = stay.end + 1
            } else {
                i += 1
            }
        }
        return stays
    }

    /// The walk in and the walk out belong to the trips: a stay runs from its first to its last slow fix,
    /// and it must hold enough standing-still time to be a visit at all.
    static func trimmedStay(_ s: [GeoSample], _ a: Int, _ b: Int, _ c: SegmenterConfig) -> StayRange? {
        var f = a, l = b
        while f < l && s[f].speed > c.slowSpeed { f += 1 }
        while l > f && s[l].speed > c.slowSpeed { l -= 1 }
        guard l > f else { return nil }
        var slow = 0.0
        for k in f..<l where s[k].speed <= c.slowSpeed {
            slow += s[k + 1].timestamp.timeIntervalSince(s[k].timestamp)
        }
        let span = s[l].timestamp.timeIntervalSince(s[f].timestamp)
        guard span >= c.minimumVisitDuration, slow >= c.minimumVisitDuration * 0.75 else { return nil }
        return StayRange(start: f, end: l)
    }

    /// Two stays close together with only a short wander between them are one visit.
    static func mergeStays(_ stays: [StayRange], _ s: [GeoSample], _ c: SegmenterConfig) -> [StayRange] {
        var out: [StayRange] = []
        for stay in stays {
            if let last = out.last {
                let wander = s[stay.start].timestamp.timeIntervalSince(s[last.end].timestamp)
                let path = Geo.pathLength(s[last.end...stay.start].map(\.point))
                let a = Geo.weightedCentroid(Array(s[last.start...last.end]))
                let b = Geo.weightedCentroid(Array(s[stay.start...stay.end]))
                if Geo.distance(a, b) < c.mergeVisitDistance
                    && (wander < c.mergeTripMaxDuration || path < c.mergeTripMaxDistance) {
                    out[out.count - 1].end = stay.end
                    continue
                }
            }
            out.append(stay)
        }
        return out
    }

    static func visitDraft(_ samples: [GeoSample]) -> SegmentDraft {
        let center = Geo.weightedCentroid(samples)
        let radius = Stats.clamp(Geo.radius(of: samples.map(\.point), around: center), 15, 250)
        return SegmentDraft(kind: .visit, mode: .unknown, start: samples.first!.timestamp,
                            end: samples.last!.timestamp, samples: samples, center: center,
                            radius: radius, confidence: 1)
    }

    static func tripDrafts(_ samples: [GeoSample], config: SegmenterConfig,
                           context: ClassifierContext) -> [SegmentDraft] {
        guard let first = samples.first else { return [] }
        // Cut at silent gaps: the fix after the silence owns the gap leg.
        var drafts: [SegmentDraft] = []
        var piece: [GeoSample] = [first]
        for i in 1..<max(1, samples.count) {
            let a = samples[i - 1], b = samples[i]
            let dt = b.timestamp.timeIntervalSince(a.timestamp)
            if dt >= config.gapLegMinimumDuration && Geo.distance(a, b) >= config.gapLegMinimumDistance {
                if !piece.isEmpty { drafts += modeLegs(piece, context: context) }
                drafts.append(gapLeg(from: a, to: b, context: context))
                piece = [b]
            } else {
                piece.append(b)
            }
        }
        if !piece.isEmpty { drafts += modeLegs(piece, context: context) }
        return drafts
    }

    static func gapLeg(from a: GeoSample, to b: GeoSample, context: ClassifierContext) -> SegmentDraft {
        let f = SegmentFeatures.compute([a, b])
        let result = ActivityClassifier.classify(features: f, start: a.point, end: b.point, context: context)
        return SegmentDraft(kind: .trip, mode: result.mode, start: a.timestamp, end: b.timestamp, samples: [],
                            center: Geo.interpolate(a.point, b.point, 0.5), radius: 0,
                            confidence: result.confidence, leadIn: a.point, leadOut: b.point)
    }

    static func modeLegs(_ piece: [GeoSample], context: ClassifierContext) -> [SegmentDraft] {
        guard !piece.isEmpty else { return [] }
        if piece.count < 3 {
            let r = ActivityClassifier.classify(piece, context: context)
            return [tripDraft(piece, mode: r.mode == .unknown ? .walking : r.mode, confidence: r.confidence)]
        }
        let skiSegments = SkiAnalyzer.segment(piece)
        if SkiAnalyzer.looksLikeSkiing(skiSegments) {
            return skiLegs(piece, skiSegments)
        }
        let labels = ActivityClassifier.coarseLabels(piece, context: context)
        let runs = ActivityClassifier.smooth(labels, samples: piece)
        var legs: [SegmentDraft] = []
        for run in runs {
            let leg = Array(piece[run.start...run.end])
            let allowed = ActivityClassifier.members(of: run.label)
            var mode = allowed[0]
            var confidence = 0.5
            if allowed.count > 1 || run.label == .still {
                let f = SegmentFeatures.compute(leg)
                let scores = ActivityClassifier.scores(for: f, start: leg.first?.point, end: leg.last?.point,
                                                       context: context)
                let total = allowed.reduce(0) { $0 + (scores[$1] ?? 0) }
                if let best = allowed.max(by: { (scores[$0] ?? 0) < (scores[$1] ?? 0) }), (scores[best] ?? 0) > 0 {
                    mode = best
                    confidence = total > 0 ? (scores[best] ?? 0) / total : 0.5
                }
                if run.label == .still { mode = runs.count == 1 ? .unknown : .walking }
            }
            legs.append(tripDraft(leg, mode: mode, confidence: confidence))
        }
        return legs
    }

    static func skiLegs(_ piece: [GeoSample], _ segments: [SkiSegment]) -> [SegmentDraft] {
        var legs: [SegmentDraft] = []
        for (i, seg) in segments.enumerated() {
            let end = i + 1 < segments.count ? segments[i + 1].start - 1 : piece.count - 1
            guard end >= seg.start else { continue }
            let samples = Array(piece[seg.start...end])
            switch seg.kind {
            case .run:
                legs.append(tripDraft(samples, mode: .skiing, confidence: 0.9))
            case .lift:
                var d = tripDraft(samples, mode: .lift, confidence: 0.85)
                d.detail = SkiAnalyzer.liftName(averageSpeed: seg.averageSpeed)
                legs.append(d)
            case .other:
                if seg.duration >= 60 && seg.averageSpeed < 2.5 && seg.distance > 30 {
                    legs.append(tripDraft(samples, mode: .walking, confidence: 0.5))
                } else if var prev = legs.popLast() {
                    prev.samples += samples
                    prev.end = samples.last!.timestamp
                    legs.append(prev)
                } else {
                    legs.append(tripDraft(samples, mode: .walking, confidence: 0.3))
                }
            }
        }
        return legs
    }

    static func tripDraft(_ samples: [GeoSample], mode: TransportMode, confidence: Double) -> SegmentDraft {
        SegmentDraft(kind: .trip, mode: mode, start: samples.first!.timestamp, end: samples.last!.timestamp,
                     samples: samples, center: Geo.point(along: samples.map(\.point), at: 0.5) ?? samples[0].point,
                     radius: 0, confidence: confidence)
    }

    /// Neighbouring trips with the same mode are one trip (except ski legs, where each run counts).
    static func mergeSameModeTrips(_ drafts: [SegmentDraft]) -> [SegmentDraft] {
        var out: [SegmentDraft] = []
        for d in drafts {
            if var last = out.last, last.kind == .trip, d.kind == .trip, last.mode == d.mode,
               !d.mode.isSki, d.mode != .subway {
                last.samples += d.samples
                last.end = d.end
                last.confidence = (last.confidence + d.confidence) / 2
                out[out.count - 1] = last
            } else {
                out.append(d)
            }
        }
        return out
    }
}
