import Foundation

/// Fits points into the part of the screen the map can show (between the status chips and the sheet) for a tilted
/// map camera such as MapKit's `MapCamera`.
///
/// The model is a pinhole camera over flat ground. The camera is `distance` metres from its centre coordinate,
/// tilted `pitch` from straight down and turned to `heading`. A ground point `y` metres ahead of the centre and `x`
/// metres to the right of it appears on screen at
///
///     v = y·cos(pitch) / ((y·sin(pitch) + distance) · t)            −1 bottom … +1 top
///     u = x / ((y·sin(pitch) + distance) · t · aspect)               −1 left … +1 right
///
/// where `t` is the tangent of half the vertical field of view. MapKit's vertical field of view is 30°: with that
/// value the model reproduces the scale of a 35° pitched city framing on the iOS simulator to within 2 %.
///
/// `v` is measured from the point where MapKit puts the camera's centre coordinate: the centre of the map's safe
/// area, not of the screen (`Window.principal`). With the sheet as the map's bottom safe area that point sits
/// halfway down the visible map, and everything else keeps its place around it (the frustum is shifted, not turned).
struct CameraFraming: Equatable, Sendable {
    var center: GeoPoint
    var distance: Double
    var heading: Double
    var pitch: Double
    /// Height of the fitted ground under the centre (0 without altitudes); `screenPosition` takes heights
    /// relative to it.
    var centerHeight: Double = 0

    static let halfFieldOfViewTangent = tan(15.0 * .pi / 180)

    /// The usable part of the screen in normalised units (see the type's documentation).
    struct Window: Equatable, Sendable {
        var bottom: Double
        var top: Double
        var halfWidth: Double
        /// The row where the camera's centre coordinate lands (0 the middle of the screen, +1 the top).
        var principal: Double = 0

        /// From a screen measured in points: `sheetHeight` is covered at the bottom, `topInset` at the top, and
        /// `padding` is kept clear inside what is left. `mapInsets` are the map view's own safe-area insets,
        /// whose middle is where MapKit centres the camera.
        static func screen(width: Double, height: Double, sheetHeight: Double, topInset: Double,
                           padding: Double, mapInsets: (top: Double, bottom: Double) = (0, 0)) -> Window {
            let h = max(1, height), w = max(1, width)
            let centreRow = min(h, max(0, (max(0, mapInsets.top) + h - max(0, mapInsets.bottom)) / 2))
            let lowestRow = min(h, max(0, h - sheetHeight)) - padding
            let highestRow = max(0, topInset) + padding
            var top = 1 - 2 * highestRow / h
            var bottom = 1 - 2 * lowestRow / h
            if top - bottom < 0.24 {
                // A sheet pulled almost to the top: keep a strip in the middle rather than nothing.
                let mid = Swift.min(0.6, (top + bottom) / 2)
                top = mid + 0.12
                bottom = mid - 0.12
            }
            return Window(bottom: bottom, top: top, halfWidth: max(0.3, 1 - 2 * padding / w),
                          principal: 1 - 2 * centreRow / h)
        }
    }

