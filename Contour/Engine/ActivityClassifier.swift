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
    /// How far speed wanders from its own ±5 s average (m/s): traffic is lumpy, rail is smooth.
    var speedResidual: Double = 0
    /// Share of time accelerating or braking harder than 1.3 m/s² (cars at lights, not trains).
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
    /// Share of the time spent inside silent gaps (no fixes for 45 s or more).
    var gapFraction: Double = 0
    var impliedSpeed: Double = 0
    var motionShare: [MotionHint: Double] = [:]

    /// Climb or descent per metre travelled (negative downhill).
    var grade: Double {
        guard duration > 0, distance > 1 else { return 0 }
        return altitudeRate * duration / distance
    }

    func share(_ hint: MotionHint) -> Double { motionShare[hint] ?? 0 }

    static func compute(_ samples: [GeoSample]) -> SegmentFeatures {
        var f = SegmentFeatures()
        f.sampleCount = samples.count
        guard let first = samples.first, let last = samples.last, samples.count > 1 else { return f }
        f.duration = max(0, last.timestamp.timeIntervalSince(first.timestamp))
        let points = samples.map(\.point)
        f.distance = Geo.pathLength(points)
        f.displacement = Geo.distance(first.point, last.point)
        f.straightness = f.distance > 1 ? min(1, f.displacement / f.distance) : 1
        f.impliedSpeed = f.duration > 0 ? f.displacement / f.duration : 0

        // Speeds: trust the fix's own speed, fall back to position differences.
        var speeds: [Double] = []
        speeds.reserveCapacity(samples.count)
        for i in samples.indices {
            if samples[i].speed >= 0 {
                speeds.append(samples[i].speed)
            } else if i > 0 {
                let dt = samples[i].timestamp.timeIntervalSince(samples[i - 1].timestamp)
                speeds.append(dt > 0 ? Geo.distance(samples[i - 1], samples[i]) / dt : 0)
            } else {
                speeds.append(0)
            }
        }
        f.medianSpeed = Stats.median(speeds)
        f.p85Speed = Stats.percentile(speeds, 0.85)
        f.p95Speed = Stats.percentile(speeds, 0.95)
        let moving = speeds.filter { $0 > 0.5 }
        let movingMean = Stats.mean(moving)
        f.speedVariation = movingMean > 0 ? Stats.standardDeviation(moving) / movingMean : 0

        var accelerations: [Double] = []
        var turning = 0.0
        var stops = 0
        var stoppedTime = 0.0
        var currentStop = 0.0
        var stopCounted = false
        var gapTime = 0.0
        var motionTime: [MotionHint: Double] = [:]
        var motionTotal = 0.0
        for i in 1..<samples.count {
            let a = samples[i - 1], b = samples[i]
            let dt = b.timestamp.timeIntervalSince(a.timestamp)
            guard dt > 0 else { continue }
            if dt >= 45 { gapTime += dt }
            if dt <= 6 { accelerations.append((speeds[i] - speeds[i - 1]) / dt) }
            if speeds[i] < 0.6 {
                let step = min(dt, 30)
                stoppedTime += step
                currentStop += step
                if currentStop >= 8 && !stopCounted { stops += 1; stopCounted = true }
            } else if speeds[i] > 1.0 {
                currentStop = 0
                stopCounted = false
            }
            let w = min(dt, 30) * max(0.3, a.motionConfidence)
            motionTime[a.motion, default: 0] += w
            motionTotal += w
        }
        f.accelerationJitter = Stats.standardDeviation(accelerations)
        turning = chordTurning(points)
        f.turningPer100m = f.distance > 20 ? turning / (f.distance / 100) : 0
        (f.speedResidual, f.hardAccelerationShare) = smoothness(samples, speeds)
        f.stopsPerKilometer = f.distance > 50 ? Double(stops) / (f.distance / 1000) : 0
        f.stoppedFraction = f.duration > 0 ? min(1, stoppedTime / f.duration) : 0
        f.gapFraction = f.duration > 0 ? min(1, gapTime / f.duration) : 0
        if motionTotal > 0 {
            for (k, v) in motionTime { f.motionShare[k] = v / motionTotal }
        }

        // Altitude: robust slope and hysteresis gain/loss.
        let t0 = first.timestamp
        let ts = samples.map { $0.timestamp.timeIntervalSince(t0) }
        let alts = samples.map(\.altitude)
        f.meanAltitude = Stats.mean(alts)
        let tMean = Stats.mean(ts)
        var num = 0.0, den = 0.0
        for i in samples.indices {
            num += (ts[i] - tMean) * (alts[i] - f.meanAltitude)
            den += (ts[i] - tMean) * (ts[i] - tMean)
        }
        f.altitudeRate = den > 0 ? num / den : 0
        let (gain, loss) = ItemStats.elevationChange(alts, threshold: 3)
        f.verticalGain = gain
        f.verticalDrop = loss
        return f
    }
}

