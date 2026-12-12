import Foundation

/// A timestamped track shared by the short speed windows and the longer stop-pattern windows.
struct ModeTrack {
    let samples: [GeoSample]
    let times: [TimeInterval]
    let intervals: [TimeInterval]
    let speeds: [Double]
    let distances: [Double]
    let tunnelCandidates: Set<Int>
    let silenceThreshold: TimeInterval
    let typicalInterval: TimeInterval

    init(_ samples: [GeoSample]) {
        self.samples = samples
        let origin = samples.first?.timestamp ?? .distantPast
        let times = samples.map { $0.timestamp.timeIntervalSince(origin) }
        self.times = times
        let intervals = times.indices.dropLast().map { max(0, times[$0 + 1] - times[$0]) }
        self.intervals = intervals
        let cadence = Stats.median(intervals.filter { $0 > 0 })
        typicalInterval = cadence
        let silenceThreshold = max(45, cadence * 6)
        self.silenceThreshold = silenceThreshold

        let steps = intervals.indices.map { Geo.distance(samples[$0], samples[$0 + 1]) }
        var low = 0, high = 0
        var speeds: [Double] = []
        speeds.reserveCapacity(intervals.count)
        for i in intervals.indices {
            let sample = samples[i + 1]
            let dt = intervals[i]
            if sample.speed.isFinite && sample.speed >= 0 {
                speeds.append(sample.speed)
            } else if dt >= 12 {
                speeds.append(steps[i] / dt)
            } else {
                // A single short position difference mostly measures GPS jitter at walking speed.
                while low < i && times[i] - times[low] > 7 { low += 1 }
                if high <= i { high = i + 1 }
                while high + 1 < times.count && times[high + 1] - times[i + 1] <= 7 { high += 1 }
                let span = times[high] - times[low]
                let chord = Geo.distance(samples[low], samples[high])
                let noise = min(30, (samples[low].horizontalAccuracy + samples[high].horizontalAccuracy) / 2)
                speeds.append(span > 0 ? sqrt(max(0, chord * chord - noise * noise)) / span : 0)
            }
        }
        self.speeds = speeds
        var path = [0.0]
        for i in intervals.indices {
            let step = intervals[i] >= silenceThreshold ? steps[i] : speeds[i] * intervals[i]
            path.append(path.last! + step)
        }
        distances = path

        // Without a station map, repeated plausibly spaced silences bracketed by slow
        // platform-like approaches are evidence for a subway, with lower confidence.
        var bracketed = Set<Int>()
        let candidates = intervals.indices.filter { i in
            let dt = intervals[i]
            guard dt >= max(50, silenceThreshold), dt <= 260, (550...3_000).contains(steps[i]),
                  (3...24).contains(steps[i] / dt) else { return false }
            let before = intervals.indices[max(0, i - 45)..<i].reversed()
                .prefix { times[i] - times[$0 + 1] <= 45 && intervals[$0] <= 12 }
            let after = intervals.indices[(i + 1)..<min(i + 46, intervals.count)]
                .prefix { times[$0] - times[i + 1] <= 45 && intervals[$0] <= 12 }
            let slowBefore = before.contains { speeds[$0] < 2 }
            let slowAfter = after.contains { speeds[$0] < 2 }
            if slowBefore && slowAfter { bracketed.insert(i) }
            return slowBefore || slowAfter
        }
        var repeated: Set<Int> = []
        for (a, b) in zip(candidates, candidates.dropFirst())
            where times[b] - times[a + 1] < 150 && (bracketed.contains(a) || bracketed.contains(b)) {
            repeated.insert(a)
            repeated.insert(b)
        }
        tunnelCandidates = repeated
    }