    /// The closest camera that shows every point inside `window`, with the points centred in it.
    /// `minimumWidth` and `minimumHeight` (metres, across and along the view) stop single points from filling the
    /// screen. With `altitudes` (one per point) the ground is not flat: MapKit's 3D terrain puts a ski run's top
    /// closer to a camera looking down it and its bottom further away, so heights enter the projection (relative
    /// to a ground plane fitted along the view, which is where MapKit puts the camera's centre). Nil without points.
    static func fit(_ points: [GeoPoint], altitudes: [Double]? = nil, window: Window, aspect: Double, pitch: Double,
                    heading: Double, minimumWidth: Double = 0, minimumHeight: Double = 0) -> CameraFraming? {
        guard let bounds = Geo.bounds(points) else { return nil }
        let proj = LocalProjection(origin: bounds.center)
        let h = heading * .pi / 180
        let phi = min(75, max(0, pitch)) * .pi / 180
        let t = halfFieldOfViewTangent
        let a = max(0.2, aspect)
        // The window as seen from the centre point.
        let windowTop = window.top - window.principal, windowBottom = window.bottom - window.principal

        // Screen axes: x to the right, y up the screen (towards the heading); z is height.
        var xs: [Double] = [], ys: [Double] = [], zs: [Double] = []
        let heights = altitudes?.count == points.count ? altitudes : nil
        for (i, p) in points.enumerated() {
            let (east, north) = proj.project(p)
            xs.append(east * cos(h) - north * sin(h))
            ys.append(east * sin(h) + north * cos(h))
            zs.append(heights?[i] ?? 0)
        }
        // Ground height along the view direction: least squares z = z0 + slope * y (a ski run's fall line).
        let n = Double(ys.count)
        let meanY = ys.reduce(0, +) / n, meanZ = zs.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for i in ys.indices {
            sxy += (ys[i] - meanY) * (zs[i] - meanZ)
            sxx += (ys[i] - meanY) * (ys[i] - meanY)
        }
        let slope = sxx > 1 ? Stats.clamp(sxy / sxx, -0.45, 0.45) : 0
        func groundZ(_ y: Double) -> Double { meanZ + slope * (y - meanY) }

        var minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
        if maxX - minX < minimumWidth {
            for x in [midX - minimumWidth / 2, midX + minimumWidth / 2] {
                xs.append(x); ys.append(midY); zs.append(groundZ(midY))
            }
            minX = midX - minimumWidth / 2
            maxX = midX + minimumWidth / 2
        }
        if maxY - minY < minimumHeight {
            for y in [midY - minimumHeight / 2, midY + minimumHeight / 2] {
                xs.append(midX); ys.append(y); zs.append(groundZ(y))
            }
            minY = midY - minimumHeight / 2
            maxY = midY + minimumHeight / 2
        }

        // The search below evaluates every point about 3,600 times. Frozen copies, plain index loops and the trig
        // worked out once keep that cheap in debug builds too (the generic iteration and boxed captures took seconds
        // on a simulator); the arithmetic is unchanged.
        let px: [Double] = xs, py: [Double] = ys, pz: [Double] = zs
        let count = py.count
        let sinPhi = sin(phi), cosPhi = cos(phi)
        let halfWidth = window.halfWidth * a * t

        /// Screen rows of the highest and lowest points, or nil if a point is behind the camera.
        func rows(_ d: Double, _ c: Double) -> (top: Double, bottom: Double)? {
            var top = -Double.infinity, bottom = Double.infinity
            let z0 = groundZ(c)
            var i = 0
            while i < count {
                let y = py[i] - c, z = pz[i] - z0
                let depth = y * sinPhi + d - z * cosPhi
                guard depth > 1 else { return nil }
                let v = (y * cosPhi + z * sinPhi) / (depth * t)
                top = max(top, v)
                bottom = min(bottom, v)
                i += 1
            }
            return (top, bottom)
        }
        /// The forward shift of the camera centre that leaves equal margins above and below the points.
        func shift(_ d: Double) -> Double? {
            var lo = minY - 3 * d, hi = maxY + 3 * d
            for _ in 0..<56 {
                let c = (lo + hi) / 2
                guard let r = rows(d, c) else { hi = c; continue }
                // Moving the centre forward moves every point down the screen.
                if windowTop - r.top > r.bottom - windowBottom { hi = c } else { lo = c }
            }
            let c = (lo + hi) / 2
            guard let r = rows(d, c), r.top <= windowTop + 1e-9, r.bottom >= windowBottom - 1e-9 else { return nil }
            return c
        }
        func fitsAcross(_ d: Double, _ c: Double) -> Bool {
            let z0 = groundZ(c)
            var i = 0
            while i < count {
                let depth = (py[i] - c) * sinPhi + d - (pz[i] - z0) * cosPhi
                guard depth > 0 else { return false }
                if abs(px[i] - midX) > halfWidth * depth { return false }
                i += 1
            }
            return true
        }

        var near = 5.0, far = 40_000_000.0
        for _ in 0..<64 {
            let d = (near * far).squareRoot()
            if let c = shift(d), fitsAcross(d, c) { far = d } else { near = d }
        }
        let distance = far
        let c = shift(distance) ?? midY
        let east = midX * cos(h) + c * sin(h)
        let north = -midX * sin(h) + c * cos(h)
        return CameraFraming(center: proj.unproject(x: east, y: north), distance: distance, heading: heading,
                             pitch: pitch, centerHeight: groundZ(c))
    }