extension SegmentFeatures {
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

    /// Speed residual against a ±5 s moving average, and the share of hard acceleration over ~3 s baselines.
    static func smoothness(_ samples: [GeoSample], _ speeds: [Double]) -> (residual: Double, hardShare: Double) {
        guard samples.count > 4 else { return (0, 0) }
        var residuals: [Double] = []
        var hard = 0, counted = 0
        var lo = 0, hi = 0
        var j = 0
        for i in samples.indices {
            let t = samples[i].timestamp
            while lo < i && t.timeIntervalSince(samples[lo].timestamp) > 5 { lo += 1 }
            if hi < i { hi = i }
            while hi + 1 < samples.count && samples[hi + 1].timestamp.timeIntervalSince(t) <= 5 { hi += 1 }
            if hi - lo >= 2 && samples[hi].timestamp.timeIntervalSince(samples[lo].timestamp) <= 14 {
                let avg = speeds[lo...hi].reduce(0, +) / Double(hi - lo + 1)
                residuals.append(speeds[i] - avg)
            }
            if j < i { j = i }
            while j + 1 < samples.count && samples[j].timestamp.timeIntervalSince(t) < 3 { j += 1 }
            let dt = samples[j].timestamp.timeIntervalSince(t)
            if dt >= 2 && dt <= 6 {
                counted += 1
                if abs(speeds[j] - speeds[i]) / dt > 1.3 { hard += 1 }
            }
        }
        let residual = residuals.isEmpty ? 0 : sqrt(residuals.reduce(0) { $0 + $1 * $1 } / Double(residuals.count))
        return (residual, counted > 0 ? Double(hard) / Double(counted) : 0)
    }
}

/// Things outside the samples that help: nearby rail stations, a mountain day.
struct ClassifierContext {
    /// Metres from a point to the nearest rail or subway station, nil when unknown.
    var stationDistance: ((GeoPoint) -> Double?)?
    var isMountainDay = false

    init(stationDistance: ((GeoPoint) -> Double?)? = nil, isMountainDay: Bool = false) {
        self.stationDistance = stationDistance
        self.isMountainDay = isMountainDay
    }

    func nearStation(_ p: GeoPoint, within meters: Double = 350) -> Bool {
        guard let d = stationDistance?(p) else { return false }
        return d <= meters
    }
}

/// Broad classes used to find where one way of moving ends and the next begins.
enum CoarseMotion: String, Sendable {
    case still, foot, run, cycle, vehicle, air, ski, lift
}

