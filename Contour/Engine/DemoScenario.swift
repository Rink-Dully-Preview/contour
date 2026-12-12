import Foundation

/// Deterministic random numbers (SplitMix64), so demo days and tests are the same every run.
struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func uniform() -> Double { Double(next() >> 11) / Double(UInt64(1) << 53) }

    mutating func uniform(_ a: Double, _ b: Double) -> Double { a + (b - a) * uniform() }

    mutating func gaussian() -> Double {
        let u1 = max(1e-12, uniform()), u2 = uniform()
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}

struct DemoLandmark: Sendable {
    var name: String
    var point: GeoPoint
    var category: String
    /// The district it belongs to, for the demo's "% explored" list.
    var locality: String
}

/// Synthetic days built only from well-known public landmarks (Shibuya, Shinjuku, Yoyogi Park, Roppongi Hills, and
/// the Happo-one ski area in Hakuba). No real person's home or routine is in here. The raw fixes are run through
/// the real pipeline, so the demo also exercises the Kalman filter, the segmenter and the ski analyzer.
enum DemoScenario {
    static let yoyogiPark = DemoLandmark(name: "Yoyogi Park", point: GeoPoint(35.6716, 139.6949),
                                         category: "park", locality: "Shibuya")
    static let shinjukuGyoen = DemoLandmark(name: "Shinjuku Gyoen National Garden", point: GeoPoint(35.6852, 139.7101),
                                            category: "park", locality: "Shinjuku")
    static let metropolitanGovernment = DemoLandmark(name: "Tokyo Metropolitan Government Building",
                                                     point: GeoPoint(35.6896, 139.6917),
                                                     category: "landmark", locality: "Shinjuku")
    static let scrambleSquare = DemoLandmark(name: "Shibuya Scramble Square", point: GeoPoint(35.6585, 139.7022),
                                             category: "landmark", locality: "Shibuya")
    static let roppongiHills = DemoLandmark(name: "Roppongi Hills", point: GeoPoint(35.6605, 139.7292),
                                            category: "landmark", locality: "Minato")
    static let shibuyaStation = DemoLandmark(name: "Shibuya Station", point: GeoPoint(35.6580, 139.7016),
                                             category: "station", locality: "Shibuya")
    static let happoBase = DemoLandmark(name: "Happo-one Base", point: GeoPoint(36.6985, 137.8405),
                                        category: "skiing", locality: "Hakuba")
    static let usagidaira = DemoLandmark(name: "Usagidaira", point: GeoPoint(36.6984, 137.8163),
                                         category: "skiing", locality: "Hakuba")

    static var landmarks: [DemoLandmark] {
        [yoyogiPark, shinjukuGyoen, metropolitanGovernment, scrambleSquare, roppongiHills, shibuyaStation,
         happoBase, usagidaira]
    }

    /// Public rail stations along the demo routes.
    static let stations: [GeoPoint] = [
        GeoPoint(35.6580, 139.7016), // Shibuya
        GeoPoint(35.6702, 139.7027), // Harajuku
        GeoPoint(35.6830, 139.7020), // Yoyogi
        GeoPoint(35.6896, 139.7006), // Shinjuku
        GeoPoint(35.6627, 139.7313), // Roppongi
    ]

    static func stationDistance(_ p: GeoPoint) -> Double? {
        stations.map { Geo.distance($0, p) }.min()
    }

    static var context: ClassifierContext { ClassifierContext(stationDistance: stationDistance) }

    /// The nearest demo landmark's name, for naming demo visits without a network.
    static func landmarkName(near p: GeoPoint, within meters: Double = 250) -> DemoLandmark? {
        landmarks.map { ($0, Geo.distance($0.point, p)) }.filter { $0.1 <= meters }.min { $0.1 < $1.1 }?.0
    }

    /// Rough ward lookup for the demo area (the real app reverse-geocodes instead).
    static func locality(for p: GeoPoint) -> String {
        if p.latitude > 36 { return "Hakuba" }
        if p.longitude > 139.7150 { return "Minato" }
        if p.latitude > 35.6800 { return "Shinjuku" }
        return "Shibuya"
    }

    // MARK: Days

