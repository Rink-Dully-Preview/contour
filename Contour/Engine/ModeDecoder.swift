import Foundation

/// Duration-constrained Viterbi over windows of the entire trip between stays.
enum ModeDecoder {
    struct Leg {
        /// The fixes the leg owns. Empty for a leg that is one silence between two fixes its neighbours own.
        let range: Range<Int>
        let mode: TransportMode
        let confidence: Double
        /// The other modes this stretch supports, best first, without `.unknown` (for the one-tap strip).
        var candidates: [TransportMode] = []
        /// The leg starts with a silence: the index of the last fix before it. That fix belongs to the leg
        /// before (it was recorded there, at the platform or the tunnel mouth), but this leg starts from it.
        var entry: Int?
        /// The leg ends with a silence: the index of the first fix after it, which the next leg owns. The leg's
        /// line and distance run on to that fix, so the hop is not booked to the next leg.
        var exit: Int?
    }

    fileprivate struct Frame {
        let start: Int
        let end: Int
        let duration: TimeInterval
        let scores: [TransportMode: Double]
        let confidenceLimit: Double
        /// One silence between two fixes, with nothing observed in it.
        let isGap: Bool
    }

    /// One leg as the Viterbi pass chose it, before fixes at silences are handed to the right owner.
    private struct Decoded {
        /// First fix of the first frame and last fix of the last frame (the next leg's first fix).
        let first: Int
        let last: Int
        let mode: TransportMode
        let confidence: Double
        /// Each mode's summed evidence over the leg, in the order of `modes`.
        let support: [Double]
        let startsWithGap: Bool
        let endsWithGap: Bool
        /// Every frame is a silence: the evidence says nothing about how the leg was travelled.
        let isSilent: Bool
    }

    private static let modes: [TransportMode] = [
        .walking, .running, .cycling, .driving, .bus, .train, .subway, .airplane, .unknown,
    ]
    /// What equal evidence falls back to, so a tie gives the same result on every run: the everyday modes in
    /// the order the one-tap strip offers them (`TransportMode.quickPicks`).
    private static let everyday: [TransportMode] = [.walking, .train, .cycling, .bus, .driving, .subway, .running]
    /// A silence carries no evidence, so its alternatives are offered in the order people ride through one.
    private static let silentRanking: [TransportMode] = [.subway, .train, .bus, .driving, .cycling, .running, .walking]

    static func decode(_ samples: [GeoSample], context: ClassifierContext) -> [Leg] {
        guard samples.count > 1 else {
            return samples.isEmpty ? [] : [Leg(range: 0..<1, mode: .unknown, confidence: 0)]
        }
        return refine(viterbi(samples, context: context), samples)
    }

