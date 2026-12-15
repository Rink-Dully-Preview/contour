import Foundation

// Pure geometry used by the engine, the exporter and the tests. Foundation only, so it also builds on Linux.

struct GeoPoint: Codable, Hashable, Sendable {
    var latitude: Double
    var longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    init(_ latitude: Double, _ longitude: Double) {
        self.init(latitude: latitude, longitude: longitude)
    }
}

/// What CoreMotion thinks the body is doing, reduced to the cases the classifier uses.
enum MotionHint: String, Codable, CaseIterable, Sendable {
    case stationary, walking, running, cycling, automotive, unknown
}

/// One location fix after it has been cleaned up. Altitude is the best available (barometer fused with GPS).
struct GeoSample: Codable, Hashable, Sendable {
    var timestamp: Date
    var latitude: Double
    var longitude: Double
    var altitude: Double
    var horizontalAccuracy: Double
    var verticalAccuracy: Double
    /// Metres per second, negative when unknown.
    var speed: Double
    /// Degrees clockwise from north, negative when unknown.
    var course: Double
    var motion: MotionHint
    var motionConfidence: Double

    init(timestamp: Date, latitude: Double, longitude: Double, altitude: Double = 0,
         horizontalAccuracy: Double = 10, verticalAccuracy: Double = 10, speed: Double = -1,
         course: Double = -1, motion: MotionHint = .unknown, motionConfidence: Double = 0) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracy = horizontalAccuracy
        self.verticalAccuracy = verticalAccuracy
        self.speed = speed
        self.course = course
        self.motion = motion
        self.motionConfidence = motionConfidence
    }

    var point: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }

    /// Whether the fix has a real place and time: finite coordinates in range. One NaN latitude from a broken
    /// import otherwise turns a short walk into 40,000 km and stays in the filter's state.
    var hasValidPosition: Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
            && timestamp.timeIntervalSinceReferenceDate.isFinite
    }

    /// Whether the altitude was measured. A fix with no vertical accuracy and an altitude of exactly 0 has none
    /// (a `CLVisit` boundary with no fix to borrow from, like an import without altitude): it must not count as
    /// sea level. A barometric altitude keeps counting even when GPS gave no vertical accuracy.
    var hasAltitude: Bool {
        altitude.isFinite && (verticalAccuracy >= 0 || altitude != 0)
    }
}

struct GeoBounds: Equatable, Sendable {
    var minLatitude: Double
    var maxLatitude: Double
    var minLongitude: Double
    var maxLongitude: Double

    var center: GeoPoint {
        GeoPoint((minLatitude + maxLatitude) / 2, (minLongitude + maxLongitude) / 2)
    }

    /// East-west and north-south extent in metres.
    var widthMeters: Double {
        Geo.distance(GeoPoint(center.latitude, minLongitude), GeoPoint(center.latitude, maxLongitude))
    }

    var heightMeters: Double {
        Geo.distance(GeoPoint(minLatitude, center.longitude), GeoPoint(maxLatitude, center.longitude))
    }

    func expanded(byMeters m: Double) -> GeoBounds {
        let dLat = m / Geo.metersPerDegreeLatitude
        let dLon = m / max(1, Geo.metersPerDegreeLongitude(at: center.latitude))
        return GeoBounds(minLatitude: minLatitude - dLat, maxLatitude: maxLatitude + dLat,
                         minLongitude: minLongitude - dLon, maxLongitude: maxLongitude + dLon)
    }

    func contains(_ p: GeoPoint) -> Bool {
        p.latitude >= minLatitude && p.latitude <= maxLatitude &&
            p.longitude >= minLongitude && p.longitude <= maxLongitude
    }
}

enum Geo {
    static let earthRadius = 6_371_008.8
    static let metersPerDegreeLatitude = 111_320.0

    static func metersPerDegreeLongitude(at latitude: Double) -> Double {
        111_320.0 * cos(latitude * .pi / 180)
    }

