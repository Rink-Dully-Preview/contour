import Foundation

/// Smooths an elevation or speed profile for display: a 5-point median removes single-fix spikes (including at
/// the ends), then a centred moving average over `halfWindow` metres of route removes sensor noise. The window
/// is measured in metres, not fixes, and shrinks symmetrically near the ends, so straight trends (a ski run, a
/// climb) keep their true values however unevenly they were sampled.
enum ProfileSmoothing {
    static func smooth(_ values: [Double], cumulative: [Double], halfWindow: Double) -> [Double] {
        let n = values.count
        guard n > 4, cumulative.count == n else { return values }

        var median = values
        for i in 2..<(n - 2) {
            var window = Array(values[(i - 2)...(i + 2)])
            window.sort()
            median[i] = window[2]
        }
        // The first and last two fixes have no centred window: take them from a robust (Theil–Sen) line through
        // up to nine fixes at that end, which ignores a spike but follows a slope.
        let m = min(9, n)
        for (indices, targets) in [(Array(0..<m), [0, 1]), (Array((n - m)..<n), [n - 2, n - 1])] {
            let line = robustLine(indices.map { cumulative[$0] }, indices.map { values[$0] })
            for i in targets { median[i] = line.intercept + line.slope * cumulative[i] }
        }

        // The average over the window is taken along the route, not per fix (EF-15): the profile is a line between
        // fixes, and its integral over [d - reach, d + reach] divided by the window's length is the mean. A fix
        // cadence that changes (sparse here, dense there) then no longer bends a straight grade. The running
        // integral makes each window O(1); two pointers keep the window bounds O(n) overall.
        var area = [0.0]
        area.reserveCapacity(n)
        for k in 1..<n {
            area.append(area[k - 1] + (median[k - 1] + median[k]) / 2 * (cumulative[k] - cumulative[k - 1]))
        }
        func integral(to x: Double, segment j: inout Int) -> Double {
            while j + 2 < n && cumulative[j + 1] <= x { j += 1 }
            let width = cumulative[j + 1] - cumulative[j]
            let t = width > 0 ? Stats.clamp((x - cumulative[j]) / width, 0, 1) : 0
            let value = median[j] + (median[j + 1] - median[j]) * t
            return area[j] + (median[j] + value) / 2 * (x - cumulative[j])
        }
        var out = median
        var low = 0, high = 0
        for i in 0..<n {
            let reach = min(halfWindow, cumulative[i] - cumulative[0], cumulative[n - 1] - cumulative[i])
            guard reach > 0 else { continue }
            let from = integral(to: cumulative[i] - reach, segment: &low)
            let to = integral(to: cumulative[i] + reach, segment: &high)
            out[i] = (to - from) / (2 * reach)
        }
        return out
    }

    /// A speed profile: smoothed like any profile, and never below zero (the robust end line can extrapolate a
    /// stop into a negative speed, EF-15).
    static func smoothSpeeds(_ values: [Double], cumulative: [Double], halfWindow: Double) -> [Double] {
        smooth(values, cumulative: cumulative, halfWindow: halfWindow).map { max(0, $0) }
    }

    /// Median of pairwise slopes, then median intercept. Points at the same distance (standing still) give no slope.
    static func robustLine(_ x: [Double], _ y: [Double]) -> (slope: Double, intercept: Double) {
        var slopes: [Double] = []
        for i in x.indices {
            for j in x.indices where j > i && abs(x[j] - x[i]) > 1e-6 {
                slopes.append((y[j] - y[i]) / (x[j] - x[i]))
            }
        }
        let slope = median(of: slopes) ?? 0
        let intercept = median(of: x.indices.map { y[$0] - slope * x[$0] }) ?? (y.first ?? 0)
        return (slope, intercept)
    }

    private static func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// The display window for a route of `length` metres: about 1.2 % of it, at least `minimum` metres.
    static func halfWindow(forLength length: Double, minimum: Double = 15) -> Double {
        max(minimum, length * 0.012)
    }
}
