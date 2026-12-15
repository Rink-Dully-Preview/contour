import Foundation

/// Stretches of a trip's line that cross a silence: no fixes for a while between two real points (a tunnel, the
/// GPS asleep, the app suspended). They are drawn dashed, and `estimatedDistance` keeps them out of measured
/// numbers, so a missing stretch is visible instead of being a hole or a confident straight line.
enum EstimatedGaps {
    struct Run: Equatable, Sendable {
        /// Indices into the points, inclusive. An estimated run is exactly one step: its two real ends.
        var range: ClosedRange<Int>
        var isEstimated: Bool
    }

    /// A silence is at least this long, or this many times the track's usual fix interval.
    static let minimumSilence: TimeInterval = 45
    static let intervalFactor = 4.0
    /// ...and covers at least two minutes or 200 m (a 45 s pause at a light is not a gap worth drawing).
    static let minimumDuration: TimeInterval = 120
    static let minimumDistance = 200.0

    /// Steps `i → i + 1` that cross a silence. With `hasLeadIn` the first point is where the previous item
    /// ended: when the segmenter had to estimate the moment of leaving (no fixes around it), that hop has time in
    /// it, and a long one is a start that was not recorded. Likewise `hasLeadOut` for the hop to the next place.
    static func gapSteps(points: [GeoPoint], times: [Date], hasLeadIn: Bool = false,
                         hasLeadOut: Bool = false) -> [Int] {
        guard points.count >= 2, points.count == times.count else { return [] }
        let intervals = zip(times.dropFirst(), times).map { $0.timeIntervalSince($1) }.filter { $0 > 0 }
        let typical = intervals.isEmpty ? 0 : Stats.median(intervals)
        let threshold = max(minimumSilence, intervalFactor * typical)
        var out: [Int] = []
        for i in 0..<(points.count - 1) {
            let hop = Geo.distance(points[i], points[i + 1])
            let dt = times[i + 1].timeIntervalSince(times[i])
            if (hasLeadIn && i == 0) || (hasLeadOut && i == points.count - 2) {
                if dt >= minimumDuration || (dt >= 20 && hop >= minimumDistance) { out.append(i) }
                continue
            }
            guard dt >= threshold else { continue }
            if dt >= minimumDuration || hop >= minimumDistance { out.append(i) }
        }
        return out
    }

    /// The points split into solid runs and one-step estimated runs, in order, covering every point.
    static func runs(points: [GeoPoint], times: [Date], hasLeadIn: Bool = false, hasLeadOut: Bool = false,
                     allEstimated: Bool = false) -> [Run] {
        guard points.count >= 2 else { return points.isEmpty ? [] : [Run(range: 0...0, isEstimated: allEstimated)] }
        if allEstimated { return [Run(range: 0...(points.count - 1), isEstimated: true)] }
        var out: [Run] = []
        var start = 0
        for g in gapSteps(points: points, times: times, hasLeadIn: hasLeadIn, hasLeadOut: hasLeadOut) {
            if g > start { out.append(Run(range: start...g, isEstimated: false)) }
            out.append(Run(range: g...(g + 1), isEstimated: true))
            start = g + 1
        }
        if start < points.count - 1 { out.append(Run(range: start...(points.count - 1), isEstimated: false)) }
        return out
    }

    /// Metres of the line that cross silences.
    static func estimatedDistance(points: [GeoPoint], times: [Date], hasLeadIn: Bool = false,
                                  hasLeadOut: Bool = false, allEstimated: Bool = false) -> Double {
        if allEstimated { return Geo.pathLength(points) }
        return gapSteps(points: points, times: times, hasLeadIn: hasLeadIn, hasLeadOut: hasLeadOut)
            .reduce(0) { $0 + Geo.distance(points[$1], points[$1 + 1]) }
    }

    /// The line of a trip as the segmenter and the map see it: the lead-in (where the previous item ended), the
    /// fixes, and the lead-out (where a leg without fixes came back up, or the place an unrecorded arrival
    /// ended at), with the moments they belong to.
    static func line(samples: [GeoSample], start: Date, end: Date, leadIn: GeoPoint?,
                     leadOut: GeoPoint?) -> (points: [GeoPoint], times: [Date]) {
        var points: [GeoPoint] = [], times: [Date] = []
        if let l = leadIn { points.append(l); times.append(start) }
        for s in samples { points.append(s.point); times.append(s.timestamp) }
        if let o = leadOut { points.append(o); times.append(end) }
        return (points, times)
    }
}
