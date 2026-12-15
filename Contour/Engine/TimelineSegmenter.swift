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
    /// Where the line ends when that is not its last fix: where a silence at the end of the leg came back up
    /// (a leg without fixes is all silence), or the place an unrecorded arrival ended at.
    var leadOut: GeoPoint?
    /// "Chairlift" or "Gondola" for lift legs.
    var detail: String?
    /// The line crosses a silence with no fixes; `estimatedDistance` is how much of `stats.distance` that is.
    var hasEstimatedSegments = false
    var estimatedDistance = 0.0
    /// Other likely modes, best first (the decoder's ranking), for the one-tap mode strip.
    var modeCandidates: [TransportMode] = []
    /// A named transit line ("Odakyu Line") matched against the bundled corridor index.
    var routeName: String?
    var routeConfidence = 0.0
}

struct SegmenterConfig: Sendable {
    /// A fix this close to the stay's centre (plus half its accuracy) joins the stay.
    var visitRadius = 75.0
    /// Hysteresis: a still fix out to this much further than `visitRadius` keeps the stay alive without moving its
    /// centre, and a stay only ends once fixes have been outside for `exitDwell` and two fixes in a row. A moving
    /// fix (walking out of the door) ends it at the visit radius.
    var exitMargin = 40.0
    var exitDwell: TimeInterval = 45
    var minimumVisitDuration: TimeInterval = 4 * 60
    /// After a silent gap of `silentGapDuration`, a fix this close still counts as the same stay.
    var silentGapStayDistance = 250.0
    var silentGapDuration: TimeInterval = 300
    /// A silence at least this long, covered at no more than `silentStaySpeed`, was spent somewhere: it is a stay
    /// at the last fix before it, never a walk.
    var silentStayDuration: TimeInterval = 15 * 60
    var silentStaySpeed = 0.5
    var mergeVisitDistance = 120.0
    var mergeTripMaxDuration: TimeInterval = 150
    var mergeTripMaxDistance = 220.0
    /// Two stays at one place merge when everything between them stayed this close and showed no movement
    /// (indoor GPS drift, however long it wandered).
    var driftExcursionDistance = 250.0
    /// A trip that covers less than this, or lasts less than `ghostTripDuration` near a visit, is GPS drift: its
    /// fixes are folded into the neighbouring visit.
    var ghostTripDistance = 25.0
    var ghostTripDuration: TimeInterval = 30
    /// A silence at a stay boundary longer than this and further than `gapLegMinimumDistance` gets a leg of its
    /// own: a transit or flight leg when it was covered faster than `gapLegMinimumSpeed`, otherwise a short
    /// estimated connector (the move happened at some point in the silence).
    ///
    /// The distances form a ladder on purpose (EP-20), each step asking more of a silence:
    /// - 200 m: drawn as an estimated stretch of a trip (`EstimatedGaps.minimumDistance`).
    /// - 250 m: a leg of its own at a stay boundary (`gapLegMinimumDistance`).
    /// - 500 m: a ride with a mode of its own, subway or train from stations at both ends
    ///   (`ActivityClassifier.silentRideDistance`, and `TransitNetwork.match(silentFrom:to:)` for its line).
    /// So a 250–500 m hop becomes a leg but never a named subway ride: two stops that close are walked.
    var gapLegMinimumDistance = 250.0
    var gapLegMinimumDuration: TimeInterval = 90
    var gapLegMinimumSpeed = 1.6
    /// When a silence shows no sign of when the move happened, it is assumed to take its distance at this speed.
    var assumedTravelSpeed = 8.0
    /// A boundary with a silence at least this long is placed by estimate (when the person probably left or
    /// arrived), not at the next fix.
    var boundarySilence: TimeInterval = 120
    var maximumAccuracy = 250.0
    /// Fixes at or below this speed (m/s) count as standing still when trimming a stay.
    var slowSpeed = 0.8
    /// ...unless CoreMotion is confident the person is walking or riding and the fix moves faster than this
    /// (above Doppler noise): a stroll at 0.4 m/s is movement, not eight short visits.
    var hintedSpeed = 0.3
    /// After a stretch turned out not to be a stay, the next attempt starts at least this much later.
    var retryInterval: TimeInterval = 15
    /// A stay does not travel: when its first, middle and last thirds lie in a row with the outer two further
    /// apart than this (metres), it is slow steady movement that the stay's centre followed.
    var travelDistance = 60.0
}