    /// The decoded legs, with a ranked fallback where the evidence was weak: a leg that covers real ground is
    /// never left as `.unknown` (it takes the best-supported plausible mode at low confidence, so the row shows
    /// "Train ?" with the one-tap strip rather than "Trip"), and no leg keeps a mode its speed rules out
    /// (300 m in a minute is not a walk). `.unknown` stays only for short, genuinely ambiguous legs and for
    /// silences nothing explains.
    ///
    /// A leg is measured from its first fix to the first fix of the next leg, so a leg that is one silence has
    /// the silence's length and time, not the zero of the single fix before it.
    private static func refine(_ decoded: [Decoded], _ samples: [GeoSample]) -> [Leg] {
        var legs: [Leg] = []
        for (i, item) in decoded.enumerated() {
            let isLast = i == decoded.count - 1
            // The fix before a silence stays with the leg it was recorded in.
            let handsOver = i > 0 && item.startsWithGap
            let nextHandsOver = !isLast && decoded[i + 1].startsWithGap
            let lower = item.first + (handsOver ? 1 : 0)
            let upper = isLast || nextHandsOver ? item.last + 1 : item.last
            var leg = Leg(range: lower..<upper, mode: item.mode, confidence: item.confidence)
            leg.entry = handsOver ? item.first : nil
            leg.exit = !isLast && item.endsWithGap && !nextHandsOver ? item.last : nil

            let span = Array(samples[item.first...item.last])
            // Simplified first: the raw path length of jittery fixes can be several times the real distance.
            let distance = Geo.pathLength(Geo.simplify(span.map(\.point), tolerance: 15))
            let duration = span[span.count - 1].timestamp.timeIntervalSince(span[0].timestamp)
            let implied = duration > 0 ? distance / duration : 0
            // Doppler speeds of its own fixes; the fixes around a silence say nothing about the ride inside it.
            let speeds = item.isSilent ? [] : samples[leg.range].map(\.speed).filter { $0 >= 0 }
            let p85 = Stats.percentile(speeds, 0.85)
            let ranked = item.isSilent ? silentRanking : Self.ranked(item.support)
            let allowed = ranked.filter { Self.plausible($0, implied: implied, p85: p85, distance: distance) }
            leg.candidates = Array((allowed + ranked.filter { !allowed.contains($0) }).prefix(5))
            if item.mode == .unknown, !item.isSilent, distance >= 200, duration >= 45, let best = allowed.first {
                leg = Leg(range: leg.range, mode: best, confidence: min(0.3, item.confidence + 0.2),
                          candidates: leg.candidates, entry: leg.entry, exit: leg.exit)
            } else if item.mode != .unknown, !item.mode.isSki,
                      !Self.plausible(item.mode, implied: implied, p85: p85, distance: distance) {
                // A silence that cannot be what the decoder took it for is unexplained, not a guess.
                let fallback = item.isSilent ? TransportMode.unknown : allowed.first
                if let best = fallback {
                    leg = Leg(range: leg.range, mode: best, confidence: best == .unknown ? 0 : min(0.35, item.confidence),
                              candidates: leg.candidates, entry: leg.entry, exit: leg.exit)
                }
            }
            legs.append(leg)
        }
        // An unexplained silence inside a ride is most likely the ride going on (a road tunnel, an arcade): it
        // takes the mode of the leg before or after when its speed allows that, and is drawn as estimated.
        for (i, item) in decoded.enumerated() where item.isSilent && legs[i].mode == .unknown {
            let distance = Geo.distance(samples[item.first], samples[item.last])
            let duration = samples[item.last].timestamp.timeIntervalSince(samples[item.first].timestamp)
            guard duration > 0 else { continue }
            let neighbours = [i - 1, i + 1].filter { legs.indices.contains($0) && !decoded[$0].isSilent }
            let fits = neighbours.map { legs[$0].mode }.first { mode in
                mode != .unknown && !mode.isSki
                    && Self.plausible(mode, implied: distance / duration, p85: 0, distance: distance)
            }
            guard let mode = fits else { continue }
            legs[i] = Leg(range: legs[i].range, mode: mode, confidence: 0.2, candidates: legs[i].candidates,
                          entry: legs[i].entry, exit: legs[i].exit)
        }
        return legs
    }

    /// Modes by summed evidence, best first, without `.unknown`. Equal evidence (normal for sparse legs, where
    /// most modes sit on the floor) falls back to `everyday`, never to a dictionary's order.
    static func ranked(_ support: [Double]) -> [TransportMode] {
        let indices = modes.indices.filter { modes[$0] != .unknown }
        let rank = indices.map { everyday.firstIndex(of: modes[$0]) ?? everyday.count }
        let sorted = indices.sorted { a, b in
            support[a] != support[b] ? support[a] > support[b] : rank[a] < rank[b]
        }
        return sorted.map { modes[$0] }
    }

    /// Whether a leg's speeds allow a mode at all (generous bounds: GPS speed spikes are common). `p85` is the
    /// Doppler speed when the fixes have one (0 otherwise), `implied` the simplified distance over the duration.
    static func plausible(_ mode: TransportMode, implied: Double, p85: Double, distance: Double) -> Bool {
        let doppler = p85 > 0
        let fast = max(implied, doppler ? p85 * 0.8 : 0)
        switch mode {
        case .walking: return doppler ? p85 <= 3.3 : implied <= 2.5
        case .running: return doppler ? p85 >= 1.6 && p85 <= 7.5 : implied >= 1.4 && implied <= 6.5
        case .cycling: return doppler ? p85 <= 16 : implied <= 12
        case .driving, .bus: return fast >= 1.5 && implied <= 45
        case .train: return fast >= 2.5 && distance >= 400
        case .subway: return distance >= 400
        case .airplane: return implied >= 30 && distance >= 30_000
        case .skiing, .lift, .unknown: return true
        }
    }

