import Foundation

/// A stretch of recorded fixes exported from Settings → Debug (`Export Raw Samples (JSON)`), so a real bug can be
/// replayed through the engine in seconds (`TraceReplay`, `swift test --filter TraceReplayTests`).
/// It holds the filtered fixes exactly as stored, plus what the app showed for them, to compare with a replay.
/// It contains real coordinates: it is only ever written to a file the person shares themselves.
struct RawTrace: Codable, Equatable, Sendable {
    static let currentVersion = 1

    struct Item: Codable, Equatable, Sendable {
        var kind: SegmentDraft.Kind
        var mode: TransportMode
        var start: Date
        var end: Date
        var distance: Double
        var confidence: Double
        var title: String?
        var isUserEdited: Bool
        var isClosed: Bool
    }

    /// A `CLVisit` the system reported (arrival or departure may be unknown).
    struct Visit: Codable, Equatable, Sendable {
        var latitude: Double
        var longitude: Double
        var horizontalAccuracy: Double
        var arrival: Date?
        var departure: Date?
    }

    var version = RawTrace.currentVersion
    var exportedAt: Date
    var appVersion: String?
    /// The phone's time zone identifier, so a replay prints the same clock times.
    var timeZone: String?
    var note: String?
    var samples: [GeoSample]
    var items: [Item] = []
    var visits: [Visit] = []

    static func encode(_ trace: RawTrace) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(RawTrace.format(date))
        }
        return try encoder.encode(trace)
    }

    static func decode(_ data: Data) throws -> RawTrace {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let seconds = try? c.decode(Double.self) { return Date(timeIntervalSince1970: seconds) }
            let text = try c.decode(String.self)
            guard let date = RawTrace.parse(text) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            return date
        }
        return try decoder.decode(RawTrace.self, from: data)
    }

    /// ISO 8601 in UTC with milliseconds (fixes come about once a second, so whole seconds are not enough).
    static func format(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    static func parse(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }
}

/// The recorder's tail logic without SwiftData, shared by `TimelineRecorder` and `TraceReplay`, so a replay
/// reproduces what the live recorder would have stored.
enum RecorderTail {
    /// The last closed item before the open tail, reduced to what continuing it needs.
    struct Anchor: Equatable, Sendable {
        var kind: SegmentDraft.Kind
        var center: GeoPoint
        var radius: Double
        var end: Date
        /// Its last fixes (up to 32), so a silence across the seam is judged as the segmenter would.
        var tail: [GeoSample] = []
        /// For a closed trip: where its line ends when that is not its last fix (a leg without fixes).
        var leadOut: GeoPoint?
    }

    struct Plan: Equatable, Sendable {
        /// Drafts to store for the tail.
        var drafts: [SegmentDraft]
        /// The closed visit continues: its new end, and the fixes it takes over.
        var anchorEnd: Date?
        var anchorSamples: [GeoSample] = []
    }