    /// Rough ground height (metres) in the demo's part of Tokyo, interpolated between well-known spots, so
    /// profiles climb from Shibuya's valley to the Shinjuku plateau the way the real ground does.
    static func tokyoElevation(_ p: GeoPoint) -> Double {
        let spots: [(GeoPoint, Double)] = [
            (GeoPoint(35.6580, 139.7016), 15),  // Shibuya station, in the valley
            (GeoPoint(35.6640, 139.7000), 24),
            (GeoPoint(35.6702, 139.7027), 31),  // Harajuku
            (GeoPoint(35.6716, 139.6949), 34),  // Yoyogi Park
            (GeoPoint(35.6830, 139.7020), 37),  // Yoyogi
            (GeoPoint(35.6896, 139.7006), 38),  // Shinjuku
            (GeoPoint(35.6896, 139.6917), 41),  // Tokyo Metropolitan Government Building
            (GeoPoint(35.6852, 139.7101), 35),  // Shinjuku Gyoen
            (GeoPoint(35.6650, 139.7120), 33),  // Aoyama
            (GeoPoint(35.6605, 139.7292), 28),  // Roppongi Hills
        ]
        var weights = 0.0, heights = 0.0
        for (spot, height) in spots {
            let d = Geo.distance(p, spot)
            if d < 1 { return height }
            weights += 1 / (d * d)
            heights += height / (d * d)
        }
        return heights / weights
    }

    /// Where the afternoon bus leaves from, on the road south of Shinjuku station's west side.
    static let busStop = GeoPoint(35.68757, 139.69937)

    /// A city day along real streets, paths and the Yamanote line (see `DemoRoutes`).
    static func cityDay(on day: Date, calendar: Calendar, seed: UInt64 = 2026) -> [GeoSample] {
        var b = TrackBuilder(seed: seed, start: time(day, 7, 50, calendar), baseAltitude: 38)
        b.terrain = tokyoElevation
        let park = yoyogiPark.point
        b.stay(at: park, until: time(day, 8, 40, calendar))
        b.travel(DemoRoutes.run, style: .run)
        b.stay(at: GeoPoint(35.6719, 139.6953), minutes: 10)
        b.travel(DemoRoutes.walkToShibuya, style: .walk, stopsAt: [0.45, 0.82])
        b.stay(at: GeoPoint(35.6582, 139.7014), minutes: 2, interval: 30)
        let yamanote = DemoRoutes.yamanote
        b.travel(yamanote, style: .train, stopsAt: [fraction(of: GeoPoint(35.6702, 139.7027), along: yamanote),
                                                    fraction(of: GeoPoint(35.6830, 139.7020), along: yamanote)])
        b.travel(DemoRoutes.walkToGyoen, style: .walk, stopsAt: [0.5])
        b.stay(at: shinjukuGyoen.point, until: time(day, 11, 40, calendar), spread: 25)
        b.travel(DemoRoutes.walkToTMG, style: .walk, stopsAt: [0.3, 0.68])
        b.stay(at: metropolitanGovernment.point, until: time(day, 13, 20, calendar))
        b.travel(DemoRoutes.walkToBusStop, style: .walk, stopsAt: [0.5])
        b.stay(at: busStop, minutes: 3, interval: 30)
        b.travel(DemoRoutes.bus, style: .bus, stopsAt: stride(from: 0.1, through: 0.9, by: 0.1).map { $0 })
        b.stay(at: scrambleSquare.point, until: time(day, 16, 40, calendar))
        b.travel(DemoRoutes.cycle, style: .cycle, stopsAt: [0.35, 0.7])
        b.stay(at: park, until: time(day, 18, 30, calendar))
        b.travel(DemoRoutes.drive, style: .car, stopsAt: [0.22, 0.47, 0.76])
        b.stay(at: roppongiHills.point, until: time(day, 21, 30, calendar))
        b.travel(DemoRoutes.walkToRoppongi, style: .walk)
        b.stay(at: GeoPoint(35.6627, 139.7313), minutes: 1.5, interval: 30)
        b.silent(minutes: 14, thenAt: GeoPoint(35.6582, 139.7014))
        b.stay(at: shibuyaStation.point, minutes: 25)
        return b.samples
    }