    private static func viterbi(_ samples: [GeoSample], context: ClassifierContext) -> [Decoded] {
        let track = ModeTrack(samples)
        let frames = observations(track, context: context)
        let boundaries = [0.0] + frames.map { track.times[$0.end] }
        let width = modes.count
        var prefix = [Double](repeating: 0, count: (frames.count + 1) * width)
        for (i, frame) in frames.enumerated() {
            for (m, mode) in modes.enumerated() {
                let weight = Stats.clamp(frame.duration / 12, 0, 5)
                let evidence = log(0.04 + frame.scores[mode, default: 0])
                prefix[(i + 1) * width + m] = prefix[i * width + m] + weight * evidence
            }
        }

        struct Path {
            var score = -Double.infinity
            var start = 0
            var previous: Int?
        }

        // For each mode, maintain the best eligible start as the end moves right. Prefix sums let
        // a leg of any length be scored in constant time once its minimum duration has elapsed.
        var paths = [Path](repeating: Path(), count: prefix.count)
        var eligible = [Path](repeating: Path(), count: width)
        var cursor = [Int](repeating: 0, count: width)
        let transitions = modes.map { a in modes.map { b in transition(from: a, to: b) } }
        for end in 1...frames.count {
            for (m, mode) in modes.enumerated() {
                let minimum = min(minimumDuration(of: mode), boundaries.last!)
                while cursor[m] < end && boundaries[end] - boundaries[cursor[m]] >= minimum {
                    let start = cursor[m]
                    let offset = start * width
                    var candidate = Path(start: start)
                    if start == 0 {
                        candidate.score = 0
                    } else {
                        for previous in modes.indices {
                            let score = paths[offset + previous].score - transitions[previous][m]
                            if score > candidate.score {
                                candidate.score = score
                                candidate.previous = previous
                            }
                        }
                    }
                    candidate.score -= prefix[offset + m]
                    if candidate.score > eligible[m].score { eligible[m] = candidate }
                    cursor[m] += 1
                }
                var path = eligible[m]
                path.score += prefix[end * width + m]
                paths[end * width + m] = path
            }
        }

        var end = frames.count
        var current = modes.indices.max { paths[end * width + $0].score < paths[end * width + $1].score }
        var legs: [Decoded] = []
        while let m = current, end > 0 {
            let path = paths[end * width + m]
            let mode = modes[m]
            let elapsed = boundaries[end] - boundaries[path.start]
            let own = frames[path.start..<end]
            let confidence = own.reduce(0.0) { sum, frame in
                let confidence = ActivityClassifier.confidence(in: mode, scores: frame.scores, sparse: false)
                return sum + frame.duration * min(frame.confidenceLimit, confidence)
            } / max(1, elapsed)
            // Each mode's summed evidence over the leg, for the ranked fallback and the one-tap strip.
            let support = modes.indices.map { prefix[end * width + $0] - prefix[path.start * width + $0] }
            legs.append(Decoded(first: frames[path.start].start, last: frames[end - 1].end, mode: mode,
                                confidence: confidence, support: support,
                                startsWithGap: frames[path.start].isGap, endsWithGap: frames[end - 1].isGap,
                                isSilent: own.allSatisfy(\.isGap)))
            end = path.start
            current = path.previous
        }
        return legs.reversed()
    }

    /// Riding along a bundled rail line at vehicle speed supports the train over the car, bus and bicycle, in
    /// proportion to how much the ride behaves like a train (`railBehaviour`): roads run beside the tracks, so
    /// being near one is never enough on its own.
    static func applyCorridor(_ e: inout [TransportMode: Double], share: Double, speed: Double, behaviour: Double = 1) {
        guard share > 0.5, speed >= 4, behaviour > 0 else { return }
        let w = (share - 0.5) * 2 * behaviour
        e[.train, default: 0] = e[.train, default: 0] * (1 + 1.6 * w) + 0.35 * w
        e[.driving, default: 0] *= 1 - 0.45 * w
        e[.bus, default: 0] *= 1 - 0.45 * w
        e[.cycling, default: 0] *= 1 - 0.6 * w
    }