    /// A closed visit is final, but a stay that simply goes on is still that visit: a tail that starts with a
    /// visit at the same place, or with drift that goes nowhere, extends it instead of starting a new row
    /// (otherwise every drifted fix after the ten-minute close would split one stay into several).
    ///
    /// A silence across the seam is judged as inside one segmentation, whatever the closed item is: a leg of
    /// its own when it covered real ground (after a closed walk as much as after a closed visit), otherwise an
    /// estimated departure.
    static func plan(_ drafts: [SegmentDraft], after anchor: Anchor?, config c: SegmenterConfig = SegmenterConfig(),
                     context: ClassifierContext = ClassifierContext()) -> Plan {
        var plan = Plan(drafts: drafts, anchorEnd: nil)
        guard let anchor else { return plan }
        let isVisit = anchor.kind == .visit
        if isVisit { extendVisit(&plan, anchor, c) }
        let last = plan.anchorSamples.last ?? anchor.tail.last
        if let a = last, let first = plan.drafts.first, let b = first.samples.first {
            let before = SegmentDraft(kind: anchor.kind, mode: .unknown, start: anchor.end, end: anchor.end,
                                      samples: Array((anchor.tail + plan.anchorSamples).suffix(32)),
                                      center: anchor.center, radius: anchor.radius, confidence: 1)
            let dt = b.timestamp.timeIntervalSince(a.timestamp)
            let silent = dt >= c.gapLegMinimumDuration && Geo.distance(a, b) >= c.gapLegMinimumDistance
            let found = silent ? TimelineSegmenter.silentLeg(from: a, to: b, before: before, after: first, config: c,
                                                            context: context) : nil
            // Between two trips an unexplained silence is the next trip's estimated start, not a row.
            let unexplained = !isVisit && first.kind == .trip && found?.mode == .unknown
            if var leg = found, !unexplained {
                if isVisit { plan.anchorEnd = max(anchor.end, leg.start) }
                // A silence of the mode of the ride that follows is that ride's estimated start (its lead-in,
                // below), as in a single pass, not a row of its own.
                if first.kind != .trip || first.mode != leg.mode || leg.mode.isSki {
                    leg.stats = ItemStats.compute(samples: [], start: leg.start, end: leg.end, leadIn: leg.leadIn,
                                                  leadOut: leg.leadOut)
                    plan.drafts.insert(leg, at: 0)
                    plan.drafts[1].start = leg.end
                }
            } else if isVisit, first.kind == .trip, dt >= c.boundarySilence {
                let boundary = TimelineSegmenter.boundary(before, first, c)
                plan.anchorEnd = max(plan.anchorEnd ?? anchor.end, min(boundary, b.timestamp))
            }
        }
        // The first trip of the tail leaves the closed item: its line and distance start where that ended.
        let origin = isVisit ? anchor.center : anchor.leadOut ?? anchor.tail.last?.point
        if let origin, !plan.drafts.isEmpty, plan.drafts[0].kind == .trip, !plan.drafts[0].samples.isEmpty {
            var d = plan.drafts[0]
            d.leadIn = origin
            d.start = plan.anchorEnd ?? anchor.end
            d.stats = ItemStats.compute(samples: d.samples, start: d.start, end: d.end, leadIn: d.leadIn,
                                        leadOut: d.leadOut)
            let line = EstimatedGaps.line(samples: d.samples, start: d.start, end: d.end, leadIn: d.leadIn,
                                          leadOut: d.leadOut)
            d.estimatedDistance = EstimatedGaps.estimatedDistance(points: line.points, times: line.times,
                                                                  hasLeadIn: true, hasLeadOut: d.leadOut != nil)
            d.hasEstimatedSegments = d.estimatedDistance > 0
            plan.drafts[0] = d
        } else if plan.drafts.count >= 2, plan.drafts[0].samples.isEmpty, plan.drafts[1].kind == .trip {
            var d = plan.drafts[1]
            d.leadIn = plan.drafts[0].leadOut
            d.stats = ItemStats.compute(samples: d.samples, start: d.start, end: d.end, leadIn: d.leadIn,
                                        leadOut: d.leadOut)
            plan.drafts[1] = d
        }
        closeSeam(&plan, after: anchor)
        return plan
    }

    /// Leading drafts that are the closed visit going on (the same place, or drift that goes nowhere) are
    /// handed to it.
    private static func extendVisit(_ plan: inout Plan, _ anchor: Anchor, _ c: SegmenterConfig) {
        let place = SegmentDraft(kind: .visit, mode: .unknown, start: anchor.end, end: anchor.end, samples: [],
                                 center: anchor.center, radius: anchor.radius, confidence: 1)
        while let first = plan.drafts.first {
            let samePlace = first.kind == .visit && Geo.distance(first.center, anchor.center)
                <= max(c.mergeVisitDistance, min(200, 0.75 * (anchor.radius + first.radius)))
            let ghost = first.kind == .trip && !first.samples.isEmpty
                && TimelineSegmenter.isGhost(first, beside: place, c)
                && (plan.drafts.count == 1 || plan.drafts[1].kind == .visit)
            guard samePlace || ghost else { break }
            plan.anchorSamples += first.samples
            plan.anchorEnd = max(plan.anchorEnd ?? anchor.end, first.end)
            plan.drafts.removeFirst()
        }
    }