    /// A ski day at Happo-one on the real Adam gondola, Alpen quad chair and pistes (see `DemoRoutes`).
    static func skiDay(on day: Date, calendar: Calendar) -> [GeoSample] {
        let base = happoBase.point
        let gondola = DemoRoutes.gondola, alpen = DemoRoutes.alpenQuad
        let gondolaFoot = gondola[0], gondolaTop = gondola[gondola.count - 1]
        let chairFoot = alpen[0], chairTop = alpen[alpen.count - 1]
        let lowAlt = 775.0, midAlt = 1_400.0, topAlt = 1_680.0
        var b = TrackBuilder(seed: 7, start: time(day, 8, 40, calendar), baseAltitude: 770)
        b.stay(at: base, until: time(day, 9, 15, calendar), altitude: 770)
        let walkIn = DemoRoutes.walkToGondola
        b.travel(walkIn, style: .walk, altitudes: linearAltitudes(walkIn, from: 770, to: lowAlt))
        b.stay(at: gondolaFoot, minutes: 3, interval: 20, spread: 4, altitude: lowAlt)
        b.travel(gondola, style: .gondola, altitudes: linearAltitudes(gondola, from: lowAlt, to: midAlt))
        b.stay(at: gondolaTop, minutes: 1, interval: 15, spread: 4, altitude: midAlt)
        b.travel([gondolaTop, chairFoot], style: .walk, altitudes: [midAlt, midAlt + 5])

        func upperLap(_ b: inout TrackBuilder, lap: Int, stopMidRun: Bool) {
            b.stay(at: chairFoot, minutes: 1.5, interval: 15, spread: 4, altitude: midAlt + 5)
            b.travel(alpen, style: .chairlift, altitudes: linearAltitudes(alpen, from: midAlt + 5, to: topAlt))
            b.stay(at: chairTop, minutes: 1, interval: 15, spread: 4, altitude: topAlt)
            let run = carve(lap % 2 == 0 ? DemoRoutes.upperRunA : DemoRoutes.upperRunB, amplitude: 14,
                            wavelength: 70, seed: UInt64(lap))
            b.travel(run, style: .ski, stopsAt: stopMidRun ? [0.55] : [],
                     altitudes: linearAltitudes(run, from: topAlt, to: midAlt + 5))
        }
        func lowerRun(_ b: inout TrackBuilder, lap: Int) {
            let run = carve(DemoRoutes.lowerRun, amplitude: 16, wavelength: 80, seed: 100 + UInt64(lap))
            b.travel(run, style: .ski, stopsAt: [0.5], altitudes: linearAltitudes(run, from: midAlt, to: lowAlt))
        }

        for lap in 0..<4 { upperLap(&b, lap: lap, stopMidRun: lap == 1) }
        b.travel([chairFoot, usagidaira.point], style: .walk, altitudes: [midAlt + 5, midAlt + 8])
        b.stay(at: usagidaira.point, minutes: 45, interval: 60, spread: 10, altitude: midAlt + 8)
        b.travel([usagidaira.point, chairFoot], style: .walk, altitudes: [midAlt + 8, midAlt + 5])
        for lap in 4..<6 { upperLap(&b, lap: lap, stopMidRun: lap == 4) }
        b.travel([chairFoot, gondolaTop], style: .walk, altitudes: [midAlt + 5, midAlt])
        lowerRun(&b, lap: 0)
        for lap in 1..<3 {
            b.stay(at: gondolaFoot, minutes: 2, interval: 20, spread: 4, altitude: lowAlt)
            b.travel(gondola, style: .gondola, altitudes: linearAltitudes(gondola, from: lowAlt, to: midAlt))
            b.stay(at: gondolaTop, minutes: 1, interval: 15, spread: 4, altitude: midAlt)
            lowerRun(&b, lap: lap)
        }
        let walkOut = Array(walkIn.reversed())
        b.travel(walkOut, style: .walk, altitudes: linearAltitudes(walkOut, from: lowAlt, to: 770))
        b.stay(at: base, minutes: 35, altitude: 770)
        return b.samples
    }

    // MARK: Geometry helpers

    static func time(_ day: Date, _ hour: Int, _ minute: Int, _ calendar: Calendar) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendar.startOfDay(for: day)) ?? day
    }

    static func fraction(of p: GeoPoint, along path: [GeoPoint]) -> Double {
        let cum = Geo.cumulativeDistances(path)
        guard let total = cum.last, total > 0,
              let i = path.indices.min(by: { Geo.distance(path[$0], p) < Geo.distance(path[$1], p) }) else { return 0 }
        return cum[i] / total
    }

    /// A skier's track down a piste: its centre line with S-turns either side, easing in and out at the ends.
    static func carve(_ path: [GeoPoint], amplitude: Double, wavelength: Double, seed: UInt64) -> [GeoPoint] {
        let dense = resample(path, every: 6)
        guard dense.count > 2 else { return path }
        let proj = LocalProjection(origin: dense[0])
        let xy = dense.map { proj.project($0) }
        let cum = Geo.cumulativeDistances(dense)
        let total = cum.last ?? 0
        var rng = SeededRandom(seed: seed)
        let phase = rng.uniform(0, 2 * .pi)
        return xy.indices.map { i in
            let a = xy[max(0, i - 2)], b = xy[min(xy.count - 1, i + 2)]
            let len = max(1e-6, hypot(b.x - a.x, b.y - a.y))
            let nx = -(b.y - a.y) / len, ny = (b.x - a.x) / len
            let taper = min(1, cum[i] / 40, (total - cum[i]) / 40)
            let offset = amplitude * taper * sin(2 * .pi * cum[i] / wavelength + phase)
            return proj.unproject(x: xy[i].x + nx * offset, y: xy[i].y + ny * offset)
        }
    }

    /// Points every `step` metres along a path.
    static func resample(_ path: [GeoPoint], every step: Double) -> [GeoPoint] {
        let cum = Geo.cumulativeDistances(path)
        guard let total = cum.last, total > step else { return path }
        let n = Int(total / step)
        return (0...n).compactMap { Geo.point(along: path, cumulative: cum, at: Double($0) / Double(n)) }
    }

    static func linearAltitudes(_ path: [GeoPoint], from a: Double, to b: Double) -> [Double] {
        let cum = Geo.cumulativeDistances(path)
        let total = max(1, cum.last ?? 1)
        return cum.map { a + (b - a) * $0 / total }
    }
}

