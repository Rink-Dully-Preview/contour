import Foundation
@testable import ContourCore

/// Time intervals are ground truth from the simulated traveller, independent of GPS sampling and noise.
struct SyntheticTrack {
    enum Route: String, CaseIterable {
        case walk, run, streetBike, riverBike, cityCar, expressway, bus, localTrain, expressTrain, subway, flight

        var mode: TransportMode {
            switch self {
            case .walk: return .walking
            case .run: return .running
            case .streetBike, .riverBike: return .cycling
            case .cityCar, .expressway: return .driving
            case .bus: return .bus
            case .localTrain, .expressTrain: return .train
            case .subway: return .subway
            case .flight: return .airplane
            }
        }

        var cruise: Double {
            switch self {
            case .walk: return 1.45
            case .run: return 3.25
            case .streetBike: return 5.1
            case .riverBike: return 9.2
            case .cityCar: return 11
            case .expressway: return 27
            case .bus: return 9
            case .localTrain: return 21
            case .expressTrain: return 36
            case .subway: return 17
            case .flight: return 205
            }
        }

        var acceleration: Double {
            switch self {
            case .walk, .run: return 0.9
            case .streetBike, .riverBike: return 0.7
            case .bus: return 0.85
            case .cityCar: return 1.8
            case .expressway: return 1.4
            case .localTrain, .expressTrain, .subway: return 0.85
            case .flight: return 2.0
            }
        }

        var rail: Bool { mode == .train || mode == .subway }

        var motion: MotionHint {
            switch mode {
            case .walking: return .walking
            case .running: return .running
            case .cycling: return .cycling
            case .airplane: return .unknown
            default: return .automotive
            }
        }

        /// Travel distances in metres and dwell durations in seconds.
        func stages(using random: inout SeededRandom) -> [(length: Double, dwell: Int)] {
            let configuration: (count: Int, length: ClosedRange<Double>, dwell: ClosedRange<Double>)
            switch self {
            case .walk: configuration = (3, 100...220, 7...22)
            case .run: configuration = (4, 200...450, 8...24)
            case .streetBike: configuration = (6, 160...480, 9...30)
            case .riverBike: configuration = (2, 1_600...3_000, 2...8)
            case .cityCar: configuration = (7, 130...700, 5...46)
            case .expressway: configuration = (1, 6_000...11_000, 0...0)
            case .bus: configuration = (8, 300...500, 10...40)
            case .localTrain: configuration = (4, 1_050...1_900, 18...35)
            case .expressTrain: configuration = (3, 3_800...7_000, 20...42)
            case .subway: configuration = (4, 1_100...1_900, 19...40)
            case .flight: configuration = (1, 250_000...390_000, 0...0)
            }
            return (0..<configuration.count).map { index in
                let length = random.uniform(configuration.length.lowerBound, configuration.length.upperBound)
                let dwell = random.uniform(configuration.dwell.lowerBound, configuration.dwell.upperBound)
                return (length, index + 1 == configuration.count ? 0 : Int(dwell.rounded()))
            }
        }
    }

    struct Leg {
        let mode: TransportMode
        let start: Date
        let end: Date
    }

    var samples: [GeoSample] = []
    var truth: [Leg] = []
    var stations: [GeoPoint] = []

    var context: ClassifierContext {
        let stations = stations
        return ClassifierContext { point in stations.lazy.map { Geo.distance(point, $0) }.min() }
    }

    static func generate(_ routes: [Route], seed: UInt64, cadence: Int?) -> SyntheticTrack {
        var builder = Builder(random: SeededRandom(seed: seed))
        builder.make(routes)
        return builder.track(cadence: cadence)
    }

    private struct Fix {
        let point: GeoPoint
        let altitude: Double
        let speed: Double
        let motion: MotionHint
        let visible: Bool
    }

    private struct Builder {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        var random: SeededRandom
        var track = SyntheticTrack()
        // Public Tokyo Bay waterfront origin. Every road, stop and station here is simulated.
        var point = GeoPoint(35.631, 139.779)
        var fixes: [Fix] = []

