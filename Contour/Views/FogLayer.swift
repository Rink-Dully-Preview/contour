import MapKit

/// The fog-of-world layer as smooth, feathered openings instead of boxed cells.
///
/// Cleared cells at the render zoom are joined into outlines (the boundary of their union), the staircase is cut
/// to its edge midpoints and rounded with two Chaikin passes, so one cell becomes a soft dot and a street a smooth
/// band. Two fog sheets are stacked: one with the cleared ground cut out, one with that ground grown by a cell, so
/// the edge fades in two steps rather than ending on a hard line. No outline is drawn.
enum FogLayer {
    struct Sheet: Identifiable {
        let id: Int
        let polygons: [MKPolygon]
        let opacity: Double
    }

    /// The two stacked sheets for a visible region; the fog reaches three times its size around it.
    static func sheets(cells: Set<UInt64>, region: MKCoordinateRegion) -> [Sheet] {
        let c = region.center, s = region.span
        let zoom = FogGrid.renderZoom(forLongitudeSpan: s.longitudeDelta * 2)
        let nw = FogGrid.tile(for: GeoPoint(c.latitude + s.latitudeDelta, c.longitude - s.longitudeDelta))
        let se = FogGrid.tile(for: GeoPoint(c.latitude - s.latitudeDelta, c.longitude + s.longitudeDelta))
        let visible = cells.filter { k in
            let t = FogGrid.coordinates(of: k)
            return t.x >= nw.x && t.x <= se.x && t.y >= nw.y && t.y <= se.y
        }
        let keys = FogGrid.aggregate(visible, toZoom: zoom)
        let north = min(85, c.latitude + s.latitudeDelta * 3), south = max(-85, c.latitude - s.latitudeDelta * 3)
        let west = max(-180, c.longitude - s.longitudeDelta * 3), east = min(180, c.longitude + s.longitudeDelta * 3)
        let outer = [
            CLLocationCoordinate2D(latitude: north, longitude: west),
            CLLocationCoordinate2D(latitude: north, longitude: east),
            CLLocationCoordinate2D(latitude: south, longitude: east),
            CLLocationCoordinate2D(latitude: south, longitude: west),
        ]
        // Outside both openings the fog is 1 - 0.45 × 0.4 ≈ 0.82; in the feather ring 0.6; cleared ground clear.
        return [
            Sheet(id: 0, polygons: fog(outer: outer, keys: grown(keys), zoom: zoom), opacity: 0.55),
            Sheet(id: 1, polygons: fog(outer: outer, keys: keys, zoom: zoom), opacity: 0.6),
        ]
    }

    /// The fog with each cleared outline cut out, plus fog islands enclosed by cleared ground.
    private static func fog(outer: [CLLocationCoordinate2D], keys: Set<UInt64>, zoom: Int) -> [MKPolygon] {
        var holes: [MKPolygon] = [], islands: [MKPolygon] = []
        for loop in outlines(keys) {
            let coordinates = smooth(loop).map { coordinate(x: $0.x, y: $0.y, zoom: zoom) }
            let polygon = MKPolygon(coordinates: coordinates, count: coordinates.count)
            if signedArea(loop) > 0 { holes.append(polygon) } else { islands.append(polygon) }
        }
        return [MKPolygon(coordinates: outer, count: outer.count, interiorPolygons: holes)] + islands
    }

    private struct Vertex: Hashable {
        let x: Int, y: Int
    }

    /// Boundary loops of the union of cells, with the cleared side on the right (y grows southwards). Outer
    /// boundaries have a positive area, enclosed fog negative.
    private static func outlines(_ keys: Set<UInt64>) -> [[Vertex]] {
        var next: [Vertex: [Vertex]] = [:]
        func has(_ x: Int, _ y: Int) -> Bool { keys.contains(FogGrid.key(x: x, y: y)) }
        func edge(_ a: Vertex, _ b: Vertex) { next[a, default: []].append(b) }
        for k in keys {
            let (x, y) = FogGrid.coordinates(of: k)
            let nw = Vertex(x: x, y: y), ne = Vertex(x: x + 1, y: y)
            let se = Vertex(x: x + 1, y: y + 1), sw = Vertex(x: x, y: y + 1)
            if !has(x, y - 1) { edge(nw, ne) }
            if !has(x + 1, y) { edge(ne, se) }
            if !has(x, y + 1) { edge(se, sw) }
            if !has(x - 1, y) { edge(sw, nw) }
        }
        var loops: [[Vertex]] = []
        while let start = next.keys.first {
            var loop = [start]
            var current = start
            var direction = (dx: 0, dy: 0)
            while let outs = next[current], !outs.isEmpty {
                // Where two cells touch only at a corner, turn right: each cell keeps its own outline.
                let right = (dx: -direction.dy, dy: direction.dx)
                let pick = outs.firstIndex { $0.x - current.x == right.dx && $0.y - current.y == right.dy } ?? 0
                let target = outs[pick]
                if outs.count == 1 { next[current] = nil } else { next[current]?.remove(at: pick) }
                direction = (target.x - current.x, target.y - current.y)
                current = target
                if current == start { break }
                loop.append(current)
            }
            if loop.count >= 4 { loops.append(loop) }
        }
        return loops
    }

    private static func signedArea(_ loop: [Vertex]) -> Int {
        var sum = 0
        for (i, a) in loop.enumerated() {
            let b = loop[(i + 1) % loop.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum
    }

    /// The cells plus their eight neighbours.
    private static func grown(_ keys: Set<UInt64>) -> Set<UInt64> {
        var out = keys
        for k in keys {
            let (x, y) = FogGrid.coordinates(of: k)
            for dx in -1...1 { for dy in -1...1 { out.insert(FogGrid.key(x: x + dx, y: y + dy)) } }
        }
        return out
    }

    /// Edge midpoints (staircases become diagonals), then two Chaikin passes (corners become curves).
    private static func smooth(_ loop: [Vertex]) -> [(x: Double, y: Double)] {
        var points: [(x: Double, y: Double)] = loop.indices.map { i in
            let a = loop[i], b = loop[(i + 1) % loop.count]
            return (Double(a.x + b.x) / 2, Double(a.y + b.y) / 2)
        }
        for _ in 0..<2 {
            var refined: [(x: Double, y: Double)] = []
            refined.reserveCapacity(points.count * 2)
            for i in points.indices {
                let a = points[i], b = points[(i + 1) % points.count]
                refined.append((a.x * 0.75 + b.x * 0.25, a.y * 0.75 + b.y * 0.25))
                refined.append((a.x * 0.25 + b.x * 0.75, a.y * 0.25 + b.y * 0.75))
            }
            points = refined
        }
        return points
    }

    /// A point in (fractional) tile coordinates at `zoom`, on the Web Mercator grid.
    private static func coordinate(x: Double, y: Double, zoom: Int) -> CLLocationCoordinate2D {
        let n = pow(2.0, Double(zoom))
        let longitude = x / n * 360 - 180
        let latitude = atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
