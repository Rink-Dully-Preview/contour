import Foundation

/// Numbers that describe how a stretch of movement behaved. Everything the classifier decides comes from these.
struct SegmentFeatures: Equatable, Sendable {
    var duration: TimeInterval = 0
    var distance: Double = 0
    var displacement: Double = 0
    var sampleCount = 0
    var medianSpeed: Double = 0
    var p85Speed: Double = 0
    var p95Speed: Double = 0
    /// Spread of speed while moving (standard deviation / mean).
    var speedVariation: Double = 0
    /// Standard deviation of acceleration in m/s², from fixes no more than a few seconds apart.
    var accelerationJitter: Double = 0
    /// RMS speed residual from the local linear trend in m/s.
    var speedResidual: Double = 0
    /// Share of time accelerating or braking harder than 1.4 m/s² (cars at lights, not trains).
    var hardAccelerationShare: Double = 0
    var stopsPerKilometer: Double = 0
    var stoppedFraction: Double = 0
    /// Total turning in degrees per 100 m travelled.
    var turningPer100m: Double = 0
    /// Displacement / distance: 1 is a straight line.
    var straightness: Double = 0
    /// Least-squares slope of altitude over time, m/s.
    var altitudeRate: Double = 0
    var verticalGain: Double = 0
    var verticalDrop: Double = 0
    var meanAltitude: Double = 0
    /// Share of the time spent inside silent gaps (no fixes for at least 45 s and well above the usual cadence).
    var gapFraction: Double = 0
    var impliedSpeed: Double = 0
    var motionShare: [MotionHint: Double] = [:]

    var maxSpeed: Double = 0
    var typicalInterval: TimeInterval = 0
    var medianDwell: Double = 0
    var medianStopSpacing: Double = 0
    var stopSpacingVariation: Double = 0
    var stopPoints: [GeoPoint] = []
    var tunnelFraction: Double = 0

    /// Climb or descent per metre travelled (negative downhill).
    var grade: Double {
        guard duration > 0, distance > 1 else { return 0 }
        return altitudeRate * duration / distance
    }

    func share(_ hint: MotionHint) -> Double { motionShare[hint] ?? 0 }

    static func compute(_ samples: [GeoSample]) -> SegmentFeatures {
        guard !samples.isEmpty else { return SegmentFeatures() }
        return ModeTrack(samples).features(0...(samples.count - 1))
    }

    /// Total turning (degrees) along the path measured on ~30 m chords, so GPS jitter does not count as turns.
    static func chordTurning(_ points: [GeoPoint], chord: Double = 30) -> Double {
        guard points.count > 2 else { return 0 }
        var anchors: [GeoPoint] = [points[0]]
        for p in points.dropFirst() where Geo.distance(anchors.last!, p) >= chord { anchors.append(p) }
        guard anchors.count > 2 else { return 0 }
        var total = 0.0
        var previous = Geo.bearing(anchors[0], anchors[1])
        for i in 2..<anchors.count {
            let b = Geo.bearing(anchors[i - 1], anchors[i])
            let d = abs(Geo.headingDelta(previous, b))
            if d >= 8 { total += d }
            previous = b
        }
        return total
    }

}

/// Things outside the samples that help: nearby rail stations, the person's own corrections and the bundled rail
/// network.
struct ClassifierContext {
    /// Metres from a point to the nearest rail or subway station, nil when unknown.
    var stationDistance: ((GeoPoint) -> Double?)?
    /// Learned routes (`RouteMemory.prior`): extra support per mode for a frame at a point moving at a speed.
    var routePrior: ((GeoPoint, Double) -> [TransportMode: Double])?
    /// Learned routes for a silence between two points covered at a speed (`RouteMemory.prior(silentFrom:)`).
    var silentRoutePrior: ((GeoPoint, GeoPoint, Double) -> [TransportMode: Double])?
    /// Bundled rail and subway lines with their stations, for corridor evidence and line names.
    var transit: TransitNetwork?
    /// Set by the live recorder (and its replay) so each pass reuses what the last one decoded. It must be new
    /// whenever anything else in the context changes (`ModeDecoder.Cache`).
    var decoderCache: ModeDecoder.Cache?