/// Rule-based transport classifier: fuzzy speed bands, CoreMotion's opinion, and the shape of the movement
/// (stops per km for buses, smooth straight running for trains, grade for ski runs and lifts).
enum ActivityClassifier {
    static func scores(for f: SegmentFeatures, start: GeoPoint?, end: GeoPoint?,
                       context: ClassifierContext) -> [TransportMode: Double] {
        var s: [TransportMode: Double] = [:]
        let v = f.p85Speed
        let walkM = f.share(.walking), runM = f.share(.running), cycM = f.share(.cycling)
        let autoM = f.share(.automotive), stillM = f.share(.stationary), unknownM = f.share(.unknown)

        // Long silent gaps: subway under ground, or a flight with the phone off.
        if f.gapFraction > 0.5 && f.displacement > 500 {
            if f.impliedSpeed > 45 && f.displacement > 50_000 {
                s[.airplane] = 1.5
            } else if f.impliedSpeed >= 2.5 && f.impliedSpeed <= 35 {
                var subway = 1.0
                if let a = start, context.nearStation(a) { subway += 0.4 }
                if let b = end, context.nearStation(b) { subway += 0.4 }
                s[.subway] = subway
                s[.driving] = 0.35
            } else {
                s[.unknown] = 0.5
            }
            return s
        }

        s[.walking] = Stats.trapezoid(v, 0.15, 0.6, 2.1, 3.0) * (0.35 + 1.3 * walkM + 0.25 * stillM)
        s[.running] = Stats.trapezoid(v, 1.9, 2.5, 5.4, 7.5) * (0.25 + 1.6 * runM + 0.2 * walkM)
        s[.cycling] = Stats.trapezoid(v, 2.4, 3.6, 9.5, 14) * (0.3 + 1.6 * cycM + 0.15 * unknownM)

        let vehicle = 0.35 + 1.2 * autoM + 0.2 * unknownM + 0.1 * stillM
        let smooth = min(Stats.clamp(1 - (f.speedResidual - 0.2) / 0.45, 0, 1),
                         Stats.clamp(1 - f.hardAccelerationShare / 0.08, 0, 1))
        var train = Stats.trapezoid(v, 6, 10.5, 90, 115) * vehicle
        train *= 0.55 + 0.45 * smooth
        train *= f.stopsPerKilometer < 1.3 ? 1.1 : 0.6
        train *= f.turningPer100m < 25 ? 1.1 : 0.75
        train *= f.straightness > 0.7 ? 1.05 : 0.85
        var stationEnds = 0
        if let a = start, context.nearStation(a) { stationEnds += 1 }
        if let b = end, context.nearStation(b) { stationEnds += 1 }
        train *= [0.85, 1.2, 1.55][stationEnds]
        s[.train] = train

        var bus = Stats.trapezoid(v, 3, 5.5, 14.5, 19) * vehicle
        bus *= (f.stopsPerKilometer >= 1.6 && f.stopsPerKilometer <= 6) ? 1.35 : 0.65
        bus *= f.p95Speed < 16.5 ? 1.05 : 0.7
        s[.bus] = bus

        var driving = Stats.trapezoid(v, 3.5, 7.5, 48, 70) * vehicle
        driving *= f.stopsPerKilometer > 3.5 ? 0.85 : 1.0
        driving *= f.p95Speed > 16 ? 1.15 : 1.0
        driving *= 0.85 + 0.25 * (1 - smooth)
        s[.driving] = driving

        s[.airplane] = Stats.trapezoid(v, 40, 75, 400, 520) * (f.meanAltitude > 2_500 ? 1.6 : 1.0)

        // Ski runs drop steeply at speed; lifts climb steeply in a straight line at a steady pace.
        let grade = f.grade
        if f.duration >= 20 {
            if grade < -0.10 && f.altitudeRate < -0.4 && v > 3 {
                s[.skiing] = 1.0 + (context.isMountainDay ? 0.6 : 0) + min(0.4, -grade)
            }
            if grade > 0.12 && f.altitudeRate > 0.3 && f.straightness > 0.9 && f.speedVariation < 0.45
                && f.medianSpeed > 0.8 && f.medianSpeed < 8 {
                s[.lift] = 1.0 + (context.isMountainDay ? 0.6 : 0)
            }
        }
        return s
    }

    static func classify(_ samples: [GeoSample], context: ClassifierContext = ClassifierContext())
        -> (mode: TransportMode, confidence: Double) {
        let f = SegmentFeatures.compute(samples)
        return classify(features: f, start: samples.first?.point, end: samples.last?.point, context: context)
    }

    static func classify(features f: SegmentFeatures, start: GeoPoint?, end: GeoPoint?,
                         context: ClassifierContext) -> (mode: TransportMode, confidence: Double) {
        let s = scores(for: f, start: start, end: end, context: context)
        let total = s.values.reduce(0, +)
        guard let best = s.max(by: { $0.value < $1.value }), best.value > 0.12 else { return (.unknown, 0) }
        return (best.key, total > 0 ? best.value / total : 0)
    }

    static func coarse(_ mode: TransportMode) -> CoarseMotion {
        switch mode {
        case .walking: return .foot
        case .running: return .run
        case .cycling: return .cycle
        case .driving, .bus, .train, .subway: return .vehicle
        case .airplane: return .air
        case .skiing: return .ski
        case .lift: return .lift
        case .unknown: return .still
        }
    }

    /// Modes a coarse class may resolve to once the whole leg is known.
    static func members(of coarse: CoarseMotion) -> [TransportMode] {
        switch coarse {
        case .still: return [.walking]
        case .foot: return [.walking]
        case .run: return [.running]
        case .cycle: return [.cycling]
        case .vehicle: return [.driving, .bus, .train, .subway]
        case .air: return [.airplane]
        case .ski: return [.skiing]
        case .lift: return [.lift]
        }
    }

