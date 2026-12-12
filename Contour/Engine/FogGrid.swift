import Foundation

/// The exploration grid behind the fog layer: Web Mercator tiles at zoom 19 (about 60 m across in Tokyo).
/// A cell is cleared when you pass within `revealRadius` of it. Keys pack x and y into one UInt64.
enum FogGrid {
    static let zoom = 19
    static let revealRadius = 35.0

    static func key(x: Int, y: Int) -> UInt64 { (UInt64(x) << 32) | UInt64(UInt32(truncatingIfNeeded: y)) }

    static func coordinates(of key: UInt64) -> (x: Int, y: Int) {
        (Int(key >> 32), Int(key & 0xFFFF_FFFF))
    }

    static func tile(for p: GeoPoint, zoom: Int = zoom) -> (x: Int, y: Int) {
        let n = pow(2.0, Double(zoom))
        let lat = Stats.clamp(p.latitude, -85.05112878, 85.05112878) * .pi / 180
        let x = Int(((p.longitude + 180) / 360 * n).rounded(.down))
        let y = Int(((1 - log(tan(lat) + 1 / cos(lat)) / .pi) / 2 * n).rounded(.down))
        let maxIndex = Int(n) - 1
        return (min(max(0, x), maxIndex), min(max(0, y), maxIndex))
    }

    static func key(for p: GeoPoint, zoom: Int = zoom) -> UInt64 {
        let t = tile(for: p, zoom: zoom)
        return key(x: t.x, y: t.y)
    }

    /// North-west corner of a tile.
    static func corner(x: Int, y: Int, zoom: Int) -> GeoPoint {
        let n = pow(2.0, Double(zoom))
        let lon = Double(x) / n * 360 - 180
        let lat = atan(sinh(.pi * (1 - 2 * Double(y) / n))) * 180 / .pi
        return GeoPoint(lat, lon)
    }

    static func bounds(x: Int, y: Int, zoom: Int) -> GeoBounds {
        let nw = corner(x: x, y: y, zoom: zoom)
        let se = corner(x: x + 1, y: y + 1, zoom: zoom)
        return GeoBounds(minLatitude: se.latitude, maxLatitude: nw.latitude,
                         minLongitude: nw.longitude, maxLongitude: se.longitude)
    }

    /// Ground area of one tile in m².
    static func area(x: Int, y: Int, zoom: Int = zoom) -> Double {
        let b = bounds(x: x, y: y, zoom: zoom)
        return b.widthMeters * b.heightMeters
    }

    /// Cells cleared by moving along these fixes. Flights and long silent gaps clear nothing.
    static func reveal(along samples: [GeoSample], radius: Double = revealRadius) -> Set<UInt64> {
        var cells = Set<UInt64>()
        guard let first = samples.first else { return cells }
        func mark(_ p: GeoPoint) {
            cells.insert(key(for: p))
            for bearing in stride(from: 0.0, to: 360.0, by: 45.0) {
                cells.insert(key(for: Geo.destination(from: p, distance: radius, bearing: bearing)))
            }
        }
        if first.horizontalAccuracy <= 100 { mark(first.point) }
        for i in 1..<max(1, samples.count) {
            let a = samples[i - 1], b = samples[i]
            guard b.horizontalAccuracy <= 100 else { continue }
            let dt = b.timestamp.timeIntervalSince(a.timestamp)
            let d = Geo.distance(a, b)
            if dt <= 0 || dt > 180 || d > 2_000 || d / max(dt, 1) > 60 {
                mark(b.point)
                continue
            }
            let steps = max(1, Int((d / 15).rounded(.up)))
            for s in 1...steps { mark(Geo.interpolate(a.point, b.point, Double(s) / Double(steps))) }
        }
        return cells
    }

    /// Parent cells at a coarser zoom (for drawing the fog when zoomed out).
    static func aggregate(_ keys: Set<UInt64>, toZoom target: Int) -> Set<UInt64> {
        guard target < zoom else { return keys }
        let shift = zoom - target
        var out = Set<UInt64>()
        for k in keys {
            let c = coordinates(of: k)
            out.insert(key(x: c.x >> shift, y: c.y >> shift))
        }
        return out
    }

    /// The zoom at which roughly `cellsAcross` cells span the visible width.
    static func renderZoom(forLongitudeSpan span: Double, cellsAcross: Double = 90) -> Int {
        guard span > 0 else { return zoom }
        let z = log2(cellsAcross * 360 / span)
        return Int(Stats.clamp(z.rounded(.down), 8, Double(zoom)))
    }

