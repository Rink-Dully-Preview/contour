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
struct CameraFraming: Equatable, Sendable {
    var center: GeoPoint
    var distance: Double
    var heading: Double
    var pitch: Double

    static let halfFieldOfViewTangent = tan(15.0 * .pi / 180)

    /// The usable part of the screen in normalised units (see the type's documentation).
    struct Window: Equatable, Sendable {
        var bottom: Double
        var top: Double
        var halfWidth: Double

        /// From a screen measured in points: `sheetHeight` is covered at the bottom, `topInset` at the top, and
        /// `padding` is kept clear inside what is left.
        static func screen(width: Double, height: Double, sheetHeight: Double, topInset: Double,
                           padding: Double) -> Window {
            let h = max(1, height), w = max(1, width)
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
            return Window(bottom: bottom, top: top, halfWidth: max(0.3, 1 - 2 * padding / w))
        }
    }

    /// The closest camera that shows every point inside `window`, with the points centred in it.
    /// `minimumWidth` and `minimumHeight` (metres, across and along the view) stop single points from filling the
    /// screen. Returns nil without points.
    static func fit(_ points: [GeoPoint], window: Window, aspect: Double, pitch: Double, heading: Double,
                    minimumWidth: Double = 0, minimumHeight: Double = 0) -> CameraFraming? {
        guard let bounds = Geo.bounds(points) else { return nil }
        let proj = LocalProjection(origin: bounds.center)
        let h = heading * .pi / 180
        let phi = min(75, max(0, pitch)) * .pi / 180
        let t = halfFieldOfViewTangent
        let a = max(0.2, aspect)

        // Screen axes: x to the right, y up the screen (towards the heading).
        var xs: [Double] = [], ys: [Double] = []
        xs.reserveCapacity(points.count + 4)
        ys.reserveCapacity(points.count + 4)
        for p in points {
            let (east, north) = proj.project(p)
            xs.append(east * cos(h) - north * sin(h))
            ys.append(east * sin(h) + north * cos(h))
        }
        var minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
        if maxX - minX < minimumWidth {
            xs += [midX - minimumWidth / 2, midX + minimumWidth / 2]
            ys += [midY, midY]
            minX = midX - minimumWidth / 2
            maxX = midX + minimumWidth / 2
        }
        if maxY - minY < minimumHeight {
            xs += [midX, midX]
            ys += [midY - minimumHeight / 2, midY + minimumHeight / 2]
            minY = midY - minimumHeight / 2
            maxY = midY + minimumHeight / 2
        }

        func groundAhead(_ v: Double, _ d: Double) -> Double {
            v * t * d / max(1e-6, cos(phi) - v * t * sin(phi))
        }
        func row(_ y: Double, _ d: Double) -> Double {
            y * cos(phi) / ((y * sin(phi) + d) * t)
        }
        /// How far ahead of the points' middle the camera centre must sit for them to be centred vertically
        /// (equal screen margins above and below), or nil when they are too tall for the window at this distance.
        func shift(_ d: Double) -> Double? {
            let top = groundAhead(window.top, d), bottom = groundAhead(window.bottom, d)
            guard maxY - minY <= top - bottom else { return nil }
            var lo = maxY - top, hi = minY - bottom
            for _ in 0..<48 {
                let c = (lo + hi) / 2
                let gapTop = window.top - row(maxY - c, d)
                let gapBottom = row(minY - c, d) - window.bottom
                if gapTop > gapBottom { hi = c } else { lo = c }
            }
            return (lo + hi) / 2
        }
        func fitsAcross(_ d: Double, _ c: Double) -> Bool {
            for i in xs.indices {
                let depth = (ys[i] - c) * sin(phi) + d
                guard depth > 0 else { return false }
                if abs(xs[i] - midX) > window.halfWidth * a * t * depth { return false }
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
                             pitch: pitch)
    }

    /// Where a point lands on screen with this camera, in normalised units (for tests and hit checks).
    func screenPosition(of p: GeoPoint, aspect: Double) -> (u: Double, v: Double) {
        let proj = LocalProjection(origin: center)
        let h = heading * .pi / 180
        let phi = min(75, max(0, pitch)) * .pi / 180
        let t = Self.halfFieldOfViewTangent
        let (east, north) = proj.project(p)
        let x = east * cos(h) - north * sin(h)
        let y = east * sin(h) + north * cos(h)
        let depth = y * sin(phi) + distance
        return (x / (depth * t * max(0.2, aspect)), y * cos(phi) / (depth * t))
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
    func fit(_ points: [GeoPoint], window: CameraFraming.Window, aspect: Double, pitch: Double, heading: Double,
             minimumWidth: Double = 0, minimumHeight: Double = 0) -> CameraFraming? {
        var p = pitch
        var best = CameraFraming.fit(points, window: window, aspect: aspect, pitch: p, heading: heading,
                                     minimumWidth: minimumWidth, minimumHeight: minimumHeight)
        for _ in 0..<4 {
            guard let f = best else { return nil }
            let cap = maximumPitch(atAltitude: f.distance * cos(p * .pi / 180))
            guard p > cap + 0.5 else { break }
            p = cap
            best = CameraFraming.fit(points, window: window, aspect: aspect, pitch: p, heading: heading,
                                     minimumWidth: minimumWidth, minimumHeight: minimumHeight)
        }
        return best
    }
}