/// Generates raw, noisy fixes the way a phone would report them.
struct TrackBuilder {
    enum Style {
        case walk, run, cycle, bus, car, train, ski, chairlift, gondola

        var cruise: Double {
            switch self {
            case .walk: return 1.35
            case .run: return 2.85
            case .cycle: return 4.6
            case .bus: return 8.5
            case .car: return 11.5
            case .train: return 16.5
            case .ski: return 11
            case .chairlift: return 2.3
            case .gondola: return 5
            }
        }

        var variation: Double {
            switch self {
            case .walk: return 0.1
            case .run: return 0.08
            case .cycle: return 0.15
            case .bus: return 0.2
            case .car: return 0.25
            case .train: return 0.02
            case .ski: return 0.35
            case .chairlift, .gondola: return 0.01
            }
        }

        /// Acceleration in m/s²; nil means speed changes immediately.
        var acceleration: Double? {
            switch self {
            case .bus: return 1.0
            case .car: return 1.8
            case .train: return 0.7
            default: return nil
            }
        }

        var interval: TimeInterval {
            switch self {
            case .walk, .run, .cycle, .chairlift, .gondola: return 2
            default: return 1
            }
        }

        var gpsSigma: Double {
            switch self {
            case .train: return 7
            case .bus, .car: return 5
            case .ski, .chairlift, .gondola: return 3
            default: return 4
            }
        }

        var motion: MotionHint {
            switch self {
            case .walk: return .walking
            case .run: return .running
            case .cycle: return .cycling
            case .bus, .car, .train: return .automotive
            case .ski: return .unknown
            case .chairlift, .gondola: return .stationary
            }
        }
    }

    var rng: SeededRandom
    var time: Date
    var baseAltitude: Double
    /// Ground height under a point; without it every fix is at `baseAltitude`.
    var terrain: ((GeoPoint) -> Double)?
    private(set) var samples: [GeoSample] = []
    private var noiseX = 0.0
    private var noiseY = 0.0

    init(seed: UInt64, start: Date, baseAltitude: Double) {
        rng = SeededRandom(seed: seed)
        time = start
        self.baseAltitude = baseAltitude
    }

    mutating func stay(at p: GeoPoint, until end: Date, interval: TimeInterval = 90, spread: Double = 12,
                       altitude: Double? = nil) {
        while time < end {
            emit(at: p, spread: spread, speed: 0, course: -1, altitude: altitude ?? ground(p),
                 accuracy: rng.uniform(8, 22), motion: .stationary)
            time = min(end, time.addingTimeInterval(interval * rng.uniform(0.7, 1.3)))
        }
        emit(at: p, spread: spread, speed: 0, course: -1, altitude: altitude ?? ground(p),
             accuracy: rng.uniform(8, 22), motion: .stationary)
    }

    mutating func stay(at p: GeoPoint, minutes: Double, interval: TimeInterval = 90, spread: Double = 12,
                       altitude: Double? = nil) {
        stay(at: p, until: time.addingTimeInterval(minutes * 60), interval: interval, spread: spread, altitude: altitude)
    }

    /// No fixes for a while (under ground), then one fix where the person comes up.
    mutating func silent(minutes: Double, thenAt p: GeoPoint) {
        time = time.addingTimeInterval(minutes * 60)
        noiseX = 0
        noiseY = 0
        emit(at: p, spread: 10, speed: 0.8, course: -1, altitude: ground(p), accuracy: 35, motion: .walking)
    }