    /// The tail starts exactly where the closed item now ends.
    private static func closeSeam(_ plan: inout Plan, after anchor: Anchor) {
        guard !plan.drafts.isEmpty else { return }
        let end = plan.anchorEnd ?? anchor.end
        plan.drafts[0].start = end
        if plan.drafts[0].end < end { plan.drafts[0].end = end }
    }

    /// How many leading open drafts are now final: all but the last two, once they ended `closeAfter` before
    /// the newest fix.
    ///
    /// The cut is always next to a visit. The trips between two stays are decoded as one stretch, and a leg
    /// without fixes exists only while the fixes on both sides of its silence are in the tail, so a stretch
    /// closes whole: closing the walk to the station on its own would drop the subway ride after it and make
    /// the decoder start cold in the middle of a journey.
    static func closable(_ drafts: [SegmentDraft], newest: Date, closeAfter: TimeInterval = 600) -> Int {
        var count = 0
        for (i, d) in drafts.dropLast(2).enumerated() where newest.timeIntervalSince(d.end) > closeAfter {
            count = i + 1
        }
        while count > 0, drafts[count - 1].kind != .visit, drafts[count].kind != .visit { count -= 1 }
        return count
    }
}

/// Replays fixes through the engine: in one pass (what "Rebuild this day" does) or the way the live recorder
/// does it (the open tail re-segmented every 45 s, items closed ten minutes after they end), and lists anything
/// that looks wrong.
enum TraceReplay {
    struct Finding: Equatable, Sendable, CustomStringConvertible {
        enum Kind: String, Sendable {
            case ghostTrip, splitVisit, longSlowTrip, unknownTrip, gap
        }
        var kind: Kind
        var index: Int
        var detail: String
        var description: String { "#\(index) \(kind.rawValue): \(detail)" }
    }

    static func replay(_ trace: RawTrace, context: ClassifierContext = ClassifierContext(),
                       asRecorder: Bool = true) -> [SegmentDraft] {
        asRecorder ? simulateRecorder(trace.samples, context: context) : TimelineSegmenter.segment(trace.samples, context: context)
    }

    /// The live recorder, step by step, without SwiftData. Like the recorder, it keeps the decoder's work
    /// between passes (`ModeDecoder.Cache`) unless `reuse` is off.
    static func simulateRecorder(_ input: [GeoSample], context: ClassifierContext = ClassifierContext(),
                                 every: TimeInterval = 45, closeAfter: TimeInterval = 600,
                                 config: SegmenterConfig = SegmenterConfig(), reuse: Bool = true) -> [SegmentDraft] {
        var context = context
        context.decoderCache = reuse ? ModeDecoder.Cache() : nil
        // Like the recorder, which never stores a second fix with the same timestamp.
        var samples: [GeoSample] = []
        for s in input.sorted(by: { $0.timestamp < $1.timestamp })
        where samples.last.map({ s.timestamp > $0.timestamp }) ?? true {
            samples.append(s)
        }
        guard let first = samples.first else { return [] }
        var closed: [SegmentDraft] = []
        var open: [SegmentDraft] = []
        var lastProcessed = Date.distantPast
        var ownedUntil = Date.distantPast
        func process(upTo last: Int) {
            let tailStart = closed.last?.end ?? first.timestamp
            // Fixes a closed item owns are never segmented again.
            let free = samples[0...last].filter { $0.timestamp >= tailStart && $0.timestamp > ownedUntil }
            guard !free.isEmpty else { return }
            let drafts = TimelineSegmenter.segment(free, config: config, context: context)
            let anchor = closed.last.map {
                RecorderTail.Anchor(kind: $0.kind, center: $0.center, radius: $0.radius, end: $0.end,
                                    tail: Array($0.samples.suffix(32)), leadOut: $0.kind == .trip ? $0.leadOut : nil)
            }
            let plan = RecorderTail.plan(drafts, after: anchor, config: config, context: context)
            if let end = plan.anchorEnd, !closed.isEmpty {
                closed[closed.count - 1].end = end
                closed[closed.count - 1].samples += plan.anchorSamples
            }
            open = plan.drafts
            let n = RecorderTail.closable(open, newest: samples[last].timestamp, closeAfter: closeAfter)
            closed += open.prefix(n)
            open.removeFirst(n)
            if let t = closed.last(where: { !$0.samples.isEmpty })?.samples.last?.timestamp { ownedUntil = max(ownedUntil, t) }
        }
        for (i, s) in samples.enumerated() where s.timestamp.timeIntervalSince(lastProcessed) >= every {
            lastProcessed = s.timestamp
            process(upTo: i)
        }
        process(upTo: samples.count - 1)
        return closed + open
    }

