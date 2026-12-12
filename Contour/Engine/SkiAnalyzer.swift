import Foundation

/// One leg of a ski day.
struct SkiSegment: Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case run, lift, other }

    var kind: Kind
    /// Indices into the samples the analyzer was given.
    var start: Int
    var end: Int
    var verticalDrop: Double = 0
    var verticalGain: Double = 0
    var distance: Double = 0
    var maxSpeed: Double = 0
    var averageSpeed: Double = 0
    var duration: TimeInterval = 0
}

struct SkiDaySummary: Codable, Equatable, Sendable {
    var runs = 0
    var lifts = 0
    var verticalDrop: Double = 0
    var maxSpeed: Double = 0
    var skiDistance: Double = 0
    var skiTime: TimeInterval = 0
    var liftTime: TimeInterval = 0
    var topAltitude: Double = 0
}

/// Splits mountain movement into ski runs and lift rides from the altitude profile.
///
/// Altitude is smoothed, then cut at its turning points (a zig-zag with a 25 m threshold). Falling legs at ski speed
/// are runs; rising legs that are steep, straight and steady are lifts (the queue before a lift is trimmed off).
enum SkiAnalyzer {
    static let turnThreshold = 25.0

    /// Lifts slower than this are chairlifts, faster ones gondolas or trams.
    static let gondolaSpeed = 3.6

    static func smoothedAltitudes(_ samples: [GeoSample], halfWindow: TimeInterval = 10) -> [Double] {
        guard !samples.isEmpty else { return [] }
        var out = [Double](repeating: 0, count: samples.count)
        var lo = 0, hi = 0
        var sum = samples[0].altitude
        for i in samples.indices {
            let t = samples[i].timestamp
            while hi + 1 < samples.count && samples[hi + 1].timestamp.timeIntervalSince(t) <= halfWindow {
                hi += 1
                sum += samples[hi].altitude
            }
            while lo < i && t.timeIntervalSince(samples[lo].timestamp) > halfWindow {
                sum -= samples[lo].altitude
                lo += 1
            }
            out[i] = sum / Double(hi - lo + 1)
        }
        return out
    }

    /// Indices where the altitude turns from climbing to falling or back, including both ends.
    static func turningPoints(_ altitude: [Double], threshold: Double = turnThreshold) -> [Int] {
        guard altitude.count > 1 else { return altitude.isEmpty ? [] : [0] }
        var points = [0]
        var trend = 0
        var minIndex = 0, maxIndex = 0
        var candidate = 0
        for i in 1..<altitude.count {
            let a = altitude[i]
            switch trend {
            case 0:
                if a < altitude[minIndex] { minIndex = i }
                if a > altitude[maxIndex] { maxIndex = i }
                if a - altitude[minIndex] >= threshold {
                    if minIndex != 0 { points.append(minIndex) }
                    trend = 1
                    candidate = i
                } else if altitude[maxIndex] - a >= threshold {
                    if maxIndex != 0 { points.append(maxIndex) }
                    trend = -1
                    candidate = i
                }
            case 1:
                if a >= altitude[candidate] {
                    candidate = i
                } else if altitude[candidate] - a >= threshold {
                    points.append(candidate)
                    trend = -1
                    candidate = i
                }
            default:
                if a <= altitude[candidate] {
                    candidate = i
                } else if a - altitude[candidate] >= threshold {
                    points.append(candidate)
                    trend = 1
                    candidate = i
                }
            }
        }
        if trend != 0 && candidate != points.last && candidate != altitude.count - 1 { points.append(candidate) }
        if points.last != altitude.count - 1 { points.append(altitude.count - 1) }
        return points
    }