    /// Where a point lands on screen with this camera, in normalised units (for tests and hit checks), with the
    /// camera's centre on row `principal`.
    func screenPosition(of p: GeoPoint, aspect: Double, height: Double = 0,
                        principal: Double = 0) -> (u: Double, v: Double) {
        let proj = LocalProjection(origin: center)
        let h = heading * .pi / 180
        let phi = min(75, max(0, pitch)) * .pi / 180
        let t = Self.halfFieldOfViewTangent
        let (east, north) = proj.project(p)
        let x = east * cos(h) - north * sin(h)
        let y = east * sin(h) + north * cos(h)
        let depth = y * sin(phi) + distance - height * cos(phi)
        return (x / (depth * t * max(0.2, aspect)), principal + (y * cos(phi) + height * sin(phi)) / (depth * t))
    }
}

/// MapKit lowers a camera's pitch when it is high above the ground ("to maintain map readability"); the limit is
/// not documented beyond depending on the camera's altitude. This starts from what was measured on the simulator
/// (a 45° request at about 8 km altitude came out near 34°, a 35° request at 13 km was kept) and learns from what
/// MapKit actually applies. Lower altitudes allow steeper pitches, so an observation caps every higher altitude.
struct PitchLimit: Equatable, Sendable {
    struct Observation: Equatable, Sendable {
        var altitude: Double
        var pitch: Double
    }

    private(set) var observations: [Observation] = [Observation(altitude: 7_500, pitch: 34)]

    func maximumPitch(atAltitude altitude: Double) -> Double {
        observations.filter { $0.altitude <= altitude }.map(\.pitch).min() ?? 85
    }

    mutating func record(altitude: Double, pitch: Double) {
        guard altitude.isFinite, altitude > 0, pitch.isFinite else { return }
        observations.removeAll { $0.altitude >= altitude && $0.pitch >= pitch }
        observations.append(Observation(altitude: altitude, pitch: pitch))
        observations.sort { $0.altitude < $1.altitude }
        if observations.count > 24 { observations.removeFirst(observations.count - 24) }
    }

    /// Fits with the requested pitch, lowered until MapKit will accept it at the resulting altitude.
    func fit(_ points: [GeoPoint], altitudes: [Double]? = nil, window: CameraFraming.Window, aspect: Double,
             pitch: Double, heading: Double, minimumWidth: Double = 0, minimumHeight: Double = 0) -> CameraFraming? {
        var p = pitch
        var best = CameraFraming.fit(points, altitudes: altitudes, window: window, aspect: aspect, pitch: p,
                                     heading: heading, minimumWidth: minimumWidth, minimumHeight: minimumHeight)
        for _ in 0..<4 {
            guard let f = best else { return nil }
            let cap = maximumPitch(atAltitude: f.distance * cos(p * .pi / 180))
            guard p > cap + 0.5 else { break }
            p = cap
            best = CameraFraming.fit(points, altitudes: altitudes, window: window, aspect: aspect, pitch: p,
                                     heading: heading, minimumWidth: minimumWidth, minimumHeight: minimumHeight)
        }
        return best
    }
}