    /// Great-circle distance in metres (haversine).
    static func distance(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadius * asin(min(1, sqrt(h)))
    }

    static func distance(_ a: GeoSample, _ b: GeoSample) -> Double { distance(a.point, b.point) }

    /// Initial bearing from a to b in degrees, 0 = north, clockwise.
    static func bearing(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    static func destination(from p: GeoPoint, distance d: Double, bearing: Double) -> GeoPoint {
        let delta = d / earthRadius
        let theta = bearing * .pi / 180
        let lat1 = p.latitude * .pi / 180, lon1 = p.longitude * .pi / 180
        let lat2 = asin(sin(lat1) * cos(delta) + cos(lat1) * sin(delta) * cos(theta))
        let lon2 = lon1 + atan2(sin(theta) * sin(delta) * cos(lat1), cos(delta) - sin(lat1) * sin(lat2))
        return GeoPoint(lat2 * 180 / .pi, lon2 * 180 / .pi)
    }

    /// Linear interpolation; fine for the short distances between neighbouring fixes.
    static func interpolate(_ a: GeoPoint, _ b: GeoPoint, _ t: Double) -> GeoPoint {
        GeoPoint(a.latitude + (b.latitude - a.latitude) * t, a.longitude + (b.longitude - a.longitude) * t)
    }

    /// Smallest signed difference b - a between two headings, in -180...180.
    static func headingDelta(_ a: Double, _ b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    static func centroid(_ points: [GeoPoint]) -> GeoPoint {
        guard !points.isEmpty else { return GeoPoint(0, 0) }
        var lat = 0.0, lon = 0.0
        for p in points { lat += p.latitude; lon += p.longitude }
        return GeoPoint(lat / Double(points.count), lon / Double(points.count))
    }

    /// Accuracy-weighted centre: precise fixes count more than vague ones.
    static func weightedCentroid(_ samples: [GeoSample]) -> GeoPoint {
        guard !samples.isEmpty else { return GeoPoint(0, 0) }
        var lat = 0.0, lon = 0.0, wSum = 0.0
        for s in samples {
            let acc = max(3, s.horizontalAccuracy)
            let w = 1 / (acc * acc)
            lat += s.latitude * w
            lon += s.longitude * w
            wSum += w
        }
        return GeoPoint(lat / wSum, lon / wSum)
    }

    static func pathLength(_ points: [GeoPoint]) -> Double {
        guard points.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<points.count { total += distance(points[i - 1], points[i]) }
        return total
    }

    static func cumulativeDistances(_ points: [GeoPoint]) -> [Double] {
        var out = [Double](repeating: 0, count: points.count)
        guard points.count > 1 else { return out }
        for i in 1..<points.count { out[i] = out[i - 1] + distance(points[i - 1], points[i]) }
        return out
    }

    static func bounds(_ points: [GeoPoint]) -> GeoBounds? {
        guard let first = points.first else { return nil }
        var b = GeoBounds(minLatitude: first.latitude, maxLatitude: first.latitude,
                          minLongitude: first.longitude, maxLongitude: first.longitude)
        for p in points.dropFirst() {
            b.minLatitude = min(b.minLatitude, p.latitude)
            b.maxLatitude = max(b.maxLatitude, p.latitude)
            b.minLongitude = min(b.minLongitude, p.longitude)
            b.maxLongitude = max(b.maxLongitude, p.longitude)
        }
        return b
    }

    /// Radius that holds most of the points (the 90th percentile distance from the centre).
    static func radius(of points: [GeoPoint], around center: GeoPoint) -> Double {
        guard !points.isEmpty else { return 0 }
        let ds = points.map { distance($0, center) }.sorted()
        return ds[min(ds.count - 1, Int(Double(ds.count) * 0.9))]
    }

    /// The first `fraction` (0...1) of a line by length, ending on an interpolated point.
    /// This is `trim(from: 0, to: fraction)` for geographic polylines.
    static func trim(_ points: [GeoPoint], cumulative: [Double]? = nil, to fraction: Double) -> [GeoPoint] {
        guard points.count > 1 else { return points }
        let f = min(1, max(0, fraction))
        if f >= 1 { return points }
        let cum = cumulative ?? cumulativeDistances(points)
        let total = cum.last ?? 0
        guard total > 0 else { return [points[0]] }
        let target = total * f
        var out: [GeoPoint] = [points[0]]
        for i in 1..<points.count {
            if cum[i] < target {
                out.append(points[i])
            } else {
                let seg = cum[i] - cum[i - 1]
                let t = seg > 0 ? (target - cum[i - 1]) / seg : 0
                out.append(interpolate(points[i - 1], points[i], t))
                break
            }
        }
        return out
    }

    /// Point at a fraction of the line's length.
    static func point(along points: [GeoPoint], cumulative: [Double]? = nil, at fraction: Double) -> GeoPoint? {
        guard let first = points.first else { return nil }
        guard points.count > 1 else { return first }
        let cum = cumulative ?? cumulativeDistances(points)
        let total = cum.last ?? 0
        guard total > 0 else { return first }
        let target = total * min(1, max(0, fraction))
        var lo = 0, hi = cum.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if cum[mid] < target { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return points[0] }
        let seg = cum[lo] - cum[lo - 1]
        let t = seg > 0 ? (target - cum[lo - 1]) / seg : 0
        return interpolate(points[lo - 1], points[lo], t)
    }

    /// Douglas-Peucker simplification with a tolerance in metres.
    static func simplify(_ points: [GeoPoint], tolerance: Double) -> [GeoPoint] {
        guard points.count > 2, tolerance > 0 else { return points }
        let proj = LocalProjection(origin: points[0])
        let xy = points.map { proj.project($0) }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (s, e) = stack.popLast() {
            guard e > s + 1 else { continue }
            var maxD = 0.0, index = s
            for i in (s + 1)..<e {
                let d = perpendicularDistance(xy[i], xy[s], xy[e])
                if d > maxD { maxD = d; index = i }
            }
            if maxD > tolerance {
                keep[index] = true
                stack.append((s, index))
                stack.append((index, e))
            }
        }
        return zip(points, keep).compactMap { $1 ? $0 : nil }
    }

    /// A smooth curve through the points for drawing.
    ///
    /// 1. With `speeds`, jitter is averaged away first, over a stretch of path that grows with how vague the fixes
    ///    are and shrinks with speed: a 2 km/h walk with 15 m fixes needs far more smoothing than a 60 km/h train.
    /// 2. Douglas–Peucker at `tolerance` metres (raised a little for slow, vague tracks) removes what is left.
    /// 3. A centripetal Catmull–Rom curve (no loops or cusps, unlike the uniform kind) runs through the kept
    ///    points, its pull capped so a hairpin never bulges off the route and a sharp corner is one clean bend.
    /// 4. The curve is resampled every `spacing` metres, so the drawn line does not pulse on short segments.
    /// It starts and ends exactly on the first and last point, so consecutive items never detach.
    static func smoothPath(_ points: [GeoPoint], speeds: [Double]? = nil, accuracies: [Double]? = nil,
                           times: [Date]? = nil, tolerance: Double = 3, spacing: Double = 8) -> [GeoPoint] {
        guard points.count > 2 else { return points }
        let proj = LocalProjection(origin: points[0])
        var xy = points.map { proj.project($0) }
        var tol = tolerance
        if let speeds, speeds.count == points.count {
            let acc = accuracies.flatMap { $0.count == points.count ? $0 : nil }
            let ts = times.flatMap { $0.count == points.count ? $0 : nil }
            xy = denoise(xy, speeds: speeds, accuracies: acc, times: ts)
            let known = speeds.filter { $0 >= 0 }
            let typical = known.isEmpty ? 1.5 : Stats.median(known)
            let vague = acc.map { Stats.median($0.filter { $0 > 0 }) } ?? 10
            let slow = Stats.clamp(1 - (typical - 2) / 10, 0, 1)
            tol = tolerance + slow * min(8, 0.5 * vague)
        }
        var kept: [(x: Double, y: Double)] = []
        for i in simplifiedIndices(xy, tolerance: tol) {
            if let last = kept.last, hypot(xy[i].x - last.x, xy[i].y - last.y) <= 0.5 {
                if i == xy.count - 1 { kept[kept.count - 1] = xy[i] }
                continue
            }
            kept.append(xy[i])
        }
        guard kept.count > 2 else { return resample(kept, spacing: spacing).map { proj.unproject(x: $0.x, y: $0.y) } }

        // Tangents of the centripetal Catmull–Rom curve at each kept point, as cubic Bézier handles.
        let n = kept.count
        func knot(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
            max(1e-4, pow(hypot(b.x - a.x, b.y - a.y), 0.5))
        }
        var out: [(x: Double, y: Double)] = [kept[0]]
        out.reserveCapacity(n * 4)
        // Each segment is resampled on its own, so the curve still runs exactly through every kept point
        // (corners stay where the road turns).
        for i in 0..<(n - 1) {
            let p1 = kept[i], p2 = kept[i + 1]
            let p0 = i > 0 ? kept[i - 1] : (x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y)
            let p3 = i + 2 < n ? kept[i + 2] : (x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y)
            let t01 = knot(p0, p1), t12 = knot(p1, p2), t23 = knot(p2, p3)
            func tangent(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ c: (x: Double, y: Double),
                         _ tab: Double, _ tbc: Double) -> (x: Double, y: Double) {
                // Barry–Goldman form, scaled to the segment's own parameter span.
                let x = (b.x - a.x) / tab - (c.x - a.x) / (tab + tbc) + (c.x - b.x) / tbc
                let y = (b.y - a.y) / tab - (c.y - a.y) / (tab + tbc) + (c.y - b.y) / tbc
                return (x * t12, y * t12)
            }
            let length = hypot(p2.x - p1.x, p2.y - p1.y)
            func span(_ a: Int, _ b: Int) -> Double {
                guard a >= 0, b < n else { return .infinity }
                return hypot(kept[b].x - kept[a].x, kept[b].y - kept[a].y)
            }
            // Cap the pull: a handle never reaches past 40 % of the shorter segment at its point (no bulge where
            // a long straight meets a short one), and nearly folds at a hairpin so the turn reads as one bend.
            func capped(_ m: (x: Double, y: Double), at k: Int) -> (x: Double, y: Double) {
                var scale = 1.0
                let handle = hypot(m.x, m.y) / 3
                let limit = 0.4 * min(length, span(k - 1, k), span(k, k + 1))
                if handle > limit { scale = limit / handle }
                if k > 0 && k < n - 1 {
                    let a = kept[k - 1], b = kept[k], c = kept[k + 1]
                    let turn = abs(headingDelta(atan2(b.x - a.x, b.y - a.y) * 180 / .pi,
                                                atan2(c.x - b.x, c.y - b.y) * 180 / .pi))
                    if turn > 100 { scale *= Stats.clamp((180 - turn) / 80, 0.15, 1) }
                }
                return (m.x * scale, m.y * scale)
            }
            let m1 = capped(tangent(p0, p1, p2, t01, t12), at: i)
            let m2 = capped(tangent(p1, p2, p3, t12, t23), at: i + 1)
            let c1 = (x: p1.x + m1.x / 3, y: p1.y + m1.y / 3)
            let c2 = (x: p2.x - m2.x / 3, y: p2.y - m2.y / 3)
            // Sampled finely, then evenly every `spacing` metres along the segment.
            let steps = min(96, max(2, Int((length / max(0.5, spacing / 4)).rounded(.up))))
            var fine: [(x: Double, y: Double)] = [p1]
            for k in 1...steps {
                let u = Double(k) / Double(steps), v = 1 - u
                let x = v * v * v * p1.x + 3 * v * v * u * c1.x + 3 * v * u * u * c2.x + u * u * u * p2.x
                let y = v * v * v * p1.y + 3 * v * v * u * c1.y + 3 * v * u * u * c2.y + u * u * u * p2.y
                fine.append((x, y))
            }
            out += resample(fine, spacing: spacing).dropFirst()
        }
        return out.map { proj.unproject(x: $0.x, y: $0.y) }
    }

    /// Averages each fix with its neighbours along the path, over ±(1.5 × accuracy) / (1 + speed / 3) metres
    /// (3–30 m), triangle-weighted. Distance along the path is measured on a coarse simplified line (jitter
    /// between dense fixes would otherwise make every window look long). The ends stay put.
    private static func denoise(_ xy: [(x: Double, y: Double)], speeds: [Double], accuracies: [Double]?,
                                times: [Date]?) -> [(x: Double, y: Double)] {
        let n = xy.count
        guard n > 2 else { return xy }
        let vague = accuracies.map { Stats.median($0.filter { $0 > 0 }) } ?? 10
        let along = times.flatMap { speedDistance(xy, speeds: speeds, times: $0) }
            ?? coarseDistance(xy, tolerance: max(4, 0.8 * vague))
        // A first pass shows where the path really turns (a street corner); the second pass shrinks its windows
        // there, so corners are rounded, not cut.
        let first = average(xy, along: along, speeds: speeds, accuracies: accuracies, vague: vague, corners: [])
        let coarse = simplifiedIndices(first, tolerance: max(4, 0.6 * vague))
        var corners: [Double] = []
        if coarse.count > 2 {
            for k in 1..<(coarse.count - 1) {
                let a = first[coarse[k - 1]], b = first[coarse[k]], c = first[coarse[k + 1]]
                let turn = abs(headingDelta(atan2(b.x - a.x, b.y - a.y) * 180 / .pi, atan2(c.x - b.x, c.y - b.y) * 180 / .pi))
                if turn >= 50 { corners.append(along[coarse[k]]) }
            }
        }
        return corners.isEmpty ? first
            : average(xy, along: along, speeds: speeds, accuracies: accuracies, vague: vague, corners: corners)
    }

    private static func average(_ xy: [(x: Double, y: Double)], along: [Double], speeds: [Double],
                                accuracies: [Double]?, vague: Double, corners: [Double]) -> [(x: Double, y: Double)] {
        let n = xy.count
        var out = xy
        var lo = 0, hi = 0, corner = 0
        for i in 1..<(n - 1) {
            let v = speeds[i] >= 0 ? speeds[i] : 1.5
            let acc = accuracies?[i] ?? vague
            let half = Stats.clamp(acc * 2.0 / (1 + v / 3), 3, 30)
            // Near the ends the window shrinks, so the line still leaves from and arrives at its end points.
            let room = min(along[i] - along[0], along[n - 1] - along[i])
            while corner + 1 < corners.count && corners[corner + 1] <= along[i] { corner += 1 }
            let nearCorner = corners.isEmpty ? Double.infinity
                : min(abs(corners[corner] - along[i]), corner + 1 < corners.count ? abs(corners[corner + 1] - along[i]) : .infinity)
            let h = max(0.5, min(half, room, max(5, nearCorner)))
            while lo < i && along[i] - along[lo] > h { lo += 1 }
            if hi < i { hi = i }
            while hi + 1 < n && along[hi + 1] - along[i] <= h { hi += 1 }
            while hi > i && along[hi] - along[i] > h { hi -= 1 }
            var sx = 0.0, sy = 0.0, sw = 0.0
            for j in lo...hi {
                let w = 1 - abs(along[j] - along[i]) / (h + 1e-6)
                guard w > 0 else { continue }
                sx += w * xy[j].x
                sy += w * xy[j].y
                sw += w
            }
            if sw > 0 { out[i] = (sx / sw, sy / sw) }
        }
        return out
    }

    /// Distance along the path from Doppler speed × time (jitter between fixes does not add to it). Nil when
    /// too few fixes have a speed.
    private static func speedDistance(_ xy: [(x: Double, y: Double)], speeds: [Double], times: [Date]) -> [Double]? {
        guard speeds.filter({ $0 >= 0 }).count * 2 >= speeds.count else { return nil }
        var out = [0.0]
        for i in 1..<xy.count {
            let dt = max(0, times[i].timeIntervalSince(times[i - 1]))
            let v = speeds[i] >= 0 ? (speeds[i] + max(0, speeds[i - 1])) / 2 : -1
            // A silence or a missing speed: the straight hop, which is all there is.
            let step = v >= 0 && dt <= 30 ? v * dt : hypot(xy[i].x - xy[i - 1].x, xy[i].y - xy[i - 1].y)
            out.append(out[i - 1] + step)
        }
        return out
    }

    /// Distance along a coarse simplified line through the fixes, never going backwards.
    private static func coarseDistance(_ xy: [(x: Double, y: Double)], tolerance: Double) -> [Double] {
        let n = xy.count
        let coarseIndex = simplifiedIndices(xy, tolerance: tolerance)
        let coarse = coarseIndex.map { xy[$0] }
        var coarseCum = [0.0]
        for i in 1..<coarse.count {
            coarseCum.append(coarseCum[i - 1] + hypot(coarse[i].x - coarse[i - 1].x, coarse[i].y - coarse[i - 1].y))
        }
        // Each fix's position along the coarse line, never going backwards.
        var along = [Double](repeating: 0, count: n)
        var seg = 0
        for i in 0..<n {
            var best = (d: Double.infinity, s: along[max(0, i - 1)], k: seg)
            for k in seg..<min(coarse.count - 1, seg + 4) {
                let a = coarse[k], b = coarse[k + 1]
                let dx = b.x - a.x, dy = b.y - a.y
                let len2 = dx * dx + dy * dy
                let t = len2 > 0 ? Stats.clamp(((xy[i].x - a.x) * dx + (xy[i].y - a.y) * dy) / len2, 0, 1) : 0
                let d = hypot(xy[i].x - (a.x + t * dx), xy[i].y - (a.y + t * dy))
                if d < best.d { best = (d, coarseCum[k] + t * sqrt(len2), k) }
            }
            seg = best.k
            along[i] = max(i > 0 ? along[i - 1] : 0, best.s)
        }
        return along
    }

    /// Indices Douglas–Peucker keeps, first and last always.
    private static func simplifiedIndices(_ xy: [(x: Double, y: Double)], tolerance: Double) -> [Int] {
        guard xy.count > 2, tolerance > 0 else { return Array(xy.indices) }
        var keep = [Bool](repeating: false, count: xy.count)
        keep[0] = true
        keep[xy.count - 1] = true
        var stack: [(Int, Int)] = [(0, xy.count - 1)]
        while let (s, e) = stack.popLast() {
            guard e > s + 1 else { continue }
            var maxD = 0.0, index = s
            for i in (s + 1)..<e {
                let d = perpendicularDistance(xy[i], xy[s], xy[e])
                if d > maxD { maxD = d; index = i }
            }
            if maxD > tolerance {
                keep[index] = true
                stack.append((s, index))
                stack.append((index, e))
            }
        }
        return keep.indices.filter { keep[$0] }
    }

    /// Points every `spacing` metres along the polyline, exactly through its first and last point.
    private static func resample(_ xy: [(x: Double, y: Double)], spacing: Double) -> [(x: Double, y: Double)] {
        guard xy.count > 1, spacing > 0 else { return xy }
        var cum = [0.0]
        for i in 1..<xy.count { cum.append(cum[i - 1] + hypot(xy[i].x - xy[i - 1].x, xy[i].y - xy[i - 1].y)) }
        let total = cum.last!
        guard total > spacing * 1.5 else { return [xy.first!, xy.last!] }
        let count = Int((total / spacing).rounded())
        let step = total / Double(max(1, count))
        var out = [xy[0]]
        var j = 1
        for k in 1..<max(1, count) {
            let d = Double(k) * step
            while j < xy.count - 1 && cum[j] < d { j += 1 }
            let seg = cum[j] - cum[j - 1]
            let t = seg > 0 ? (d - cum[j - 1]) / seg : 0
            out.append((xy[j - 1].x + (xy[j].x - xy[j - 1].x) * t, xy[j - 1].y + (xy[j].y - xy[j - 1].y) * t))
        }
        out.append(xy.last!)
        return out
    }

    /// Google's encoded polyline format at 1e-5 degrees (the demo's real paths are stored this way).
    static func decodePolyline(_ encoded: String) -> [GeoPoint] {
        let bytes = Array(encoded.utf8)
        var points: [GeoPoint] = []
        var index = 0, lat = 0, lon = 0
        func next() -> Int? {
            var result = 0, shift = 0
            while index < bytes.count {
                let b = Int(bytes[index]) - 63
                index += 1
                result |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : result >> 1 }
            }
            return nil
        }
        while index < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat
            lon += dLon
            points.append(GeoPoint(Double(lat) / 1e5, Double(lon) / 1e5))
        }
        return points
    }

