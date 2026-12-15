import Foundation

/// Half-open ranges indexed by the furthest end so a long enclosing visit cannot be hidden by short ones.
struct ImportCoverage {
    private var starts: [Date] = []
    private var ends: [Date] = []

    init(_ intervals: [(Date, Date)]) {
        for (start, end) in intervals.sorted(by: { $0.0 < $1.0 }) {
            starts.append(start)
            ends.append(max(ends.last ?? end, Self.upper(start, end)))
        }
    }

    /// Treat an instantaneous item as one representable instant, including for repeat imports.
    static func upper(_ start: Date, _ end: Date) -> Date {
        end > start ? end : Date(timeIntervalSinceReferenceDate: start.timeIntervalSinceReferenceDate.nextUp)
    }

    func overlaps(_ start: Date, _ end: Date) -> Bool {
        let upper = Self.upper(start, end)
        var lo = 0, hi = starts.count
        while lo < hi {
            let middle = (lo + hi) / 2
            if starts[middle] < upper { lo = middle + 1 } else { hi = middle }
        }
        return lo > 0 && ends[lo - 1] > start
    }
}