    init(stationDistance: ((GeoPoint) -> Double?)? = nil,
         routePrior: ((GeoPoint, Double) -> [TransportMode: Double])? = nil, transit: TransitNetwork? = nil) {
        self.stationDistance = stationDistance
        self.routePrior = routePrior
        self.transit = transit
    }

    /// The same context with route memory attached.
    func with(memory: RouteMemory, now: Date = Date()) -> ClassifierContext {
        guard !memory.isEmpty else { return self }
        var c = self
        c.routePrior = { point, speed in memory.prior(at: point, speed: speed, now: now) }
        c.silentRoutePrior = { a, b, speed in memory.prior(silentFrom: a, to: b, speed: speed, now: now) }
        return c
    }

    /// Metres to the nearest station known from either source (MapKit's, or the bundled network's).
    func stationMeters(_ p: GeoPoint) -> Double? {
        switch (stationDistance?(p), transit?.stationDistance(p)) {
        case let (a?, b?): return min(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    func nearStation(_ p: GeoPoint, within meters: Double = 350) -> Bool {
        guard let d = stationMeters(p) else { return false }
        return d <= meters
    }
}

/// Relative support for the modes, combined with transition costs by the trip decoder.
enum ActivityClassifier {
    static func scores(for f: SegmentFeatures, start: GeoPoint?, end: GeoPoint?,
                       context: ClassifierContext) -> [TransportMode: Double] {
        if f.gapFraction > 0.85, let gap = silentMode(distance: f.displacement, duration: f.duration,
                                                    start: start, end: end, context: context) {
            return [gap: 2, .unknown: 0.6]
        }
        var scores = evidence(local: f, route: f, nearRail: railSupport(f, start: start, end: end, context: context))
        if f.tunnelFraction > 0.35 {
            let surfaceSupport = scores.values.max() ?? 0
            scores[.subway] = max(surfaceSupport * 1.25, 0.8)
        }
        // The standalone classifier keeps grade-based support for downhill skiing and uphill lifts.
        if f.duration >= 20 {
            if f.grade < -0.10 && f.altitudeRate < -0.4 && f.p85Speed > 3 {
                scores[.skiing] = 1.0 + min(0.4, -f.grade)
            }
            if f.grade > 0.12 && f.altitudeRate > 0.3 && f.straightness > 0.9 && f.speedVariation < 0.45
                && f.medianSpeed > 0.8 && f.medianSpeed < 8 {
                scores[.lift] = 1.0
            }
        }
        return scores
    }

    static func classify(_ samples: [GeoSample], context: ClassifierContext = ClassifierContext())
        -> (mode: TransportMode, confidence: Double) {
        classify(features: SegmentFeatures.compute(samples), start: samples.first?.point,
                 end: samples.last?.point, context: context)
    }

    static func classify(features f: SegmentFeatures, start: GeoPoint?, end: GeoPoint?,
                         context: ClassifierContext) -> (mode: TransportMode, confidence: Double) {
        let s = scores(for: f, start: start, end: end, context: context)
        let best = TransportMode.allCases.max { s[$0, default: 0] < s[$1, default: 0] } ?? .unknown
        return (best, confidence(in: best, scores: s, sparse: f.typicalInterval > 25 || f.sampleCount <= 2))
    }

    static func confidence(in mode: TransportMode, scores: [TransportMode: Double], sparse: Bool) -> Double {
        guard mode != .unknown else { return 0 }
        let best = scores[mode, default: 0]
        let runnerUp = scores.filter { $0.key != mode }.values.max() ?? 0
        let margin = best / max(0.01, best + runnerUp)
        return min(sparse ? 0.35 : 1, max(0, 2 * margin - 1))
    }

    static func railSupport(_ f: SegmentFeatures, start: GeoPoint?, end: GeoPoint?,
                            context: ClassifierContext) -> Double {
        guard context.stationDistance != nil || context.transit != nil else { return 0 }
        func proximity(_ point: GeoPoint) -> Double {
            guard let distance = context.stationMeters(point) else { return 0 }
            return Stats.clamp((350 - distance) / 280, 0, 1)
        }
        // Station approaches and repeated station dwells matter more than a single nearby endpoint.
        let stops = f.stopPoints.map(proximity)
        let ends = [start, end].compactMap { $0 }.map(proximity)
        return max(Stats.mean(stops), 0.65 * Stats.mean(ends))
    }

    /// The shortest silence that can be a ride of its own (see `SegmenterConfig.gapLegMinimumDistance`).
    static let silentRideDistance = 500.0

    static func silentMode(distance: Double, duration: TimeInterval, start: GeoPoint?, end: GeoPoint?,
                           context: ClassifierContext) -> TransportMode? {
        guard duration >= 45, distance >= silentRideDistance else { return nil }
        let speed = distance / duration
        if distance >= 45_000 && speed >= 55 { return .airplane }
        guard speed >= 3, speed <= 30, let start, let end else { return nil }
        // Both ends at stations of one bundled line: that line's kind (an above-ground train with the app
        // suspended, or a subway under ground).
        if let line = context.transit?.line(connecting: start, end, within: 350) { return line.kind.mode }
        if context.nearStation(start, within: 250), context.nearStation(end, within: 250) { return .subway }
        return nil
    }

    /// The best guess for a silence covered faster than walking that `silentMode` could not place: a line with
    /// stations at both ends, else unknown (shown as an estimated "Trip").
    static func impliedMode(distance: Double, duration: TimeInterval, start: GeoPoint, end: GeoPoint,
                            context: ClassifierContext) -> TransportMode {
        guard duration > 0 else { return .unknown }
        let speed = distance / duration
        if distance >= 45_000 && speed >= 55 { return .airplane }
        if speed >= 2.5, speed <= 35, let line = context.transit?.line(connecting: start, end, within: 400) {
            return line.kind.mode
        }
        return .unknown
    }

    static func evidence(local f: SegmentFeatures, route r: SegmentFeatures,
                         nearRail: Double) -> [TransportMode: Double] {
        guard f.duration > 0 else { return [.unknown: 1] }
        let v = 0.65 * f.p85Speed + 0.35 * f.p95Speed
        let broadSpeed = 0.7 * r.p85Speed + 0.3 * r.p95Speed
        let auto = f.share(.automotive)
        let routeAuto = r.share(.automotive)
        let sparse = f.typicalInterval > 25
        let aux = Stats.trapezoid(r.medianStopSpacing, 140, 270, 530, 750)
        let dwell = Stats.trapezoid(r.medianDwell, 6, 12, 42, 70)
        let stopDensity = Stats.trapezoid(r.stopsPerKilometer, 0.8, 1.7, 4, 6.5)
        let busPattern = dwell * (0.45 * stopDensity + 0.55 * aux)
            * (1 - 0.65 * min(1, r.stopSpacingVariation))
        let trainSpacing = Stats.trapezoid(r.medianStopSpacing, 650, 950, 6_000, 9_000)
        let smooth = 1 / (1 + 6 * r.hardAccelerationShare + max(0, r.accelerationJitter - 0.7)
                          + max(0, r.speedResidual - 0.5))
        let straight = Stats.clamp((r.straightness - 0.45) / 0.5, 0, 1)
        let railShape = smooth * (0.45 + 0.55 * straight) / (1 + r.turningPer100m / 30)
        let railPattern = max(nearRail, trainSpacing * railShape * 0.8)
        let roadGrade = abs(r.grade)
        let gradePenalty = 1 / (1 + 12 * max(0, roadGrade - 0.045))

        var s: [TransportMode: Double] = [:]
        let activeFoot = f.share(.walking) + f.share(.running)
        let foot = max(0.12, 1 - 1.45 * max(auto, routeAuto * (1 - activeFoot) * 0.85))
        let stationary = Stats.trapezoid(v, -1, 0, 0.55, 1.4) * (1 - auto)
        s[.walking] = Stats.trapezoid(v, 0.12, 0.55, 1.85, 2.8)
            * foot * (1 + 2.6 * f.share(.walking))
            + stationary * Stats.trapezoid(broadSpeed, 0.2, 0.7, 2.0, 2.8) * (0.50 + r.share(.walking))
        s[.running] = Stats.trapezoid(v, 1.95, 2.65, 4.7, 6.15)
            * foot * (0.80 + 3 * f.share(.running))
        s[.cycling] = Stats.trapezoid(v, 2.15, 3.8, 10.5, 15)
            * foot * (1.12 + 2.4 * f.share(.cycling))
            * (1 - 0.48 * f.share(.running))
            + stationary * Stats.trapezoid(broadSpeed, 3.5, 4.5, 9.5, 13)
                * max(0, 0.55 - 1.2 * routeAuto)

        // A stopped bus or a car creeping through a queue still has moving evidence nearby.
        let movingVehicle = Stats.trapezoid(v, 2.9, 6.0, 49, 85)
        let routeCarry = routeAuto * (1 - activeFoot) * (v < 0.9 ? 1.2 : 0.42)
        let carry = max(1.25 * auto, routeCarry) * Stats.trapezoid(broadSpeed, 1.1, 3, 89, 130)
        // A long crawl in a jam: slow for minutes, so nothing nearby moves fast enough to carry it, but
        // CoreMotion is sure it is a vehicle, here and around.
        let jam = 0.6 * auto * routeAuto * Stats.trapezoid(broadSpeed, -1, 0, 1.1, 3)
        let vehicle = max(movingVehicle, carry, jam) * (1 + 1.8 * auto)
        let expressway = Stats.trapezoid(r.p95Speed, 16, 23, 40, 66)
        let trafficJitter = Stats.clamp((r.accelerationJitter - 0.45) / 0.6, 0, 1)
        s[.driving] = vehicle * (0.78 + 0.55 * expressway + 0.55 * trafficJitter + 2.8 * r.hardAccelerationShare)
        let busSpeed = Stats.trapezoid(broadSpeed, 4.7, 7, 12, 17)
        let busMotion = 0.65 + 0.65 * min(1, 2 * routeAuto)
        s[.bus] = vehicle * busSpeed * busMotion * (0.15 + 2.5 * busPattern) * (0.55 + 0.45 * smooth)
        let trainSpeed = Stats.trapezoid(max(v, broadSpeed * (carry > 0 ? 0.85 : 0)), 7, 13, 89, 132)
        let highSpeedRail = Stats.trapezoid(v, 31, 49, 89, 130) * smooth
        let fastTrain = Stats.trapezoid(v, 48, 58, 91, 123) * (1 + auto)
        let stationPattern = nearRail * smooth * Stats.trapezoid(broadSpeed, 11, 16, 85, 110)
        s[.train] = max(vehicle, fastTrain) * trainSpeed
            * (0.27 + 2.2 * railPattern * railShape + 1.5 * highSpeedRail + 1.5 * stationPattern)
            * gradePenalty / (1 + max(0, r.stopsPerKilometer - 1.15))

        // An unusually high maximum supports flight only if the upper percentiles or altitude agree.
        let airSpeed = Stats.trapezoid(max(v, 0.8 * r.p95Speed), 38, 68, 345, 480)
        let airHeight = Stats.trapezoid(max(f.meanAltitude, r.meanAltitude), 400, 1_500, 18_000, 24_000)
        let sustained = v > 105 && f.maxSpeed < f.p95Speed * 2
        s[.airplane] = airSpeed * (0.20 + 3.4 * airHeight + (sustained ? 1.15 : 0))
        s[.subway] = sparse ? 0 : 0.18 * f.gapFraction * nearRail
        // Irregular chunks with mixed implied speeds can hide turns and waits between fixes.
        let ambiguity = Stats.trapezoid(broadSpeed, 1.4, 2.2, 5.5, 8)
        s[.unknown] = sparse ? 0.47 + 0.38 * ambiguity : 0.20
        return s
    }
}