    static func segment(_ samples: [GeoSample]) -> [SkiSegment] {
        guard samples.count > 3 else { return [] }
        let alt = smoothedAltitudes(samples)
        let turns = turningPoints(alt)
        var segments: [SkiSegment] = []
        for k in 0..<(turns.count - 1) {
            let a = turns[k], b = turns[k + 1]
            guard b > a else { continue }
            let dz = alt[b] - alt[a]
            if dz <= -turnThreshold {
                // Standing at the top and the flat run-out at the bottom (queue, lunch) are not part of the run.
                // A flat end is one whose altitudes all sit inside a 6 m band (walking over to lunch included).
                var s0 = a, headLow = alt[a], headHigh = alt[a]
                while s0 < b - 1 {
                    let next = alt[s0 + 1]
                    if max(headHigh, next) - min(headLow, next) >= 6 { break }
                    headLow = min(headLow, next)
                    headHigh = max(headHigh, next)
                    s0 += 1
                }
                var e0 = b, tailLow = alt[b], tailHigh = alt[b]
                while e0 > s0 + 1 {
                    let prev = alt[e0 - 1]
                    if max(tailHigh, prev) - min(tailLow, prev) >= 6 { break }
                    tailLow = min(tailLow, prev)
                    tailHigh = max(tailHigh, prev)
                    e0 -= 1
                }
                if s0 > a + 1 { segments.append(measure(samples, alt, a, s0, kind: .other)) } else { s0 = a }
                var seg = measure(samples, alt, s0, e0, kind: .other)
                if seg.averageSpeed >= 2.0 && seg.maxSpeed >= 4 && seg.verticalDrop >= 30 { seg.kind = .run }
                segments.append(seg)
                if e0 < b - 1 { segments.append(measure(samples, alt, e0, b, kind: .other)) }
            } else if dz >= turnThreshold {
                // One climb can hold two lifts with a walk and a queue between them: cut at flat stretches.
                for part in climbParts(samples, alt, a, b) {
                    if part.flat {
                        segments.append(measure(samples, alt, part.start, part.end, kind: .other))
                    } else {
                        segments += liftCandidate(samples, alt, part.start, part.end)
                    }
                }
            } else {
                segments.append(measure(samples, alt, a, b, kind: .other))
            }
        }
        return mergeInterruptedRuns(segments, samples: samples, altitude: alt)
    }

    /// Splits a climbing stretch at flat parts that last 40 s or more (walking between lifts, queues).
    static func climbParts(_ samples: [GeoSample], _ alt: [Double], _ a: Int, _ b: Int)
        -> [(start: Int, end: Int, flat: Bool)] {
        var flat = [Bool](repeating: false, count: b - a + 1)
        var j = a
        for i in a...b {
            if j < i { j = i }
            while j < b && samples[j].timestamp.timeIntervalSince(samples[i].timestamp) < 12 { j += 1 }
            let dt = samples[j].timestamp.timeIntervalSince(samples[i].timestamp)
            let vz = dt > 0 ? (alt[j] - alt[i]) / dt : 0
            flat[i - a] = abs(vz) < 0.08
        }
        // Flat runs shorter than 40 s are just bumps in the climb.
        var parts: [(start: Int, end: Int, flat: Bool)] = []
        var i = a
        while i <= b {
            var k = i
            while k + 1 <= b && flat[k + 1 - a] == flat[i - a] { k += 1 }
            let isFlat = flat[i - a]
                && samples[k].timestamp.timeIntervalSince(samples[i].timestamp) >= 40
            if let last = parts.last, last.flat == isFlat {
                parts[parts.count - 1].end = k
            } else {
                parts.append((i, k, isFlat))
            }
            i = k + 1
        }
        // Make neighbouring parts share their boundary sample so the climb is measured end to end.
        for p in 1..<max(1, parts.count) where parts[p].start > parts[p - 1].end {
            parts[p].start = parts[p - 1].end
        }
        return parts.filter { $0.end > $0.start }
    }