    private static func perpendicularDistance(_ p: (x: Double, y: Double), _ a: (x: Double, y: Double),
                                              _ b: (x: Double, y: Double)) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 == 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

/// Flat east/north metres around an origin. Accurate to well under 1% within ~50 km, which is all the
/// filter and the classifier need.
struct LocalProjection: Sendable {
    let origin: GeoPoint
    let metersPerDegLat: Double
    let metersPerDegLon: Double

    init(origin: GeoPoint) {
        self.origin = origin
        metersPerDegLat = Geo.metersPerDegreeLatitude
        metersPerDegLon = max(1, Geo.metersPerDegreeLongitude(at: origin.latitude))
    }

    func project(_ p: GeoPoint) -> (x: Double, y: Double) {
        ((p.longitude - origin.longitude) * metersPerDegLon, (p.latitude - origin.latitude) * metersPerDegLat)
    }

    func unproject(x: Double, y: Double) -> GeoPoint {
        GeoPoint(origin.latitude + y / metersPerDegLat, origin.longitude + x / metersPerDegLon)
    }
}

/// Small statistics helpers shared by the classifier and the analyzers.
enum Stats {
    static func mean(_ xs: [Double]) -> Double {
        xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count)
    }

    static func standardDeviation(_ xs: [Double]) -> Double {
        guard xs.count > 1 else { return 0 }
        let m = mean(xs)
        let v = xs.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(xs.count - 1)
        return sqrt(v)
    }

    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        let rank = min(1, max(0, p)) * Double(s.count - 1)
        let lo = Int(rank.rounded(.down)), hi = Int(rank.rounded(.up))
        if lo == hi { return s[lo] }
        return s[lo] + (s[hi] - s[lo]) * (rank - Double(lo))
    }

    static func median(_ xs: [Double]) -> Double { percentile(xs, 0.5) }

    /// Rising edge from 0 at a to 1 at b, plateau to c, falling to 0 at d.
    static func trapezoid(_ x: Double, _ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
        if x <= a || x >= d { return 0 }
        if x < b { return (x - a) / max(1e-9, b - a) }
        if x <= c { return 1 }
        return (d - x) / max(1e-9, d - c)
    }

    static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, x)) }
}