    /// How much a stretch behaves like a train, 0 to 1, from where it stood still: a train stops at stations,
    /// a car or a bus beside the track stops at lights and bus stops. With no stop in the stretch only a pace
    /// above street traffic counts (an express between stations). `isStation` says whether a point is at one.
    static func railBehaviour(_ route: SegmentFeatures, isStation: (GeoPoint) -> Bool) -> Double {
        guard !route.stopPoints.isEmpty else { return Stats.clamp((route.p85Speed - 15) / 5, 0, 1) }
        let atStations = route.stopPoints.filter(isStation).count
        let share = Double(atStations) / Double(route.stopPoints.count)
        // Squared: one light in front of a station must not make a drive half a train.
        return share * share
    }

    /// Remembered corrections for a frame (`bonus` per mode, at most `RouteMemory.maximumPrior`, fading with age).
    ///
    /// A road is shared by every mode, so a remembered road mode only multiplies its own evidence: it tips a
    /// close call (a bus that looked like a car) and cannot turn a bicycle or a car into a bus. A track is not
    /// shared: a remembered train leg is lifted past the car and the bus (never past a bicycle or a runner,
    /// whose own evidence stays ahead), because noisy fixes make a train look like a car far more often than a
    /// car runs along a remembered track. Where stations are known the lift shrinks with `railBehaviour`, so
    /// a drive that stops at lights beside the track stays a drive. Between two remembered modes the evidence
    /// still decides.
    static func applyRoutePrior(_ score: inout [TransportMode: Double], _ priors: [TransportMode: Double],
                                railBehaviour: Double = 1) {
        let original = score
        let roadVehicles: [TransportMode] = [.driving, .bus]
        let rival = roadVehicles.filter { priors[$0] == nil }.map { original[$0, default: 0] }.max() ?? 0
        for (mode, bonus) in priors {
            let own = original[mode, default: 0]
            var lifted = own * (1 + bonus)
            if mode == .train { lifted = max(lifted, rival * (0.6 + 0.9 * bonus) * railBehaviour) }
            score[mode] = lifted
        }
    }

    private static func minimumDuration(of mode: TransportMode) -> TimeInterval {
        switch mode {
        case .walking: return 25
        case .running, .cycling: return 45
        case .driving, .bus, .train: return 65
        case .subway: return 45
        case .airplane: return 120
        default: return 0
        }
    }

    private static func transition(from a: TransportMode, to b: TransportMode) -> Double {
        if a == b { return .infinity }
        if (a == .train && b == .subway) || (a == .subway && b == .train) { return 5 }
        let aVehicle = a.isMotorised || a == .cycling
        let bVehicle = b.isMotorised || b == .cycling
        // Foot transfers are observable. A missing or ambiguous interval alone is weak transfer evidence.
        if aVehicle && bVehicle { return .infinity }
        if a == .unknown || b == .unknown || (aVehicle && b == .running) || (bVehicle && a == .running) {
            return 7
        }
        return 3.5
    }