/// Turns a day of fixes into stationary visits and moving trips, and splits trips by transport mode.
enum TimelineSegmenter {
    struct StayRange: Equatable { var start: Int; var end: Int }

    static func segment(_ input: [GeoSample], config: SegmenterConfig = SegmenterConfig(),
                        context: ClassifierContext = ClassifierContext()) -> [SegmentDraft] {
        // Fixes without a real place (a NaN from a broken import) are left out like hopelessly vague ones.
        let samples = input
            .filter { $0.hasValidPosition && $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= config.maximumAccuracy }
            .sorted { $0.timestamp < $1.timestamp }
        guard !samples.isEmpty else { return [] }

        let detected = addSilentStays(detectStays(samples, config), samples, config)
        let stays = mergeStays(detected, samples, config)
        var drafts: [SegmentDraft] = []
        var cursor = 0
        for stay in stays {
            if stay.start > cursor {
                drafts += tripDrafts(Array(samples[cursor..<stay.start]), context: context)
            }
            drafts.append(visitDraft(Array(samples[stay.start...stay.end])))
            cursor = stay.end + 1
        }
        if cursor < samples.count {
            drafts += tripDrafts(Array(samples[cursor...]), context: context)
        }
        drafts = mergeAdjacentVisits(foldGhostTrips(drafts, config), config)
        var out = stitch(insertBoundaryGaps(drafts, config: config, context: context), config: config)
        // Stitching can shrink a trip to nothing; fold again so no 0 s / 0 m trip survives.
        let refolded = mergeAdjacentVisits(foldGhostTrips(out, config), config)
        if refolded.count != out.count { out = stitch(refolded, config: config) }
        return nameLines(out, context: context)
    }

    /// The line each transit trip rode (issue #9), from the bundled network: shown only above a confidence
    /// threshold, so a wrong name is never shown. A confident match also settles train against subway.
    /// Geometry alone never names a recorded ride: the mode must be confident, or the ride must have stopped at
    /// that line's stations, because a road beside the track fits the track just as well.
    static func nameLines(_ drafts: [SegmentDraft], context: ClassifierContext, threshold: Double = 0.6,
                          nameConfidence: Double = 0.45) -> [SegmentDraft] {
        guard let network = context.transit, !network.isEmpty else { return drafts }
        return drafts.map { d in
            guard d.kind == .trip, d.mode.isTransit else { return d }
            var points = d.samples.map(\.point)
            if let l = d.leadIn { points.insert(l, at: 0) }
            if let o = d.leadOut { points.append(o) }
            let found = d.samples.isEmpty
                ? d.leadIn.flatMap { a in d.leadOut.flatMap { b in network.match(silentFrom: a, to: b) } }
                : network.match(points: points, mode: d.mode, stops: TransitNetwork.stops(in: d.samples))
            guard let match = found, match.confidence >= threshold else { return d }
            if let first = d.samples.first, let last = d.samples.last, d.confidence < nameConfidence {
                let stops = TransitNetwork.stops(in: d.samples)
                guard network.serves(lineID: match.lineID, stops: stops, from: first.point, to: last.point)
                else { return d }
            }
            var named = d
            named.routeName = match.name
            named.routeConfidence = match.confidence
            if match.confidence >= 0.75, d.mode != .bus, match.kind.mode != .bus { named.mode = match.kind.mode }
            if d.samples.isEmpty, let a = d.leadIn, let b = d.leadOut,
               let track = network.path(on: match.lineID, from: a, to: b) {
                // A silent leg follows the track instead of a straight line: its length is the ride's.
                named.stats.distance = Geo.pathLength(track)
                named.estimatedDistance = named.stats.distance
            }
            return named
        }
    }

    // MARK: Stays