        mutating func make(_ routes: [Route]) {
            for route in routes {
                let beginning = fixes.count
                let stages = route.stages(using: &random)
                let length = stages.reduce(0) { $0 + $1.length }
                let path = geometry(for: route, length: length)
                let distances = Geo.cumulativeDistances(path)
                let scale = distances.last! / length
                let cruise = route.cruise * random.uniform(0.88, 1.12)
                if route.rail { track.stations.append(point) }
                var traveled = 0.0
                for (index, stage) in stages.enumerated() {
                    let end = traveled + stage.length
                    var speed = 0.0
                    var elapsed = 0
                    while traveled < end {
                        let fraction = traveled / length
                        let target = targetSpeed(route, cruise: cruise, stage: index, elapsed: elapsed, fraction: fraction)
                        let braking = sqrt(2 * route.acceleration * (end - traveled))
                        speed += Stats.clamp(min(target, braking) - speed, -route.acceleration, route.acceleration)
                        traveled = min(end, traveled + max(0.4, speed))
                        point = Geo.point(along: path, cumulative: distances, at: traveled * scale / distances.last!)!
                        let atPortal = elapsed < 8 || end - traveled < 55
                        emit(route, speed: speed, fraction: fraction, visible: route != .subway || atPortal)
                        elapsed += 1
                    }
                    if route.rail { track.stations.append(point) }
                    for _ in 0..<stage.dwell { emit(route, speed: 0, fraction: traveled / length, visible: true) }
                }
                track.truth.append(Leg(mode: route.mode, start: start.addingTimeInterval(Double(beginning)),
                                       end: start.addingTimeInterval(Double(fixes.count))))
            }
            if let last = fixes.last { fixes.append(last) }
        }

        func targetSpeed(_ route: Route, cruise: Double, stage: Int, elapsed: Int, fraction: Double) -> Double {
            let t = Double(elapsed)
            switch route {
            case .streetBike where stage == 2: return cruise * 0.55
            case .cityCar where stage == 2 || stage == 3:
                // A queue with repeated waves of braking, rather than scheduled stops.
                return 2.0 + 1.8 * sin(t / 3.5)
            case .cityCar: return cruise * (1 + 0.24 * sin(t / 4))
            case .bus: return cruise * (0.93 + 0.13 * sin(t / 7))
            case .flight: return cruise * min(1, 0.35 + min(fraction, 1 - fraction) * 4)
            default: return cruise * (1 + (route.rail ? 0.025 : 0.08) * sin(t / 9))
            }
        }

        mutating func geometry(for route: Route, length: Double) -> [GeoPoint] {
            var points = [point]
            var remaining = length
            let heading = random.uniform(10, 350)
            let street = [.walk, .run, .streetBike, .bus, .cityCar].contains(route)
            let blockLength = street ? 105.0 : route == .flight ? 30_000 : 280
            while remaining > 0 {
                let step = min(remaining, random.uniform(0.65, 1.5) * blockLength)
                let turn = street
                    ? [0.0, 80, 0, -85][(points.count - 1) % 4] + random.uniform(-12, 12)
                    : 14 * sin(Double(points.count) / 5) + random.uniform(-3, 3)
                points.append(Geo.destination(from: points.last!, distance: step, bearing: heading + turn))
                remaining -= step
            }
            return points
        }

        mutating func emit(_ route: Route, speed: Double, fraction: Double, visible: Bool) {
            let altitude = route == .flight
                ? 20 + min(9_600, 48_000 * min(fraction, 1 - fraction))
                : 18 + 7 * sin(fraction * 9) + 4 * sin(fraction * 19)
            fixes.append(Fix(point: point, altitude: altitude, speed: speed, motion: route.motion, visible: visible))
        }

        mutating func track(cadence: Int?) -> SyntheticTrack {
            var index = 0
            var east = 0.0, north = 0.0
            while index < fixes.count {
                let fix = fixes[index]
                if fix.visible {
                    let sigma = random.uniform(5, 15)
                    east = east * 0.65 + random.gaussian() * sigma * 0.55
                    north = north * 0.65 + random.gaussian() * sigma * 0.55
                    let outlier = random.uniform() < 0.009 ? random.uniform(35, 95) : 0
                    let point = LocalProjection(origin: fix.point).unproject(x: east + outlier, y: north - outlier / 2)
                    let hint = random.uniform()
                    let motion: MotionHint
                    if cadence == nil || hint < 0.12 { motion = .unknown }
                    else if fix.speed < 0.35 && hint < 0.8 { motion = .stationary }
                    else if fix.motion == .cycling && hint < 0.85 { motion = hint < 0.45 ? .walking : .unknown }
                    else if hint < 0.20 { motion = fix.motion == .automotive ? .unknown : .walking }
                    else { motion = fix.motion }
                    track.samples.append(GeoSample(
                        timestamp: start.addingTimeInterval(Double(index)), latitude: point.latitude,
                        longitude: point.longitude, altitude: fix.altitude + random.gaussian() * 1.4,
                        horizontalAccuracy: sigma + outlier / 3,
                        speed: cadence == nil ? -1 : max(0, fix.speed + random.gaussian() * 0.19),
                        motion: motion, motionConfidence: motion == .unknown ? 0 : random.uniform(0.45, 0.98)
                    ))
                }
                guard index < fixes.count - 1 else { break }
                index = min(fixes.count - 1, index + (cadence ?? Int(random.uniform(60, 301))))
            }
            return track
        }
    }
}
