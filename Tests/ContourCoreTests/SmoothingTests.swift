import XCTest
@testable import ContourCore

/// Issue #5: the drawn line is smooth at walking speed, does not overshoot corners or bulge at hairpins, keeps
/// a train's geometry, stays within the fixes' accuracy, never crosses itself and ends on the item's ends.
final class SmoothingTests: XCTestCase {
    private let origin = GeoPoint(35.6716, 139.6949)

    /// A street walk: `legs` of (metres, bearing), 1 Hz at 1.3 m/s, fixes scattered with σ metres of noise.
    private func noisyWalk(_ legs: [(Double, Double)], sigma: Double, speed: Double = 1.3,
                           seed: UInt64) -> (truth: [GeoPoint], fixes: [GeoPoint], speeds: [Double], accuracy: [Double]) {
        var truth = [origin]
        for (d, b) in legs { truth.append(Geo.destination(from: truth.last!, distance: d, bearing: b)) }
        var rng = SeededRandom(seed: seed)
        let cum = Geo.cumulativeDistances(truth)
        var fixes: [GeoPoint] = [], speeds: [Double] = [], acc: [Double] = []
        var s = 0.0, ex = 0.0, ny = 0.0
        while s <= cum.last! {
            let p = Geo.point(along: truth, cumulative: cum, at: s / cum.last!)!
            ex = 0.6 * ex + rng.gaussian() * sigma * 0.8
            ny = 0.6 * ny + rng.gaussian() * sigma * 0.8
            fixes.append(LocalProjection(origin: p).unproject(x: ex, y: ny))
            speeds.append(max(0, speed + rng.gaussian() * 0.3))
            acc.append(sigma * 1.6)
            s += speed
        }
        fixes[0] = truth[0]
        fixes[fixes.count - 1] = truth.last!
        return (truth, fixes, speeds, acc)
    }

    private func distance(_ p: GeoPoint, to path: [GeoPoint]) -> Double {
        let proj = LocalProjection(origin: p)
        let xy = path.map { proj.project($0) }
        var best = Double.infinity
        for i in 1..<xy.count {
            let a = xy[i - 1], b = xy[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? Stats.clamp((-a.x * dx - a.y * dy) / len2, 0, 1) : 0
            best = min(best, hypot(a.x + t * dx, a.y + t * dy))
        }
        return best
    }

    private func selfIntersects(_ path: [GeoPoint]) -> Bool {
        let proj = LocalProjection(origin: path[0])
        let xy = path.map { proj.project($0) }
        func cross(_ o: (x: Double, y: Double), _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        for i in 1..<xy.count {
            for j in (i + 2)..<max(i + 2, xy.count) where j < xy.count {
                let a = xy[i - 1], b = xy[i], c = xy[j - 1], d = xy[j]
                if cross(a, b, c) * cross(a, b, d) < 0 && cross(c, d, a) * cross(c, d, b) < 0 { return true }
            }
        }
        return false
    }

    func testSlowWalkIsSmoothWithinAccuracyAndNeverCrossesItself() {
        for seed: UInt64 in [1, 2, 3, 4] {
            let w = noisyWalk([(400, 90), (300, 0), (150, 270)], sigma: 6, seed: seed)
            let raw = SegmentFeatures.chordTurning(w.fixes) / (Geo.pathLength(w.truth) / 100)
            let times = w.fixes.indices.map { Date(timeIntervalSince1970: Double($0)) }
            let smooth = Geo.smoothPath(w.fixes, speeds: w.speeds, accuracies: w.accuracy, times: times,
                                        tolerance: 3, spacing: 8)
            let turning = SegmentFeatures.chordTurning(smooth) / (Geo.pathLength(w.truth) / 100)
            // The true path turns 180° over 850 m (21°/100 m); the raw fixes wobble far more.
            XCTAssertLessThan(turning, 45, "seed \(seed): \(turning)°/100 m (raw \(raw))")
            XCTAssertLessThan(turning, raw * 0.6, "seed \(seed)")
            XCTAssertFalse(selfIntersects(smooth), "seed \(seed)")
            // Bounded deviation: the drawn line stays inside the cloud of fixes (within their accuracy of one)
            // and close to the true path. The simulated noise wanders off in runs, as real GPS does, so the
            // truth bound is on percentiles: the line follows the data, it does not invent a path.
            let fromFixes = smooth.map { p in w.fixes.map { Geo.distance($0, p) }.min()! }
            XCTAssertLessThan(fromFixes.max()!, 1.5 * w.accuracy[0], "seed \(seed)")
            let fromTruth = smooth.map { distance($0, to: w.truth) }
            XCTAssertLessThan(Stats.median(fromTruth), 0.7 * w.accuracy[0], "seed \(seed)")
            XCTAssertLessThan(Stats.percentile(fromTruth, 0.95), 1.6 * w.accuracy[0], "seed \(seed)")
            XCTAssertEqual(Geo.distance(smooth.first!, w.fixes.first!), 0, accuracy: 0.01)
            XCTAssertEqual(Geo.distance(smooth.last!, w.fixes.last!), 0, accuracy: 0.01)
            // Even spacing: no pulsing short pieces.
            let gaps = zip(smooth, smooth.dropFirst()).map { Geo.distance($0, $1) }
            XCTAssertLessThan(gaps.max()!, 8 * 1.6, "seed \(seed)")
            XCTAssertGreaterThan(Stats.percentile(gaps, 0.1), 8 * 0.5, "seed \(seed)")
        }
    }

    func testHairpinDoesNotBulge() {
        let proj = LocalProjection(origin: origin)
        let hairpin = [origin, proj.unproject(x: 0, y: 200), proj.unproject(x: 18, y: 205),
                       proj.unproject(x: 30, y: 200), proj.unproject(x: 30, y: 0)]
        let smooth = Geo.smoothPath(hairpin, tolerance: 0, spacing: 4)
        for p in smooth {
            let q = proj.project(p)
            XCTAssertGreaterThan(q.x, -6)
            XCTAssertLessThan(q.x, 36)
            XCTAssertLessThan(q.y, 210)
        }
        XCTAssertFalse(selfIntersects(smooth))
    }

    func testFastTrainKeepsItsGeometry() {
        let rail = DemoRoutes.yamanote
        let speeds = [Double](repeating: 20, count: rail.count)
        let smooth = Geo.smoothPath(rail, speeds: speeds, accuracies: [Double](repeating: 8, count: rail.count))
        let worst = smooth.map { distance($0, to: rail) }.max()!
        XCTAssertLessThan(worst, 8, "within the 8 m accuracy of the fixes")
        XCTAssertEqual(Geo.pathLength(smooth), Geo.pathLength(rail), accuracy: Geo.pathLength(rail) * 0.02)
    }

    func testSameGeometryEveryTime() {
        let w = noisyWalk([(300, 45), (200, 135)], sigma: 8, seed: 9)
        XCTAssertEqual(Geo.smoothPath(w.fixes, speeds: w.speeds, accuracies: w.accuracy),
                       Geo.smoothPath(w.fixes, speeds: w.speeds, accuracies: w.accuracy))
    }
}