    /// What a person would call wrong in the result.
    static func diagnose(_ drafts: [SegmentDraft], config c: SegmenterConfig = SegmenterConfig()) -> [Finding] {
        var out: [Finding] = []
        for (i, d) in drafts.enumerated() {
            let duration = d.end.timeIntervalSince(d.start)
            if d.kind == .trip {
                if d.stats.distance < c.ghostTripDistance || duration < c.ghostTripDuration {
                    out.append(Finding(kind: .ghostTrip, index: i,
                                       detail: "\(Int(duration)) s, \(Int(d.stats.distance)) m"))
                }
                if d.mode == .unknown && d.stats.distance >= 200 {
                    out.append(Finding(kind: .unknownTrip, index: i, detail: Format.distance(d.stats.distance)))
                }
                let measured = d.stats.distance - d.estimatedDistance
                if duration >= 2 * 3_600 && measured / duration < 0.5 {
                    out.append(Finding(kind: .longSlowTrip, index: i,
                                       detail: "\(d.mode.rawValue) \(Format.duration(duration)) for \(Format.distance(measured))"))
                }
                var previous = d.samples.first?.timestamp
                for s in d.samples.dropFirst() {
                    if let p = previous, s.timestamp.timeIntervalSince(p) >= 30 * 60 {
                        out.append(Finding(kind: .gap, index: i,
                                           detail: "\(Format.duration(s.timestamp.timeIntervalSince(p))) without fixes inside a trip"))
                    }
                    previous = s.timestamp
                }
            }
            if d.kind == .visit, let j = (i + 1..<min(drafts.count, i + 3)).first(where: { drafts[$0].kind == .visit }),
               drafts[(i + 1)..<j].allSatisfy({ $0.kind == .trip && $0.stats.distance < 150 }),
               Geo.distance(d.center, drafts[j].center) <= max(c.mergeVisitDistance, d.radius + drafts[j].radius) {
                out.append(Finding(kind: .splitVisit, index: j,
                                   detail: "same place as #\(i), \(Int(Geo.distance(d.center, drafts[j].center))) m apart"))
            }
        }
        return out
    }

    /// One line per item, in the trace's time zone.
    static func describe(_ drafts: [SegmentDraft], timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.timeZone = timeZone
        f.dateFormat = "MM-dd HH:mm:ss"
        return drafts.map { d in
            let what = d.kind == .visit ? "visit" : d.mode.rawValue
            let est = d.estimatedDistance > 0 ? " (≈\(Int(d.estimatedDistance)) m estimated)" : ""
            return "\(f.string(from: d.start)) → \(f.string(from: d.end))  \(what) \(Format.duration(d.end.timeIntervalSince(d.start))) "
                + "\(Format.distance(d.stats.distance))\(est) n=\(d.samples.count) conf=\(String(format: "%.2f", d.confidence))"
        }.joined(separator: "\n")
    }
}