    /// Whether a fix shows the person moving (Doppler speed or CoreMotion), as opposed to drifting.
    static func isMoving(_ s: GeoSample, _ c: SegmenterConfig) -> Bool {
        if s.speed > c.slowSpeed && s.motion != .stationary { return true }
        return [.walking, .running, .cycling, .automotive].contains(s.motion) && s.motionConfidence >= 0.5
            && s.speed != 0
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
            var outsideSince: Date?
            var k = i + 1
            while k < n {
                let (x, y) = proj.project(s[k].point)
                let d = hypot(x - cx, y - cy)
                let gap = s[k].timestamp.timeIntervalSince(s[k - 1].timestamp)
                var entry = c.visitRadius + min(s[k].horizontalAccuracy, 100) * 0.5
                var exit = entry + c.exitMargin
                if gap >= c.silentGapDuration {
                    entry = max(entry, c.silentGapStayDistance)
                    exit = max(exit, entry)
                }
                let moving = isMoving(s[k], c)
                if d <= entry {
                    sumX += x
                    sumY += y
                    count += 1
                    cx = sumX / count
                    cy = sumY / count
                    lastInside = k
                    misses = 0
                    outsideSince = nil
                } else if d <= exit && !moving {
                    // Drift in the hysteresis band keeps the stay alive but does not pull its centre.
                    lastInside = k
                    misses = 0
                    outsideSince = nil
                } else {
                    misses += 1
                    let since = outsideSince ?? s[k].timestamp
                    outsideSince = since
                    if misses >= 2 && (moving || s[k].timestamp.timeIntervalSince(since) >= c.exitDwell) { break }
                }
                k += 1
            }
            if s[lastInside].timestamp.timeIntervalSince(s[i].timestamp) >= c.minimumVisitDuration,
               let stay = trimmedStay(s, i, lastInside, c) {
                stays.append(stay)
                i = stay.end + 1
            } else {
                // A stay starts at a still fix, so the next candidate is the next one of those, a moment later:
                // trying every fix of a long stretch that is no stay costs the square of its length.
                let after = s[i].timestamp.addingTimeInterval(c.retryInterval)
                i += 1
                while i < n, !isStill(s[i], c) || s[i].timestamp < after { i += 1 }
            }
        }
        return stays
    }

    /// A long silence covered at less than walking pace was spent somewhere, even when too few fixes came
    /// before it to make a stay (the phone went to sleep soon after arriving): it becomes a stay at the fixes
    /// just before it, so the night is a visit, never an eleven-hour walk.
    static func addSilentStays(_ stays: [StayRange], _ s: [GeoSample], _ c: SegmenterConfig) -> [StayRange] {
        guard s.count > 1 else { return stays }
        var out = stays
        for k in 1..<s.count {
            let gap = s[k].timestamp.timeIntervalSince(s[k - 1].timestamp)
            guard gap >= c.silentStayDuration, Geo.distance(s[k - 1], s[k]) / gap <= c.silentStaySpeed else { continue }
            // Already a stay across it, ending at its start (stitching extends it) or starting at its end
            // (stitching moves its start back to the estimated arrival).
            if out.contains(where: { ($0.start <= k - 1 && $0.end >= k - 1) || $0.start == k }) { continue }
            var j = k - 1
            while j > 0, Geo.distance(s[j - 1], s[k - 1]) <= c.visitRadius, s[j - 1].speed <= c.slowSpeed,
                  !out.contains(where: { $0.end == j - 1 }) {
                j -= 1
            }
            out.append(StayRange(start: j, end: k - 1))
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Whether a fix shows the person standing still: slow, and CoreMotion does not say otherwise.
    static func isStill(_ s: GeoSample, _ c: SegmenterConfig) -> Bool {
        guard s.speed <= c.slowSpeed else { return false }
        let hinted = [.walking, .running, .cycling, .automotive].contains(s.motion) && s.motionConfidence >= 0.5
        return !(hinted && s.speed > c.hintedSpeed)
    }

    /// The walk in and the walk out belong to the trips: a stay runs from its first to its last still fix,
    /// it must hold enough standing-still time to be a visit at all, and it must not have travelled.
    static func trimmedStay(_ s: [GeoSample], _ a: Int, _ b: Int, _ c: SegmenterConfig) -> StayRange? {
        var f = a, l = b
        while f < l && !settles(s, f, toward: 1, within: a...b, c) { f += 1 }
        while l > f && !settles(s, l, toward: -1, within: a...b, c) { l -= 1 }
        guard l > f else { return nil }
        var slow = 0.0
        for k in f..<l where isStill(s[k], c) {
            slow += s[k + 1].timestamp.timeIntervalSince(s[k].timestamp)
        }
        let span = s[l].timestamp.timeIntervalSince(s[f].timestamp)
        guard span >= c.minimumVisitDuration, slow >= c.minimumVisitDuration * 0.75 else { return nil }
        return travels(s, f, l, c) ? nil : StayRange(start: f, end: l)
    }

    /// Whether the stay can begin (`toward` 1) or end (-1) at fix `k`: it is still, and so are most of the fixes
    /// in the half minute on the stay's side of it. One slow reading in the middle of a walk does not hold the
    /// stay's edge out there.
    static func settles(_ s: [GeoSample], _ k: Int, toward step: Int, within range: ClosedRange<Int>,
                        _ c: SegmenterConfig) -> Bool {
        guard isStill(s[k], c) else { return false }
        var still = 0, all = 0
        var j = k
        while range.contains(j), abs(s[j].timestamp.timeIntervalSince(s[k].timestamp)) <= 30 {
            all += 1
            if isStill(s[j], c) { still += 1 }
            j += step
        }
        return 2 * still >= all
    }

    /// Slow steady movement (a stroll through a market, a steep climb) keeps every fix within the radius of a
    /// centre that follows it, so it would pass for a row of stays. A real stay drifts around one spot; this
    /// one makes progress: the centres of its first, middle and last thirds (by time) lie in a row, the outer
    /// two further apart than `travelDistance`.
    static func travels(_ s: [GeoSample], _ f: Int, _ l: Int, _ c: SegmenterConfig) -> Bool {
        let start = s[f].timestamp
        let third = s[l].timestamp.timeIntervalSince(start) / 3
        guard third > 0 else { return false }
        var sums = [(lat: Double, lon: Double, n: Double)](repeating: (0, 0, 0), count: 3)
        for k in f...l {
            let part = min(2, Int(s[k].timestamp.timeIntervalSince(start) / third))
            sums[part].lat += s[k].latitude
            sums[part].lon += s[k].longitude
            sums[part].n += 1
        }
        guard sums.allSatisfy({ $0.n > 0 }) else { return false }
        let centres = sums.map { GeoPoint($0.lat / $0.n, $0.lon / $0.n) }
        let reach = Geo.distance(centres[0], centres[2])
        guard reach > c.travelDistance else { return false }
        let first = Geo.distance(centres[0], centres[1]), second = Geo.distance(centres[1], centres[2])
        return first + second <= 1.25 * reach && min(first, second) >= 0.25 * reach
    }

    /// Two stays close together are one visit when only a short wander separates them, or when everything
    /// between them was drift: it stayed near the place and nothing in it showed movement.
    static func mergeStays(_ stays: [StayRange], _ s: [GeoSample], _ c: SegmenterConfig) -> [StayRange] {
        var out: [StayRange] = []
        for stay in stays {
            if let last = out.last {
                guard stay.start > last.end else {
                    out[out.count - 1].end = max(last.end, stay.end)
                    continue
                }
                let wander = s[stay.start].timestamp.timeIntervalSince(s[last.end].timestamp)
                let path = Geo.pathLength(s[last.end...stay.start].map(\.point))
                let a = Geo.weightedCentroid(Array(s[last.start...last.end]))
                let b = Geo.weightedCentroid(Array(s[stay.start...stay.end]))
                let between = Array(s[(last.end + 1)..<stay.start])
                if Geo.distance(a, b) < c.mergeVisitDistance
                    && (wander < c.mergeTripMaxDuration || path < c.mergeTripMaxDistance
                        || isDrift(between, around: Geo.interpolate(a, b, 0.5), c)) {
                    out[out.count - 1].end = stay.end
                    continue
                }
            }
            out.append(stay)
        }
        return out
    }

    /// Fixes that never went far from `center` and never showed the person moving.
    static func isDrift(_ fixes: [GeoSample], around center: GeoPoint, _ c: SegmenterConfig) -> Bool {
        guard fixes.allSatisfy({ Geo.distance($0.point, center) <= c.driftExcursionDistance }) else { return false }
        return !hasMovementEvidence(fixes, c)
    }

    /// Moving fixes for at least 30 s, or a stretch of 20 s or more covered at walking pace (net displacement,
    /// so GPS jitter between dense fixes does not count).
    static func hasMovementEvidence(_ fixes: [GeoSample], _ c: SegmenterConfig) -> Bool {
        guard fixes.count >= 2 else { return fixes.contains { isMoving($0, c) && $0.speed > 1.5 } }
        var movingTime = 0.0
        for k in 1..<fixes.count where isMoving(fixes[k], c) {
            let dt = fixes[k].timestamp.timeIntervalSince(fixes[k - 1].timestamp)
            if dt <= 30 { movingTime += dt }
        }
        if movingTime >= 30 { return true }
        var a = 0
        for b in 1..<fixes.count {
            while a < b && fixes[b].timestamp.timeIntervalSince(fixes[a].timestamp) > 60 { a += 1 }
            let dt = fixes[b].timestamp.timeIntervalSince(fixes[a].timestamp)
            guard dt >= 20 else { continue }
            // Consecutive fixes no more than 30 s apart: a real track, not two drifted fixes minutes apart.
            let dense = (a..<b).allSatisfy { fixes[$0 + 1].timestamp.timeIntervalSince(fixes[$0].timestamp) <= 30 }
            if dense && Geo.distance(fixes[a], fixes[b]) / dt >= 0.9 { return true }
        }
        return false
    }

    // MARK: Ghost trips and split visits

    /// A trip that goes nowhere next to a visit: under `ghostTripDistance` of path, or under
    /// `ghostTripDuration`, or every fix near the visit with no sign of movement.
    static func isGhost(_ trip: SegmentDraft, beside visit: SegmentDraft, _ c: SegmenterConfig) -> Bool {
        guard trip.kind == .trip, visit.kind == .visit, !trip.samples.isEmpty else { return false }
        let path = Geo.pathLength(trip.samples.map(\.point))
        let reach = trip.samples.map { Geo.distance($0.point, visit.center) }.max() ?? 0
        let duration = (trip.samples.last?.timestamp ?? trip.end).timeIntervalSince(trip.samples[0].timestamp)
        if path < c.ghostTripDistance && reach <= c.driftExcursionDistance { return true }
        if duration < c.ghostTripDuration && reach <= c.driftExcursionDistance
            && !trip.samples.contains(where: { isMoving($0, c) && $0.speed > 2.5 }) { return true }
        return reach <= visit.radius + c.visitRadius + c.exitMargin && !hasMovementEvidence(trip.samples, c)
    }

    /// Folds ghost trips into the visit beside them (the one before when both qualify).
    static func foldGhostTrips(_ drafts: [SegmentDraft], _ c: SegmenterConfig) -> [SegmentDraft] {
        guard drafts.contains(where: { $0.kind == .visit }) else { return drafts }
        var out: [SegmentDraft] = []
        var i = 0
        while i < drafts.count {
            let d = drafts[i]
            if d.kind == .trip, !d.samples.isEmpty {
                if let last = out.last, last.kind == .visit, isGhost(d, beside: last, c) {
                    out[out.count - 1].samples += d.samples
                    out[out.count - 1].end = max(last.end, d.end)
                    i += 1
                    continue
                }
                if i + 1 < drafts.count, drafts[i + 1].kind == .visit, isGhost(d, beside: drafts[i + 1], c) {
                    var next = drafts[i + 1]
                    next.samples = d.samples + next.samples
                    next.start = min(d.start, next.start)
                    out.append(next)
                    i += 2
                    continue
                }
            }
            out.append(d)
            i += 1
        }
        return out
    }

    /// Visits in a row at the same place (left next to each other once a ghost trip was folded) are one visit.
    static func mergeAdjacentVisits(_ drafts: [SegmentDraft], _ c: SegmenterConfig) -> [SegmentDraft] {
        var out: [SegmentDraft] = []
        for d in drafts {
            if let last = out.last, last.kind == .visit, d.kind == .visit,
               Geo.distance(last.center, d.center) <= max(c.mergeVisitDistance, min(200, 0.75 * (last.radius + d.radius))) {
                // The centre comes from the stays' own fixes, so folded drift does not pull it.
                var merged = visitDraft(last.samples + d.samples)
                let weight = Double(last.samples.count) / Double(max(1, last.samples.count + d.samples.count))
                merged.center = Geo.interpolate(d.center, last.center, weight)
                merged.start = min(last.start, d.start)
                merged.end = max(last.end, d.end)
                out[out.count - 1] = merged
                continue
            }
            out.append(d)
        }
        return out
    }

    // MARK: Silences at stay boundaries

    /// A silence next to a stay that covers real distance becomes a leg of its own: a transit or flight leg when
    /// it was covered fast enough, otherwise a short estimated connector, so the silence itself stays a visit.
    static func insertBoundaryGaps(_ drafts: [SegmentDraft], config: SegmenterConfig,
                                   context: ClassifierContext) -> [SegmentDraft] {
        var out: [SegmentDraft] = []
        for d in drafts {
            if let prev = out.last, let a = prev.samples.last, let b = d.samples.first,
               prev.kind == .visit || d.kind == .visit {
                let dt = b.timestamp.timeIntervalSince(a.timestamp)
                if dt >= config.gapLegMinimumDuration, Geo.distance(a, b) >= config.gapLegMinimumDistance,
                   let leg = silentLeg(from: a, to: b, before: prev, after: d, config: config, context: context) {
                    out.append(leg)
                }
            }
            out.append(d)
        }
        return out
    }

    static func silentLeg(from a: GeoSample, to b: GeoSample, before prev: SegmentDraft, after next: SegmentDraft,
                          config c: SegmenterConfig, context: ClassifierContext) -> SegmentDraft? {
        let dt = b.timestamp.timeIntervalSince(a.timestamp)
        let distance = Geo.distance(a, b)
        let speed = distance / dt
        let surrounding = Array(prev.samples.suffix(32)) + Array(next.samples.prefix(8))
        let cadence = ModeTrack(surrounding).typicalInterval
        // Dense fixes around a hole: the hole is real (a tunnel, a suspended app), not a sparse recording.
        let corroborated = cadence > 0 && cadence <= 25 && dt >= 6 * cadence
        let motion = [a, b].contains { isMoving($0, c) }
        // A train is boarded on foot. Directly beside a ride of another kind (a hole at the start of a bike ride
        // along the tracks) the silence is not a train: it is that ride when its speed fits, else unexplained.
        let rides: [TransportMode] = [.cycling, .running, .driving, .bus]
        let beside = [prev, next].first { $0.kind == .trip && !$0.samples.isEmpty && rides.contains($0.mode) }
        func settled(_ mode: TransportMode) -> TransportMode {
            guard let ride = beside?.mode, mode == .unknown || mode == .train || mode == .subway else { return mode }
            return ModeDecoder.plausible(ride, implied: speed, p85: 0, distance: distance) ? ride : .unknown
        }
        if let found = ActivityClassifier.silentMode(distance: distance, duration: dt, start: a.point, end: b.point,
                                                     context: context),
           found == .airplane || corroborated || motion {
            let mode = settled(found)
            return gapLeg(from: a, to: b, mode: mode, confidence: mode == found ? 0.35 : mode == .unknown ? 0 : 0.2)
        }
        if speed >= c.gapLegMinimumSpeed && (corroborated || motion || speed >= 4) {
            let found = ActivityClassifier.impliedMode(distance: distance, duration: dt, start: a.point, end: b.point,
                                                       context: context)
            let mode = settled(found)
            return gapLeg(from: a, to: b, mode: mode, confidence: mode == .unknown ? 0 : mode == found ? 0.3 : 0.2)
        }
        // Slow, beside a trip that could have covered the hop itself within 20 minutes: no leg, the trip's
        // estimated start or end takes it (stitching moves the boundary).
        if prev.kind == .visit, next.kind == .trip, distance / max(1, typicalSpeed(next.samples)) <= 20 * 60 { return nil }
        if prev.kind == .trip, next.kind == .visit, distance / max(1, typicalSpeed(prev.samples)) <= 20 * 60 { return nil }
        // Slow: most of the silence was spent at a place. Nothing says when the move happened, so it is put
        // next to the stay's far side at a typical city speed, as an estimated connector of unknown mode.
        let travel = min(dt / 2, max(60, distance / c.assumedTravelSpeed))
        let start = prev.kind == .visit ? b.timestamp.addingTimeInterval(-travel) : a.timestamp
        var leg = gapLeg(from: a, to: b, mode: .unknown, confidence: 0)
        leg.start = start
        leg.end = start.addingTimeInterval(travel)
        return leg
    }

    static func gapLeg(from a: GeoSample, to b: GeoSample, mode: TransportMode, confidence: Double = 0.35) -> SegmentDraft {
        // Starts just after the last fix before the silence, so that fix stays with the item it belongs to.
        let start = a.timestamp.addingTimeInterval(min(1, b.timestamp.timeIntervalSince(a.timestamp) / 2))
        return SegmentDraft(kind: .trip, mode: mode, start: start, end: b.timestamp, samples: [],
                     center: Geo.interpolate(a.point, b.point, 0.5), radius: 0,
                     confidence: confidence, leadIn: a.point, leadOut: b.point, hasEstimatedSegments: true,
                     estimatedDistance: Geo.distance(a, b))
    }

    // MARK: Stitching

    /// Makes the timeline continuous (each item ends where the next begins) and fills in lead-ins and stats.
    ///
    /// Where a silence sits between a stay and a trip, the boundary is the estimated moment of leaving or
    /// arriving (the trip's own speed over the hop), not the next fix, so the silence goes to the visit: an
    /// evening walk home that stopped recording does not become a walk lasting all night.
    static func stitch(_ input: [SegmentDraft], config c: SegmenterConfig = SegmenterConfig()) -> [SegmentDraft] {
        var drafts = mergeSameModeTrips(input)
        guard !drafts.isEmpty else { return drafts }
        for i in 0..<(drafts.count - 1) {
            let boundary = max(drafts[i].start, self.boundary(drafts[i], drafts[i + 1], c))
            drafts[i].end = boundary
            drafts[i + 1].start = boundary
            if drafts[i + 1].end < boundary { drafts[i + 1].end = boundary }
            if drafts[i].kind == .trip, !drafts[i].samples.isEmpty, drafts[i + 1].kind == .visit,
               let last = drafts[i].samples.last,
               drafts[i + 1].start.timeIntervalSince(last.timestamp) >= c.boundarySilence,
               Geo.distance(last.point, drafts[i + 1].center) >= EstimatedGaps.minimumDistance {
                // The arrival was not recorded: the line ends at the place, as an estimated stretch.
                drafts[i].leadOut = drafts[i + 1].center
            }
        }
        for i in drafts.indices {
            if i > 0 {
                let prev = drafts[i - 1]
                drafts[i].leadIn = prev.kind == .visit
                    ? prev.center : prev.leadOut ?? prev.samples.last?.point ?? prev.leadIn
            }
            let isTrip = drafts[i].kind == .trip
            let lead = isTrip ? drafts[i].leadIn : nil
            let out = isTrip ? drafts[i].leadOut : nil
            drafts[i].stats = ItemStats.compute(samples: drafts[i].samples, start: drafts[i].start,
                                                end: drafts[i].end, leadIn: lead, leadOut: out, isVisit: !isTrip)
            if isTrip {
                let line = EstimatedGaps.line(samples: drafts[i].samples, start: drafts[i].start, end: drafts[i].end,
                                              leadIn: lead, leadOut: out)
                let all = drafts[i].samples.isEmpty
                drafts[i].estimatedDistance = EstimatedGaps.estimatedDistance(
                    points: line.points, times: line.times, hasLeadIn: lead != nil,
                    hasLeadOut: out != nil && !all, allEstimated: all)
                drafts[i].hasEstimatedSegments = all || drafts[i].estimatedDistance > 0
                drafts[i].center = Geo.point(along: line.points, at: 0.5) ?? drafts[i].center
            }
        }
        return drafts
    }

    /// When item `a` ends and `b` begins.
    static func boundary(_ a: SegmentDraft, _ b: SegmentDraft, _ c: SegmenterConfig) -> Date {
        if a.samples.isEmpty && a.kind == .trip { return a.end }
        if b.samples.isEmpty && b.kind == .trip { return b.start }
        guard let last = a.samples.last, let first = b.samples.first else { return b.start }
        let silence = first.timestamp.timeIntervalSince(last.timestamp)
        guard silence >= c.boundarySilence else { return b.start }
        // Always strictly after the last fix of `a`, so each fix keeps its item.
        if a.kind == .visit && b.kind == .trip {
            let hop = Geo.distance(a.center, first.point)
            let travel = min(silence / 2, hop / max(1, typicalSpeed(b.samples)))
            return max(last.timestamp.addingTimeInterval(1), first.timestamp.addingTimeInterval(-travel))
        }
        if a.kind == .trip && b.kind == .visit {
            let hop = Geo.distance(last.point, b.center)
            let travel = min(silence / 2, hop / max(1, typicalSpeed(a.samples)))
            return min(first.timestamp, last.timestamp.addingTimeInterval(max(1, travel)))
        }
        return b.start
    }

    /// Median Doppler speed while moving, or the implied speed between fixes when there is none.
    static func typicalSpeed(_ samples: [GeoSample]) -> Double {
        let moving = samples.map(\.speed).filter { $0 > 0.5 }
        if moving.count >= 3 { return Stats.median(moving) }
        guard let a = samples.first, let b = samples.last, b.timestamp > a.timestamp else { return 1.3 }
        return max(1.3, Geo.pathLength(samples.map(\.point)) / b.timestamp.timeIntervalSince(a.timestamp))
    }

    // MARK: Drafts

    static func visitDraft(_ samples: [GeoSample]) -> SegmentDraft {
        let center = Geo.weightedCentroid(samples)
        let radius = Stats.clamp(Geo.radius(of: samples.map(\.point), around: center), 15, 250)
        return SegmentDraft(kind: .visit, mode: .unknown, start: samples.first!.timestamp,
                            end: samples.last!.timestamp, samples: samples, center: center,
                            radius: radius, confidence: 1)
    }

    static func tripDrafts(_ samples: [GeoSample], context: ClassifierContext) -> [SegmentDraft] {
        guard !samples.isEmpty else { return [] }
        if let cached = context.decoderCache?.drafts(for: samples) { return cached }
        let drafts = decodedTrips(samples, context: context)
        context.decoderCache?.store(drafts: drafts, for: samples)
        return drafts
    }

    private static func decodedTrips(_ samples: [GeoSample], context: ClassifierContext) -> [SegmentDraft] {
        let skiSegments = SkiAnalyzer.segment(samples)
        if SkiAnalyzer.looksLikeSkiing(skiSegments) {
            return skiLegs(samples, skiSegments)
        }
        return ModeDecoder.decode(samples, context: context).map { leg in
            var d: SegmentDraft
            if leg.range.isEmpty, let entry = leg.entry, let exit = leg.exit {
                // One silence between two fixes its neighbours own: a leg without fixes, like a boundary gap.
                d = gapLeg(from: samples[entry], to: samples[exit], mode: leg.mode, confidence: leg.confidence)
            } else {
                d = tripDraft(Array(samples[leg.range]), mode: leg.mode, confidence: leg.confidence)
                if let entry = leg.entry {
                    // It starts at the silence, just after the fix before it (which the previous leg keeps).
                    let silence = d.start.timeIntervalSince(samples[entry].timestamp)
                    d.start = samples[entry].timestamp.addingTimeInterval(min(1, silence / 2))
                }
                if let exit = leg.exit {
                    d.leadOut = samples[exit].point
                    d.end = samples[exit].timestamp
                }
            }
            d.modeCandidates = leg.candidates
            return d
        }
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

    /// Neighbouring trips with the same mode are one trip (except ski legs, where each run counts). A leg without
    /// fixes joins a neighbour of its mode too: the silence becomes an estimated stretch of that trip.
    static func mergeSameModeTrips(_ drafts: [SegmentDraft]) -> [SegmentDraft] {
        var out: [SegmentDraft] = []
        for d in drafts {
            guard var last = out.last, last.kind == .trip, d.kind == .trip, last.mode == d.mode, !d.mode.isSki,
                  !(last.samples.isEmpty && d.samples.isEmpty) else {
                out.append(d)
                continue
            }
            if last.samples.isEmpty {
                // The silence leads into the trip: the trip starts where the silence did.
                var merged = d
                merged.start = last.start
                merged.confidence = d.confidence
                out[out.count - 1] = merged
                continue
            }
            if !d.samples.isEmpty { last.confidence = (last.confidence + d.confidence) / 2 }
            last.samples += d.samples
            last.end = d.end
            // The line ends where the later part ends.
            last.leadOut = d.leadOut
            var seen = Set<TransportMode>()
            last.modeCandidates = (last.modeCandidates + d.modeCandidates).filter { seen.insert($0).inserted }
            out[out.count - 1] = last
        }
        return out
    }
}