    /// Labels every sample with a coarse class using a sliding window of about ±45 s.
    static func coarseLabels(_ samples: [GeoSample], context: ClassifierContext,
                             halfWindow: TimeInterval = 45) -> [CoarseMotion] {
        guard !samples.isEmpty else { return [] }
        var labels = [CoarseMotion](repeating: .still, count: samples.count)
        var anchors: [(index: Int, label: CoarseMotion)] = []
        var lo = 0, hi = 0
        var lastAnchorTime: Date?
        for i in samples.indices {
            let t = samples[i].timestamp
            if let la = lastAnchorTime, t.timeIntervalSince(la) < 8, i != samples.count - 1 { continue }
            lastAnchorTime = t
            while lo < i && t.timeIntervalSince(samples[lo].timestamp) > halfWindow { lo += 1 }
            if hi < i { hi = i }
            while hi + 1 < samples.count && samples[hi + 1].timestamp.timeIntervalSince(t) <= halfWindow { hi += 1 }
            let window = Array(samples[lo...hi])
            let f = SegmentFeatures.compute(window)
            let label: CoarseMotion
            if window.count < 2 || (f.p85Speed < 0.45 && f.share(.walking) + f.share(.running) < 0.5) {
                label = .still
            } else {
                label = coarse(classify(features: f, start: window.first?.point, end: window.last?.point,
                                        context: context).mode)
            }
            anchors.append((i, label))
        }
        // Each sample takes the label of the nearest anchor.
        var a = 0
        for i in samples.indices {
            while a + 1 < anchors.count && abs(anchors[a + 1].index - i) <= abs(anchors[a].index - i) { a += 1 }
            labels[i] = anchors[a].label
        }
        return labels
    }

    struct Run: Equatable {
        var label: CoarseMotion
        var start: Int
        var end: Int
    }

    /// Collapses noisy labels into runs: short runs are absorbed by the neighbour that suits them best.
    static func smooth(_ labels: [CoarseMotion], samples: [GeoSample]) -> [Run] {
        guard !labels.isEmpty else { return [] }
        var runs: [Run] = []
        for (i, l) in labels.enumerated() {
            if let last = runs.last, last.label == l {
                runs[runs.count - 1].end = i
            } else {
                runs.append(Run(label: l, start: i, end: i))
            }
        }
        func duration(_ r: Run) -> TimeInterval {
            let endTime = r.end + 1 < samples.count ? samples[r.end + 1].timestamp : samples[r.end].timestamp
            return endTime.timeIntervalSince(samples[r.start].timestamp)
        }
        func length(_ r: Run) -> Double {
            Geo.pathLength(samples[r.start...r.end].map(\.point))
        }
        func minimumDuration(_ l: CoarseMotion) -> TimeInterval {
            switch l {
            case .still: return 600
            case .foot: return 50
            case .run, .cycle: return 90
            case .vehicle: return 100
            case .air: return 300
            case .ski, .lift: return 40
            }
        }
        func affinity(_ a: CoarseMotion, _ b: CoarseMotion) -> Int {
            if a == b { return 3 }
            switch (a, b) {
            case (.still, _), (_, .still): return 2
            case (.foot, .run), (.run, .foot), (.run, .cycle), (.cycle, .run): return 2
            case (.ski, .lift), (.lift, .ski): return 0
            default: return 1
            }
        }
        var changed = true
        while changed && runs.count > 1 {
            changed = false
            // Shortest offending run first, so tiny blips go before real legs.
            var worst: Int?
            var worstDuration = Double.infinity
            for (i, r) in runs.enumerated() {
                let d = duration(r)
                if d < minimumDuration(r.label) && !(r.label == .foot && length(r) > 120)
                    && !(r.label == .vehicle && length(r) > 1_200) && d < worstDuration {
                    worst = i
                    worstDuration = d
                }
            }
            guard let w = worst else { break }
            let r = runs[w]
            if w == 0 {
                runs[1].start = r.start
            } else if w == runs.count - 1 {
                runs[w - 1].end = r.end
            } else {
                let p = runs[w - 1], n = runs[w + 1]
                let ap = affinity(r.label, p.label), an = affinity(r.label, n.label)
                if ap > an || (ap == an && duration(p) >= duration(n)) {
                    runs[w - 1].end = r.end
                } else {
                    runs[w + 1].start = r.start
                }
            }
            runs.remove(at: w)
            changed = true
            // Re-merge neighbours that now share a label.
            var merged: [Run] = []
            for run in runs {
                if let last = merged.last, last.label == run.label {
                    merged[merged.count - 1].end = run.end
                } else {
                    merged.append(run)
                }
            }
            runs = merged
        }
        return runs
    }
}
