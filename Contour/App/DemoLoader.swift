import Foundation
import SwiftData

/// Fills an in-memory store with synthetic days built from public landmarks (see `DemoScenario`), run through the
/// same filter, segmenter and ski analyzer as real data. Nothing here touches the person's real timeline.
@MainActor
enum DemoLoader {
    enum Kind { case city, ski }

    static func load(into model: AppModel) {
        let context = model.context
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        model.stations.seeded = DemoScenario.stations
        let days: [(offset: Int, kind: Kind, seed: UInt64)] = [
            (9, .city, 23), (6, .city, 19), (3, .ski, 7), (2, .city, 11), (1, .city, 2026),
        ]
        for day in days {
            guard let date = calendar.date(byAdding: .day, value: -day.offset, to: today) else { continue }
            let raw = day.kind == .ski
                ? DemoScenario.skiDay(on: date, calendar: calendar)
                : DemoScenario.cityDay(on: date, calendar: calendar, seed: day.seed)
            var filter = KalmanFilter2D()
            let smooth = raw.compactMap {
                filter.process($0, accelerationVariance: KalmanFilter2D.accelerationVariance(for: $0.motion,
                                                                                            speed: max(0, $0.speed)))
            }
            let drafts = TimelineSegmenter.segment(smooth, context: DemoScenario.context)
            let samples = smooth.map { LocationSample($0) }
            for s in samples { context.insert(s) }
            let items = TimelineWriter.insert(drafts, samples: samples, closed: true, into: context)
            for item in items { decorate(item, model: model, seed: day.seed) }
            model.fog.reveal(smooth)
            for (i, s) in smooth.enumerated() where i % 25 == 0 {
                model.fog.setLocality(DemoScenario.locality(for: s.point), forTileOf: s.point)
            }
        }
        try? context.save()
        model.live = LiveStatus(isTracking: false, powerState: .sleeping, mode: nil, placeName: "Demo data",
                                since: nil, speed: 0, tripDistance: 0, todayDistance: 0, altitude: nil)
    }

    /// Names visits after their landmark and adds plausible photos and health numbers.
    private static func decorate(_ item: TimelineItem, model: AppModel, seed: UInt64) {
        var rng = SeededRandom(seed: seed &+ UInt64(abs(item.startDate.timeIntervalSince1970)))
        if item.isVisit {
            if model.learner.attach(item) == nil, let landmark = DemoScenario.landmarkName(near: item.center) {
                model.learner.createPlace(for: item, name: landmark.name, category: landmark.category, source: "demo",
                                          locality: landmark.locality)
            }
            if item.duration > 40 * 60, let name = item.place?.name {
                let count = 2 + Int(rng.uniform() * 4)
                item.photoIDs = (1...count).map { "demo:\(name)-\(Int(item.startDate.timeIntervalSince1970))-\($0)" }
            }
            item.steps = Int(item.duration / 60 * rng.uniform(3, 12))
            item.heartRateAverage = rng.uniform(68, 84)
            item.heartRateMax = (item.heartRateAverage ?? 75) + rng.uniform(10, 30)
            item.activeEnergy = item.duration / 60 * rng.uniform(0.6, 1.4)
        } else {
            let mode = item.mode
            let strideLength: Double = mode == .running ? 1.1 : 0.74
            if mode.isHumanPowered && mode != .cycling { item.steps = Int(item.distance / strideLength) }
            item.heartRateAverage = mode == .running ? rng.uniform(148, 162)
                : mode == .skiing ? rng.uniform(118, 140)
                : mode == .cycling ? rng.uniform(120, 135) : rng.uniform(78, 98)
            item.heartRateMax = (item.heartRateAverage ?? 90) + rng.uniform(8, 22)
            let perMinute: Double = mode == .running ? 11 : mode == .skiing ? 8 : mode == .cycling ? 7
                : mode == .walking ? 4.5 : 1.4
            item.activeEnergy = item.duration / 60 * perMinute
            if mode == .walking { item.flightsClimbed = Int(rng.uniform(0, 4)) }
        }
        item.healthFetchedAt = Date()
        item.photosFetchedAt = Date()
    }
}