    mutating func travel(_ path: [GeoPoint], style: Style, stopsAt: [Double] = [], altitudes: [Double]? = nil) {
        let cum = Geo.cumulativeDistances(path)
        guard let total = cum.last, total > 1 else { return }
        let stops = (stopsAt.map { $0 * total } + [total]).sorted()
        var s = 0.0
        var v = style.acceleration == nil ? style.cruise : 0
        var cruise = style.cruise
        var stopIndex = 0
        let dt = style.interval
        var phase = rng.uniform(0, 2 * .pi)
        while stopIndex < stops.count {
            let target = stops[stopIndex]
            let remaining = target - s
            if let a = style.acceleration {
                let braking = v * v / (2 * a)
                if remaining <= braking + v * dt * 0.5 {
                    v = max(0.4, v - a * dt)
                } else {
                    v = min(cruise, v + a * dt)
                }
            } else if style == .ski {
                phase += dt * 0.9
                v = max(4, cruise * (1 + style.variation * sin(phase)))
            } else {
                v = cruise
            }
            cruise = Stats.clamp(cruise + rng.gaussian() * style.variation * style.cruise * 0.15,
                                 style.cruise * (1 - style.variation), style.cruise * (1 + style.variation))
            s = min(target, s + v * dt)
            time = time.addingTimeInterval(dt)
            let (p, course) = position(path, cum, total, s)
            emit(at: p, spread: style.gpsSigma, speed: max(0, v + rng.gaussian() * 0.15),
                 course: course, altitude: altitude(altitudes, cum, total, s, at: p),
                 accuracy: rng.uniform(4, 11) + (style == .train ? rng.uniform(0, 10) : 0),
                 motion: rng.uniform() < 0.08 ? .unknown : style.motion)
            if s >= target - 0.01 {
                if stopIndex < stops.count - 1 {
                    let dwell = style == .train ? rng.uniform(25, 35) : rng.uniform(15, 40)
                    var waited = 0.0
                    while waited < dwell {
                        time = time.addingTimeInterval(dt * 2)
                        waited += dt * 2
                        emit(at: p, spread: style.gpsSigma * 0.6, speed: 0, course: -1,
                             altitude: altitude(altitudes, cum, total, s, at: p), accuracy: rng.uniform(5, 12),
                             motion: style.motion == .automotive ? .automotive : .stationary)
                    }
                    v = style.acceleration == nil ? style.cruise : 0
                }
                stopIndex += 1
            }
        }
    }

    private func position(_ path: [GeoPoint], _ cum: [Double], _ total: Double, _ s: Double)
        -> (GeoPoint, Double) {
        var i = 1
        while i < cum.count - 1 && cum[i] < s { i += 1 }
        let seg = cum[i] - cum[i - 1]
        let t = seg > 0 ? (s - cum[i - 1]) / seg : 0
        let p = Geo.interpolate(path[i - 1], path[i], Stats.clamp(t, 0, 1))
        return (p, Geo.bearing(path[i - 1], path[i]))
    }

    private func ground(_ p: GeoPoint) -> Double {
        terrain?(p) ?? baseAltitude
    }

    private func altitude(_ altitudes: [Double]?, _ cum: [Double], _ total: Double, _ s: Double,
                          at p: GeoPoint) -> Double {
        guard let alts = altitudes, alts.count == cum.count, alts.count > 1 else { return ground(p) }
        var i = 1
        while i < cum.count - 1 && cum[i] < s { i += 1 }
        let seg = cum[i] - cum[i - 1]
        let t = seg > 0 ? (s - cum[i - 1]) / seg : 0
        return alts[i - 1] + (alts[i] - alts[i - 1]) * Stats.clamp(t, 0, 1)
    }

    private mutating func emit(at p: GeoPoint, spread: Double, speed: Double, course: Double, altitude: Double,
                               accuracy: Double, motion: MotionHint) {
        // Correlated GPS error: real fixes wander, they do not jump independently.
        noiseX = 0.85 * noiseX + 0.53 * spread * rng.gaussian()
        noiseY = 0.85 * noiseY + 0.53 * spread * rng.gaussian()
        let point = LocalProjection(origin: p).unproject(x: noiseX, y: noiseY)
        var c = course
        if c >= 0 { c = (c + rng.gaussian() * 4 + 360).truncatingRemainder(dividingBy: 360) }
        samples.append(GeoSample(timestamp: time, latitude: point.latitude, longitude: point.longitude,
                                 altitude: altitude + rng.gaussian() * 0.5, horizontalAccuracy: accuracy,
                                 verticalAccuracy: 3, speed: speed, course: c, motion: motion,
                                 motionConfidence: motion == .unknown ? 0.3 : rng.uniform(0.6, 0.95)))
    }
}