    /// A climbing part is a lift when it is steep, straight and steady; the queue at its foot is trimmed off.
    static func liftCandidate(_ samples: [GeoSample], _ alt: [Double], _ a: Int, _ b: Int) -> [SkiSegment] {
        var out: [SkiSegment] = []
        var liftStart = a
        while liftStart < b - 1 && alt[liftStart + 1] - alt[a] < 3 { liftStart += 1 }
        liftStart = max(a, liftStart - 1)
        if liftStart > a + 1 { out.append(measure(samples, alt, a, liftStart, kind: .other)) }
        var seg = measure(samples, alt, liftStart, b, kind: .other)
        let displacement = Geo.distance(samples[liftStart].point, samples[b].point)
        let straight = seg.distance > 0 ? displacement / seg.distance : 0
        let grade = displacement > 0 ? seg.verticalGain / displacement : 0
        let speeds = samples[liftStart...b].map { max(0, $0.speed) }.filter { $0 > 0.4 }
        let mean = Stats.mean(speeds)
        let variation = mean > 0 ? Stats.standardDeviation(speeds) / mean : 1
        if seg.averageSpeed >= 0.8 && seg.averageSpeed <= 8 && straight >= 0.85 && grade >= 0.12
            && variation < 0.5 && seg.verticalGain >= 40 {
            seg.kind = .lift
        }
        out.append(seg)
        return out
    }

    /// A short stop in the middle of a run (or a few metres of climbing) should not split it in two.
    private static func mergeInterruptedRuns(_ input: [SkiSegment], samples: [GeoSample],
                                             altitude: [Double]) -> [SkiSegment] {
        var segs = input
        var i = 1
        while i < segs.count - 1 {
            let prev = segs[i - 1], mid = segs[i], next = segs[i + 1]
            if prev.kind == .run && next.kind == .run && mid.kind == .other && mid.duration < 120
                && mid.verticalGain < 30 {
                var merged = measure(samples, altitude, prev.start, next.end, kind: .run)
                merged.kind = .run
                segs.replaceSubrange((i - 1)...(i + 1), with: [merged])
            } else {
                i += 1
            }
        }
        return segs
    }

    private static func measure(_ samples: [GeoSample], _ alt: [Double], _ a: Int, _ b: Int,
                                kind: SkiSegment.Kind) -> SkiSegment {
        var seg = SkiSegment(kind: kind, start: a, end: b)
        let slice = Array(samples[a...b])
        seg.distance = Geo.pathLength(slice.map(\.point))
        seg.duration = slice.last!.timestamp.timeIntervalSince(slice.first!.timestamp)
        seg.averageSpeed = seg.duration > 0 ? seg.distance / seg.duration : 0
        let speeds = slice.map { max(0, $0.speed) }
        if speeds.count >= 3 {
            var filtered: [Double] = []
            for i in 1..<(speeds.count - 1) { filtered.append([speeds[i - 1], speeds[i], speeds[i + 1]].sorted()[1]) }
            seg.maxSpeed = filtered.max() ?? 0
        } else {
            seg.maxSpeed = speeds.max() ?? 0
        }
        let (gain, loss) = ItemStats.elevationChange(Array(alt[a...b]), threshold: 2)
        seg.verticalGain = gain
        seg.verticalDrop = loss
        return seg
    }

    static func looksLikeSkiing(_ segments: [SkiSegment]) -> Bool {
        let runs = segments.filter { $0.kind == .run }
        let lifts = segments.filter { $0.kind == .lift }
        let drop = runs.reduce(0) { $0 + $1.verticalDrop }
        return runs.count >= 2 && lifts.count >= 1 && drop >= 100
    }

    static func summary(of segments: [SkiSegment], samples: [GeoSample]) -> SkiDaySummary {
        var s = SkiDaySummary()
        for seg in segments {
            switch seg.kind {
            case .run:
                s.runs += 1
                s.verticalDrop += seg.verticalDrop
                s.maxSpeed = max(s.maxSpeed, seg.maxSpeed)
                s.skiDistance += seg.distance
                s.skiTime += seg.duration
            case .lift:
                s.lifts += 1
                s.liftTime += seg.duration
            case .other:
                break
            }
        }
        s.topAltitude = samples.map(\.altitude).max() ?? 0
        return s
    }

    static func liftName(averageSpeed: Double) -> String {
        averageSpeed >= gondolaSpeed ? "Gondola" : "Chairlift"
    }
}
