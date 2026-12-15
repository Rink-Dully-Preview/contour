import Foundation

struct ImportedDraft: Equatable, Sendable {
    var draft: SegmentDraft
    var name: String? = nil
    var address: String? = nil
    var placeID: String? = nil
    var semanticType: String? = nil
    var googleMode: TransportMode? = nil
    var googleProbability: Double? = nil
    var transitLineName: String? = nil
    var transitLineColor: String? = nil
}

enum GoogleTimelineConverter {
    private typealias PathPoint = GoogleTimelineData.PathPoint

    private enum Semantic {
        case visit(GoogleTimelineData.Visit)
        case activity(GoogleTimelineData.Activity)

        var start: Date {
            switch self {
            case .visit(let visit): return visit.start
            case .activity(let activity): return activity.start
            }
        }

        var end: Date {
            switch self {
            case .visit(let visit): return visit.end
            case .activity(let activity): return activity.end
            }
        }

        var isVisit: Bool {
            if case .visit = self { return true }
            return false
        }
    }

    // Google times carry their own offsets. Absolute instants also keep trips intact across local midnight.
    static func drafts(from data: GoogleTimelineData, context: ClassifierContext = ClassifierContext(),
                       timeZone _: TimeZone) -> [ImportedDraft] {
        conversion(from: data, context: context).drafts
    }

    /// Keep a count of unusable activities even when the file also contains valid visits or raw fixes.
    static func conversion(from data: GoogleTimelineData, context: ClassifierContext = ClassifierContext())
        -> (drafts: [ImportedDraft], skippedActivities: Int) {
        var skipped = 0
        let raw = data.rawFixes.sorted { $0.timestamp < $1.timestamp }
        let breadcrumbs = data.paths.flatMap { samples(for: $0.points, start: $0.start, end: $0.end) }
            .sorted { $0.timestamp < $1.timestamp }
        // The earlier semantic segment owns an overlap. At the same start, a visit takes precedence.
        let semantics = (data.visits.map(Semantic.visit) + data.activities.map(Semantic.activity)).sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.isVisit != $1.isVisit { return $0.isVisit }
            return $0.end > $1.end
        }

