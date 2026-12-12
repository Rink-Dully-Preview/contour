import Foundation

/// Smooths an elevation or speed profile for display: a 5-point median removes single-fix spikes (including at
/// the ends), then a centred moving average over `halfWindow` metres of route removes sensor noise. The window
/// shrinks symmetrically near the ends, so straight trends (a ski run, a climb) keep their true end values.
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

        // Prefix sums make each window average O(1); two pointers keep the window bounds O(n) overall.
        var prefix = [0.0]
        prefix.reserveCapacity(n + 1)
        for v in median { prefix.append(prefix.last! + v) }
        var out = median
        var left = 0, right = 0
        let total = cumulative[n - 1] - cumulative[0]
        for i in 0..<n {
            let reach = min(halfWindow, cumulative[i] - cumulative[0], cumulative[n - 1] - cumulative[i])
            guard reach > 0, total > 0 else { continue }
            while cumulative[left] < cumulative[i] - reach { left += 1 }
            if right < i { right = i }
            while right + 1 < n && cumulative[right + 1] <= cumulative[i] + reach { right += 1 }
            // Same number of points on both sides, so an even slope is not pulled towards one end.
            let side = min(i - left, right - i)
            guard side > 0 else { continue }
            out[i] = (prefix[i + side + 1] - prefix[i - side]) / Double(2 * side + 1)
        }
        return out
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