    private static func observations(_ track: ModeTrack, context: ClassifierContext) -> [Frame] {
        // The live recorder decodes the same growing journey every 45 s: frames whose inputs cannot have changed
        // since the last pass are taken over as they were (`Cache`), and the loop resumes after them.
        let reused = context.decoderCache?.frames(for: track)
        let times = track.times
        let samples = track.samples
        let sparse = track.typicalInterval > 25 || samples.count <= 2
        var stationCache: [GeoPoint: Double] = [:]
        var cachedContext = context
        if context.stationDistance != nil || context.transit != nil {
            cachedContext.stationDistance = { point in
                if let cached = stationCache[point] { return cached }
                let value = context.stationMeters(point) ?? .infinity
                stationCache[point] = value
                return value
            }
        }
        let prior = context.routePrior
        let stationsKnown = context.stationDistance != nil || context.transit != nil
        // Whether each fix runs along a rail track, worked out once per fix: route windows overlap heavily.
        var nearRail = [Int8](repeating: -1, count: samples.count)
        func railShare(_ low: Int, _ high: Int, _ network: TransitNetwork) -> Double {
            let step = max(1, (high - low + 1) / 40)
            var on = 0, n = 0
            for i in stride(from: low, through: high, by: step) {
                if nearRail[i] < 0 { nearRail[i] = network.isNearRail(samples[i].point, within: 30) ? 1 : 0 }
                on += Int(nearRail[i])
                n += 1
            }
            return n > 0 ? Double(on) / Double(n) : 0
        }
        var frames = reused?.frames ?? []
        var windows = reused?.windows ?? []
        var start = frames.last?.end ?? 0
        var routeLow = windows.last?.low ?? 0, routeHigh = windows.last?.high ?? 0
        let last = samples.count - 1
        while start < last {
            let gap = track.intervals[start] >= track.silenceThreshold
            var end = start + 1
            while end < last && !gap && times[end] - times[start] < 12
                && track.intervals[end] < track.silenceThreshold {
                end += 1
            }
            let duration = times[end] - times[start]
            let center = (times[start] + times[end]) / 2
            let radius = sparse ? 450.0 : 115.0
            while routeLow < start && times[routeLow + 1] < center - radius { routeLow += 1 }
            routeHigh = max(routeHigh, end)
            while routeHigh < last && times[routeHigh + 1] <= center + radius { routeHigh += 1 }

            var score: [TransportMode: Double]
            var confidenceLimit = sparse ? 0.35 : 1.0
            var localSpeed = 0.0
            var behaviour: Double?
            if gap {
                let mode = ActivityClassifier.silentMode(distance: Geo.distance(samples[start], samples[end]),
                                                         duration: duration, start: samples[start].point,
                                                         end: samples[end].point, context: cachedContext)
                if let mode {
                    score = [mode: 10, .unknown: 0.45]
                    confidenceLimit = min(confidenceLimit, 0.65)
                } else if track.tunnelCandidates.contains(start) {
                    score = [.subway: 3, .unknown: 0.9]
                    confidenceLimit = 0.35
                } else {
                    score = [.unknown: 1]
                }
            } else {
                let local = track.features(start...end)
                localSpeed = local.p85Speed
                let route = track.features(routeLow...routeHigh)
                let rail = ActivityClassifier.railSupport(route, start: samples[routeLow].point,
                                                          end: samples[routeHigh].point, context: cachedContext)
                var evidence = ActivityClassifier.evidence(local: local, route: route, nearRail: rail)
                // The longer window can contain both sides of a platform wait. Nearby slow motion
                // without automotive hints supports the access walk while the vehicle is stationary.
                if !sparse && local.p85Speed < 0.9 && route.share(.walking) > 0.16
                    && local.share(.automotive) < 0.12 {
                    evidence[.walking, default: 0] += 0.48
                }
                let tunnelNearby = route.tunnelFraction > 0.25 || (route.gapFraction > 0.35 && rail > 0.35)
                if !sparse && tunnelNearby && local.p85Speed < 12 {
                    let platform = local.p85Speed < 1 ? 2.0 : 0.65 + local.share(.automotive)
                    evidence[.subway, default: 0] += (1 - local.share(.walking)) * platform
                    if rail <= 0.35 { confidenceLimit = 0.35 }
                }
                // Unknown without station data: then nothing can be said about where the ride stopped.
                if stationsKnown {
                    behaviour = railBehaviour(route) { cachedContext.nearStation($0, within: 200) }
                }
                if let transit = context.transit, !transit.isEmpty {
                    let share = railShare(routeLow, routeHigh, transit)
                    applyCorridor(&evidence, share: share, speed: local.p85Speed, behaviour: behaviour ?? 1)
                }
                score = evidence
            }
            // A remembered correction for this stretch of road or rail (either direction).
            if gap, let remembered = context.silentRoutePrior {
                let speed = Geo.distance(samples[start], samples[end]) / max(1, duration)
                // The same silent hop as a leg the person named: nearly as good as two stations.
                for (mode, bonus) in remembered(samples[start].point, samples[end].point, speed) {
                    score[mode] = max(score[mode, default: 0], 3 * bonus)
                    confidenceLimit = min(confidenceLimit, 0.5)
                }
            } else if !gap, let prior {
                let priors = prior(samples[(start + end) / 2].point, localSpeed)
                applyRoutePrior(&score, priors, railBehaviour: behaviour ?? 1)
            }
            frames.append(Frame(start: start, end: end, duration: duration, scores: score,
                                confidenceLimit: confidenceLimit, isGap: gap))
            windows.append(Cache.Window(low: routeLow, high: routeHigh))
            start = end
        }
        context.decoderCache?.store(frames: frames, windows: windows, for: track)
        return frames
    }