        var result: [ImportedDraft] = []
        var rawIndex = 0
        var pathIndex = 0
        var coveredUntil = Date.distantPast
        for (index, semantic) in semantics.enumerated() {
            let start = max(semantic.start, coveredUntil)
            let end = semantic.end
            guard start <= end, end > coveredUntil else { continue }
            let rawStart = advance(in: raw, from: rawIndex, through: start, inclusive: false)
            let pathStart = advance(in: breadcrumbs, from: pathIndex, through: start, inclusive: false)
            appendUncovered(raw: raw[rawIndex..<rawStart], path: breadcrumbs[pathIndex..<pathStart],
                            context: context, to: &result)

            let includesEnd = index + 1 == semantics.count || semantics[index + 1].start > end
            rawIndex = advance(in: raw, from: rawStart, through: end, inclusive: includesEnd)
            pathIndex = advance(in: breadcrumbs, from: pathStart, through: end, inclusive: includesEnd)
            let rawSlice = raw[rawStart..<rawIndex]
            let pathSlice = breadcrumbs[pathStart..<pathIndex]
            switch semantic {
            case .visit(let visit):
                let draft = SegmentDraft(kind: .visit, mode: .unknown, start: start, end: end,
                                         samples: unique(rawSlice), center: visit.center, radius: visit.radius,
                                         confidence: visit.probability ?? 0.5,
                                         stats: ItemStats(duration: end.timeIntervalSince(start)))
                result.append(ImportedDraft(draft: draft, name: visit.name, address: visit.address,
                                            placeID: visit.placeID, semanticType: visit.semanticType))
            case .activity(let activity):
                if let draft = trip(activity, start: start, raw: rawSlice, path: pathSlice, context: context) {
                    result.append(draft)
                } else {
                    skipped += 1
                    rawIndex = rawStart
                    pathIndex = pathStart
                    continue
                }
            }
            coveredUntil = end
        }
        appendUncovered(raw: raw[rawIndex...], path: breadcrumbs[pathIndex...], context: context, to: &result)
        return (result, skipped)
    }

    private static func advance(in samples: [GeoSample], from start: Int, through time: Date,
                                inclusive: Bool) -> Int {
        var i = start
        while i < samples.count {
            let timestamp = samples[i].timestamp
            guard timestamp < time || (inclusive && timestamp == time) else { break }
            i += 1
        }
        return i
    }

    private static func appendUncovered(raw: ArraySlice<GeoSample>, path: ArraySlice<GeoSample>,
                                        context: ClassifierContext, to drafts: inout [ImportedDraft]) {
        var chunk: [GeoSample] = []
        var lastTime: Date?
        var pointsAtTime = Set<GeoPoint>()
        var rawIndex = raw.startIndex
        var pathIndex = path.startIndex

        func flush() {
            drafts += TimelineSegmenter.segment(chunk, context: context).map { ImportedDraft(draft: $0) }
            chunk.removeAll(keepingCapacity: true)
        }

        while rawIndex < raw.endIndex || pathIndex < path.endIndex {
            let fix: GeoSample
            if pathIndex == path.endIndex || (rawIndex < raw.endIndex &&
                                               raw[rawIndex].timestamp <= path[pathIndex].timestamp) {
                fix = raw[rawIndex]
                rawIndex += 1
            } else {
                fix = path[pathIndex]
                pathIndex += 1
            }
            if fix.timestamp != lastTime {
                if let lastTime, fix.timestamp.timeIntervalSince(lastTime) >= 3_600 { flush() }
                pointsAtTime.removeAll(keepingCapacity: true)
                lastTime = fix.timestamp
            }
            guard pointsAtTime.insert(fix.point).inserted else { continue }
            if let previous = chunk.last, fix.timestamp.timeIntervalSince(previous.timestamp) <= 5,
               Geo.distance(previous, fix) <= 5 { continue }
            chunk.append(fix)
        }
        if !chunk.isEmpty { flush() }
    }

    private static func trip(_ activity: GoogleTimelineData.Activity, start: Date, raw: ArraySlice<GeoSample>,
                             path: ArraySlice<GeoSample>, context: ClassifierContext) -> ImportedDraft? {
        let duration = activity.end.timeIntervalSince(start)
        // A large finite number can still overflow display conversions. Allow even fast commercial flights.
        let reported = activity.distance.flatMap { value -> Double? in
            guard start == activity.start, value.isFinite, value >= 0, value <= 40_100_000,
                  value <= duration * 400 else { return nil }
            return value
        }
        let measured = unique(raw)
        var route = activity.path
        if route.isEmpty { route = path.map { PathPoint(point: $0.point, time: $0.timestamp) } }
        if let first = activity.startPoint, route.first?.point != first {
            route.insert(PathPoint(point: first, time: activity.start), at: 0)
        }
        if let last = activity.endPoint, route.last?.point != last {
            route.append(PathPoint(point: last, time: activity.end))
        }
        let semantic = samples(for: route, start: activity.start, end: activity.end).filter { $0.timestamp >= start }
        let coverage = (measured.last?.timestamp ?? start).timeIntervalSince(measured.first?.timestamp ?? start)
        let sparse = measured.count < 2 || coverage < duration * 0.75 || Geo.pathLength(measured.map(\.point)) < 1
        let useSemantic = sparse && semantic.count >= 2
        let fixes = useSemantic || measured.isEmpty ? semantic : measured
        let observedTiming = !useSemantic || route.filter { $0.time != nil }.count >= 6
        guard let first = fixes.first, let last = fixes.last else { return nil }
        let wasTrimmed = start > activity.start
        let mode = tripMode(googleMode: activity.mode, probability: activity.probability, samples: fixes,
                            distance: reported,
                            duration: activity.end.timeIntervalSince(start), timingIsObserved: observedTiming,
                            context: context)
        let leadIn = wasTrimmed || activity.startPoint == first.point ? nil : activity.startPoint
        var stats = ItemStats.compute(samples: fixes, start: start, end: activity.end, leadIn: leadIn)
        if let distance = reported, stats.distance == 0 || fixes.count < 2 {
            stats.distance = distance
            if stats.duration > 0 { stats.averageSpeed = distance / stats.duration }
        }
        guard stats.distance.isFinite, stats.distance <= 40_100_000, stats.averageSpeed <= 400,
              stats.distance == 0 || duration > 0 else { return nil }
        var draft = SegmentDraft(kind: .trip, mode: mode.mode, start: start, end: activity.end,
                                 samples: fixes, center: Geo.point(along: fixes.map(\.point), at: 0.5) ?? last.point,
                                 radius: 0, confidence: mode.confidence, stats: stats, leadIn: leadIn)
        if useSemantic && !observedTiming || fixes.count < 2 && stats.distance > 0 {
            draft.hasEstimatedSegments = true
            draft.estimatedDistance = stats.distance
        }
        return ImportedDraft(draft: draft, googleMode: activity.mode, googleProbability: activity.probability,
                             transitLineName: activity.transitLineName, transitLineColor: activity.transitLineColor)
    }

    /// Gives plausible Google labels a prior that weakens with dense timing or measured speed.
    /// Rejects incompatible modes using sustained speed and a minimum flight distance.
    static func tripMode(googleMode: TransportMode?, probability: Double?, samples: [GeoSample],
                         distance: Double? = nil, duration: TimeInterval? = nil, timingIsObserved: Bool = true,
                         context: ClassifierContext = ClassifierContext()) -> (mode: TransportMode, confidence: Double) {
        let features = SegmentFeatures.compute(samples)
        let seconds = duration ?? features.duration
        let traveled = max(features.distance, distance ?? 0)
        let lowerBoundDistance = max(features.displacement, distance ?? 0)
        let sustained = seconds > 0 ? lowerBoundDistance / seconds : 0
        let speedReadings = samples.lazy.filter { $0.speed >= 0 }.count
        let dense = timingIsObserved && samples.count >= 6 && features.duration > 0 &&
            features.duration / Double(samples.count - 1) <= 20 && features.gapFraction < 0.2
        let trustedSpeed = dense || speedReadings >= 5 ? max(sustained, features.medianSpeed) : sustained

        func possible(_ mode: TransportMode) -> Bool {
            switch mode {
            case .walking: return trustedSpeed <= 4.5
            case .running: return trustedSpeed <= 8.5
            case .cycling: return trustedSpeed <= 24
            case .lift: return trustedSpeed <= 12
            case .airplane: return traveled >= 3_000
            default: return true
            }
        }

        let scores = ActivityClassifier.scores(for: features, start: samples.first?.point,
                                               end: samples.last?.point, context: context)
        let label = googleMode.flatMap { $0 != .unknown && possible($0) ? $0 : nil }
        if let label, !dense && speedReadings < 5 {
            return (label, probability ?? 0.5)
        }
        var best = (mode: TransportMode.unknown, score: 0.12)
        var total = 0.0
        for mode in TransportMode.allCases where possible(mode) {
            let prior = mode == label ? 0.20 + 0.45 * (probability ?? 0.5) : 0
            let score = (scores[mode] ?? 0) + prior
            total += score
            if score > best.score { best = (mode, score) }
        }
        return (best.mode, total > 0 && best.score > 0.12 ? best.score / total : 0)
    }

    private static func unique(_ samples: ArraySlice<GeoSample>) -> [GeoSample] {
        var seen = Set<GeoPoint>()
        var result: [GeoSample] = []
        for sample in samples {
            if let last = result.last, last.timestamp != sample.timestamp { seen.removeAll(keepingCapacity: true) }
            if seen.insert(sample.point).inserted { result.append(sample) }
        }
        return result
    }

    private static func samples(for path: [PathPoint], start: Date, end: Date) -> [GeoSample] {
        guard !path.isEmpty else { return [] }
        let distances = Geo.cumulativeDistances(path.map(\.point))
        var times = [Date](repeating: start, count: path.count)
        var previous = 0
        if let time = path[0].time { times[0] = min(end, max(start, time)) }
        for i in path.indices.dropFirst() {
            guard let anchor = path[i].time ?? (i == path.count - 1 ? end : nil) else { continue }
            times[i] = min(end, max(times[previous], anchor))
            let span = distances[i] - distances[previous]
            for j in (previous + 1)..<i {
                let fraction = span > 0 ? (distances[j] - distances[previous]) / span
                    : Double(j - previous) / Double(i - previous)
                times[j] = times[previous].addingTimeInterval(times[i].timeIntervalSince(times[previous]) * fraction)
            }
            previous = i
        }
        return zip(path, times).map { entry, time in
            GeoSample(timestamp: time, latitude: entry.point.latitude, longitude: entry.point.longitude,
                      horizontalAccuracy: entry.accuracy ?? 30)
        }
    }
}