    func features(_ range: ClosedRange<Int>) -> SegmentFeatures {
        var f = SegmentFeatures()
        f.sampleCount = range.count
        let (first, last) = (range.lowerBound, range.upperBound)
        f.duration = times[last] - times[first]
        guard f.duration > 0 else { return f }
        f.distance = distances[last] - distances[first]
        f.displacement = Geo.distance(samples[first], samples[last])
        f.impliedSpeed = f.displacement / f.duration
        f.typicalInterval = typicalInterval

        var speedsByTime: [(value: Double, seconds: Double)] = []
        var moving: [Double] = []
        var accelerations: [Double] = []
        var hardTime = 0.0, accelerationTime = 0.0
        var residualTime = 0.0, squaredResidual = 0.0
        var observedTime = 0.0, gapTime = 0.0, stoppedTime = 0.0
        var stopStart: Int?
        var stops: [(index: Int, dwell: Double)] = []
        var anchors = [samples[first].point]

        func endStop(at i: Int) {
            guard let start = stopStart else { return }
            let dwell = times[i] - times[start]
            stoppedTime += dwell
            if dwell >= 8 { stops.append((start + (i - start) / 2, dwell)) }
            stopStart = nil
        }

        for i in first..<last {
            let dt = intervals[i]
            guard dt > 0 else { continue }
            if dt >= silenceThreshold {
                gapTime += dt
                if tunnelCandidates.contains(i) { f.tunnelFraction += dt / f.duration }
                endStop(at: i)
            } else {
                let speed = speeds[i]
                observedTime += dt
                speedsByTime.append((speed, dt))
                if speed > 0.6 { moving.append(speed) }
                if speed < 0.65 && dt <= 12 {
                    if stopStart == nil { stopStart = i }
                } else if speed > 0.95 || dt > 12 {
                    endStop(at: i)
                }
                if i > first && dt <= 6 && intervals[i - 1] > 0 && intervals[i - 1] <= 6 {
                    let acceleration = (speed - speeds[i - 1]) / dt
                    accelerations.append(acceleration)
                    accelerationTime += dt
                    if abs(acceleration) > 1.4 { hardTime += dt }
                    if i + 1 < last && intervals[i + 1] > 0 && intervals[i + 1] <= 6 {
                        let trend = speeds[i - 1] + (speeds[i + 1] - speeds[i - 1]) * dt / (dt + intervals[i + 1])
                        let residual = speed - trend
                        squaredResidual += residual * residual * dt
                        residualTime += dt
                    }
                }
                let sample = samples[i + 1]
                let hintWeight = min(1, max(0, sample.motionConfidence))
                if hintWeight > 0 {
                    f.motionShare[sample.motion, default: 0] += min(dt, 12) * hintWeight / f.duration
                }
            }
            let point = samples[i + 1].point
            let chord = Geo.distance(anchors.last!, point)
            // An isolated urban-canyon jump should not create two bends.
            if i + 1 < last && sampleIsOutlier(at: i + 1) { continue }
            if chord >= 55 { anchors.append(point) }
        }
        endStop(at: last)
        f.stoppedFraction = stoppedTime / f.duration
        f.gapFraction = gapTime / f.duration
        f.stopsPerKilometer = f.distance > 70 ? 1_000 * Double(stops.count) / f.distance : 0
        f.stopPoints = stops.map { samples[$0.index].point }
        f.medianDwell = Stats.median(stops.map(\.dwell))
        let spacing = zip(stops, stops.dropFirst()).map { distances[$1.index] - distances[$0.index] }
        f.medianStopSpacing = Stats.median(spacing)
        f.stopSpacingVariation = variation(of: spacing)
        f.speedVariation = variation(of: moving)
        f.accelerationJitter = Stats.standardDeviation(accelerations)
        f.speedResidual = residualTime > 0 ? sqrt(squaredResidual / residualTime) : 0
        f.hardAccelerationShare = accelerationTime > 0 ? hardTime / accelerationTime : 0
        let tail = samples[last].point
        anchors.append(tail)
        let chordLength = Geo.pathLength(anchors)
        f.straightness = chordLength > 1 ? min(1, f.displacement / chordLength) : 1
        f.turningPer100m = chordLength > 100 ? SegmentFeatures.chordTurning(anchors, chord: 55) * 100 / chordLength : 0

        let sorted = speedsByTime.sorted { $0.value < $1.value }
        f.medianSpeed = percentile(sorted, total: observedTime, fraction: 0.5)
        f.p85Speed = percentile(sorted, total: observedTime, fraction: 0.85)
        f.p95Speed = percentile(sorted, total: observedTime, fraction: 0.95)
        f.maxSpeed = sorted.last?.value ?? 0
        if sorted.isEmpty {
            // A gap-only window still carries displacement and elapsed time.
            f.medianSpeed = f.impliedSpeed
            f.p85Speed = f.impliedSpeed
            f.p95Speed = f.impliedSpeed
            f.maxSpeed = f.impliedSpeed
        }

        let altitude = samples[range].map(\.altitude)
        f.meanAltitude = Stats.mean(altitude)
        let averageTime = times[range].reduce(0, +) / Double(range.count)
        var covariance = 0.0, timeVariance = 0.0
        for i in range {
            let t = times[i] - averageTime
            covariance += t * (samples[i].altitude - f.meanAltitude)
            timeVariance += t * t
        }
        f.altitudeRate = timeVariance > 0 ? covariance / timeVariance : 0
        (f.verticalGain, f.verticalDrop) = ItemStats.elevationChange(altitude, threshold: 3)
        return f
    }

    private func sampleIsOutlier(at i: Int) -> Bool {
        guard samples[i].horizontalAccuracy > 20, intervals[i - 1] <= 8, intervals[i] <= 8 else { return false }
        let point = samples[i].point
        let before = samples[i - 1].point, after = samples[i + 1].point
        let span = intervals[i - 1] + intervals[i]
        guard span > 0 else { return false }
        let expected = Geo.interpolate(before, after, intervals[i - 1] / span)
        return Geo.distance(point, expected) > max(40, Geo.distance(before, after) * 0.6)
    }

    private func variation(of values: [Double]) -> Double {
        let mean = Stats.mean(values)
        return mean > 0 ? Stats.standardDeviation(values) / mean : 0
    }

    private func percentile(_ sorted: [(value: Double, seconds: Double)], total: Double, fraction: Double) -> Double {
        var elapsed = 0.0
        for entry in sorted {
            elapsed += entry.seconds
            if elapsed >= total * fraction { return entry.value }
        }
        return 0
    }
}