    /// Cleared cells merged into as few rectangles as possible (row runs, then identical runs stacked).
    static func rectangles(for keys: Set<UInt64>, zoom z: Int, within area: GeoBounds? = nil) -> [GeoBounds] {
        var rows: [Int: [Int]] = [:]
        var minX = Int.min, maxX = Int.max, minY = Int.min, maxY = Int.max
        if let a = area {
            let nw = tile(for: GeoPoint(a.maxLatitude, a.minLongitude), zoom: z)
            let se = tile(for: GeoPoint(a.minLatitude, a.maxLongitude), zoom: z)
            minX = nw.x; maxX = se.x; minY = nw.y; maxY = se.y
        }
        for k in keys {
            let c = coordinates(of: k)
            guard c.x >= minX && c.x <= maxX && c.y >= minY && c.y <= maxY else { continue }
            rows[c.y, default: []].append(c.x)
        }
        struct Rect { var x0: Int; var x1: Int; var y0: Int; var y1: Int }
        var open: [String: Rect] = [:]
        var done: [Rect] = []
        for y in rows.keys.sorted() {
            let xs = rows[y]!.sorted()
            var runs: [(Int, Int)] = []
            var start = xs[0], prev = xs[0]
            for x in xs.dropFirst() {
                if x == prev + 1 { prev = x; continue }
                runs.append((start, prev))
                start = x
                prev = x
            }
            runs.append((start, prev))
            var next: [String: Rect] = [:]
            for (x0, x1) in runs {
                let id = "\(x0):\(x1)"
                if var r = open[id], r.y1 == y - 1 {
                    r.y1 = y
                    next[id] = r
                    open[id] = nil
                } else {
                    next[id] = Rect(x0: x0, x1: x1, y0: y, y1: y)
                }
            }
            done += open.values
            open = next
        }
        done += open.values
        return done.map { r in
            let nw = corner(x: r.x0, y: r.y0, zoom: z)
            let se = corner(x: r.x1 + 1, y: r.y1 + 1, zoom: z)
            return GeoBounds(minLatitude: se.latitude, maxLatitude: nw.latitude,
                             minLongitude: nw.longitude, maxLongitude: se.longitude)
        }
    }

    /// Total cleared area in m².
    static func exploredArea(_ keys: Set<UInt64>) -> Double {
        keys.reduce(0) { total, k in
            let c = coordinates(of: k)
            return total + area(x: c.x, y: c.y)
        }
    }
}

/// Areas (km²) of districts the app knows offline, so "% explored" works without a boundary download.
/// Tokyo's 23 special wards, from the Tokyo Metropolitan Government's published figures (rounded).
enum RegionAreaCatalog {
    static let squareKilometers: [String: Double] = [
        "chiyoda": 11.66, "chuo": 10.21, "minato": 20.36, "shinjuku": 18.22, "bunkyo": 11.29,
        "taito": 10.11, "sumida": 13.77, "koto": 42.99, "shinagawa": 22.84, "meguro": 14.67,
        "ota": 61.86, "setagaya": 58.05, "shibuya": 15.11, "nakano": 15.59, "suginami": 34.06,
        "toshima": 13.01, "kita": 20.61, "arakawa": 10.16, "itabashi": 32.22, "nerima": 48.08,
        "adachi": 53.25, "katsushika": 34.80, "edogawa": 49.90, "hakuba": 189.36,
    ]

    /// "Shibuya City", "Shibuya-ku", "渋谷区" and "Shibuya" all become "shibuya".
    static func normalize(_ name: String) -> String {
        var n = name.lowercased()
        for suffix in [" city", "-ku", " ku", " ward", "-shi", " village", "-mura", " town"] where n.hasSuffix(suffix) {
            n = String(n.dropLast(suffix.count))
        }
        let japanese: [String: String] = [
            "千代田区": "chiyoda", "中央区": "chuo", "港区": "minato", "新宿区": "shinjuku", "文京区": "bunkyo",
            "台東区": "taito", "墨田区": "sumida", "江東区": "koto", "品川区": "shinagawa", "目黒区": "meguro",
            "大田区": "ota", "世田谷区": "setagaya", "渋谷区": "shibuya", "中野区": "nakano", "杉並区": "suginami",
            "豊島区": "toshima", "北区": "kita", "荒川区": "arakawa", "板橋区": "itabashi", "練馬区": "nerima",
            "足立区": "adachi", "葛飾区": "katsushika", "江戸川区": "edogawa", "白馬村": "hakuba",
        ]
        if let j = japanese[name] { return j }
        let folded = n.replacingOccurrences(of: "ō", with: "o").replacingOccurrences(of: "ū", with: "u")
        return folded.trimmingCharacters(in: .whitespaces)
    }

    static func area(for name: String) -> Double? {
        squareKilometers[normalize(name)].map { $0 * 1_000_000 }
    }
}
