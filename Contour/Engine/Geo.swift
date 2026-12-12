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

    /// A smooth curve through the points for drawing: noise below `tolerance` metres is simplified away, then a
    /// centripetal Catmull–Rom spline (no loops or cusps, unlike the uniform kind) is sampled every `spacing` metres.
    /// The curve passes through every kept point, so corners stay where the road turns, just rounded.
    static func smoothPath(_ points: [GeoPoint], tolerance: Double = 3, spacing: Double = 8) -> [GeoPoint] {
        var kept: [GeoPoint] = []
        for p in simplify(points, tolerance: tolerance) where kept.last.map({ distance($0, p) > 0.5 }) ?? true {
            kept.append(p)
        }
        guard kept.count > 2 else { return kept }
        let proj = LocalProjection(origin: kept[0])
        let xy = kept.map { proj.project($0) }
        var out: [GeoPoint] = [kept[0]]
        out.reserveCapacity(kept.count * 4)
        for i in 0..<(xy.count - 1) {
            let p1 = xy[i], p2 = xy[i + 1]
            // Phantom end points mirror the first and last segments.
            let p0 = i > 0 ? xy[i - 1] : (x: 2 * p1.x - p2.x, y: 2 * p1.y - p2.y)
            let p3 = i + 2 < xy.count ? xy[i + 2] : (x: 2 * p2.x - p1.x, y: 2 * p2.y - p1.y)
            let length = hypot(p2.x - p1.x, p2.y - p1.y)
            let steps = min(32, max(1, Int((length / spacing).rounded(.up))))
            for k in 1...steps {
                let q = catmullRom(p0, p1, p2, p3, Double(k) / Double(steps))
                out.append(proj.unproject(x: q.x, y: q.y))
            }
        }
        return out
    }

    /// Centripetal (alpha 0.5) Catmull–Rom between p1 and p2 at `u` in 0...1.
    private static func catmullRom(_ p0: (x: Double, y: Double), _ p1: (x: Double, y: Double),
                                   _ p2: (x: Double, y: Double), _ p3: (x: Double, y: Double),
                                   _ u: Double) -> (x: Double, y: Double) {
        func knot(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
            max(1e-4, pow(hypot(b.x - a.x, b.y - a.y), 0.5))
        }
        let t0 = 0.0, t1 = t0 + knot(p0, p1), t2 = t1 + knot(p1, p2), t3 = t2 + knot(p2, p3)
        let t = t1 + (t2 - t1) * u
        func lerp(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ ta: Double, _ tb: Double)
            -> (x: Double, y: Double) {
            let w = (t - ta) / (tb - ta)
            return (a.x + (b.x - a.x) * w, a.y + (b.y - a.y) * w)
        }
        let a1 = lerp(p0, p1, t0, t1), a2 = lerp(p1, p2, t1, t2), a3 = lerp(p2, p3, t2, t3)
        let b1 = lerp(a1, a2, t0, t2), b2 = lerp(a2, a3, t1, t3)
        return lerp(b1, b2, t1, t2)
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