    /// What the decoder worked out on the live recorder's previous passes, so the next pass over the same
    /// growing journey only decodes what is new (EP-15). The result is exactly what a fresh decode gives:
    ///
    /// - A frame is a function of the fixes from the piece's first fix to a little after its route window
    ///   (Doppler fallbacks look 7 s ahead, tunnel candidates pair silences up to about 460 s apart), and of the
    ///   piece's cadence and silence threshold. It is taken over only when the earlier piece is an exact prefix
    ///   of this one, both pieces share those two values, and its window ended `horizon` before the earlier
    ///   piece's newest fix.
    /// - A piece seen before with exactly the same fixes gets its earlier drafts back (`drafts(for:)`).
    ///
    /// One cache belongs to one classifier context: anything the context knows (stations, remembered routes)
    /// is part of every frame, so a changed context needs a new cache.
    final class Cache {
        struct Window: Equatable { let low: Int; let high: Int }

        private struct Entry {
            var samples: [GeoSample]
            var typicalInterval: TimeInterval
            var silenceThreshold: TimeInterval
            var frames: [Frame] = []
            var windows: [Window] = []
            var drafts: [SegmentDraft]?
        }

        /// How long after a frame's window the earlier piece must go on before the frame is final.
        static let horizon: TimeInterval = 600
        /// Pieces remembered (the trips of one open tail), the most recently used last.
        static let capacity = 16
        private var entries: [Entry] = []
        /// Tells caches apart for as long as anyone remembers one (an address can be reused).
        let id = UUID()
        private(set) var reusedFrames = 0
        private(set) var reusedPieces = 0

        init() {}

        private func index(of samples: [GeoSample]) -> Int? {
            guard let first = samples.first?.timestamp else { return nil }
            return entries.lastIndex { $0.samples.first?.timestamp == first }
        }

        private func touch(_ i: Int) {
            entries.append(entries.remove(at: i))
        }

        /// Drafts made before from exactly these fixes.
        func drafts(for samples: [GeoSample]) -> [SegmentDraft]? {
            guard let i = index(of: samples), let drafts = entries[i].drafts, entries[i].samples == samples
            else { return nil }
            touch(i)
            reusedPieces += 1
            return drafts
        }

        func store(drafts: [SegmentDraft], for samples: [GeoSample]) {
            if let i = index(of: samples), entries[i].samples == samples {
                entries[i].drafts = drafts
                return
            }
            // A piece the decoder never framed (a ski day, a single fix): its drafts only. NaN never matches,
            // so no frames are ever taken from it.
            insert(Entry(samples: samples, typicalInterval: .nan, silenceThreshold: .nan, drafts: drafts))
        }

        private func insert(_ entry: Entry) {
            if let i = index(of: entry.samples) { entries.remove(at: i) }
            entries.append(entry)
            if entries.count > Self.capacity { entries.removeFirst() }
        }

        fileprivate func frames(for track: ModeTrack) -> (frames: [Frame], windows: [Window])? {
            guard let i = index(of: track.samples) else { return nil }
            let entry = entries[i]
            let old = entry.samples
            guard entry.typicalInterval == track.typicalInterval, entry.silenceThreshold == track.silenceThreshold,
                  old.count <= track.samples.count, track.samples[..<old.count].elementsEqual(old),
                  let newest = old.last?.timestamp else { return nil }
            if old.count == track.samples.count {
                reusedFrames += entry.frames.count
                return (entry.frames, entry.windows)
            }
            // Frames are in time order, so the final ones are a prefix.
            let origin = old[0].timestamp
            let limit = newest.timeIntervalSince(origin) - Self.horizon
            var count = 0
            while count < entry.frames.count {
                let w = entry.windows[count]
                let reach = max(w.high, entry.frames[count].end)
                guard reach < old.count - 1, track.times[reach] <= limit else { break }
                count += 1
            }
            guard count > 0 else { return nil }
            reusedFrames += count
            return (Array(entry.frames.prefix(count)), Array(entry.windows.prefix(count)))
        }

        fileprivate func store(frames: [Frame], windows: [Window], for track: ModeTrack) {
            insert(Entry(samples: track.samples, typicalInterval: track.typicalInterval,
                         silenceThreshold: track.silenceThreshold, frames: frames, windows: windows))
        }
    }
}
