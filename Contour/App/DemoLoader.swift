import Foundation
import SwiftData
import os

/// Fills an in-memory store with synthetic days built from public landmarks (see `DemoScenario`), run through the
/// same filter, segmenter and ski analyzer as real data. Nothing here touches the person's real timeline.
@MainActor
enum DemoLoader {
    enum Kind: Sendable { case city, ski }

    struct DayPlan: Sendable {
        let offset: Int
        let kind: Kind
        let seed: UInt64
    }

    /// One demo day after the filter and the segmenter, ready to be written to the store.
    struct BuiltDay: Sendable {
        let smooth: [GeoSample]
        let drafts: [SegmentDraft]
    }

    private static let plan: [DayPlan] = [
        DayPlan(offset: 9, kind: .city, seed: 23), DayPlan(offset: 6, kind: .city, seed: 19),
        DayPlan(offset: 3, kind: .ski, seed: 7), DayPlan(offset: 2, kind: .city, seed: 11),
        DayPlan(offset: 1, kind: .city, seed: 2026),
    ]

    /// Days before today that the demo opens on: the ski day for the ski screens, else yesterday.
    nonisolated static func openingDayOffset(for screen: String?) -> Int {
        screen == "ski" || screen == "skiday" ? 3 : 1
    }

    /// Builds the days off the main thread (the filter and segmenter are the slow part, several seconds in a debug
    /// build) and writes them one at a time, the day on screen first, so the app stays responsive while it fills.
    static func load(into model: AppModel) async {
        let container = model.container
        let context = container.mainContext
        let fog = model.fog
        let learner: PlaceLearner = model.learner
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        model.stations.seeded = DemoScenario.stations
        model.live = LiveStatus(isTracking: false, powerState: .sleeping, mode: nil, placeName: "Demo data",
                                since: nil, speed: 0, tripDistance: 0, todayDistance: 0, altitude: nil)
        let first = openingDayOffset(for: model.launchScreen)
        let ordered = plan.filter { $0.offset == first } + plan.filter { $0.offset != first }.sorted { $0.offset < $1.offset }
        for day in ordered {
            guard let date = calendar.date(byAdding: .day, value: -day.offset, to: today) else { continue }
            let built = await Task.detached(priority: .userInitiated) {
                DemoLoader.build(day, on: date, calendar: calendar)
            }.value
            // Demo mode was switched off (or restarted) while this day was being built.
            guard model.container === container else { return }
            let samples = built.smooth.map { LocationSample($0) }
            for s in samples { context.insert(s) }
            let items = TimelineWriter.insert(built.drafts, samples: samples, closed: true, into: context)
            for item in items { decorate(item, learner: learner, seed: day.seed) }
            fog.reveal(built.smooth)
            for (i, s) in built.smooth.enumerated() where i % 25 == 0 {
                fog.setLocality(DemoScenario.locality(for: s.point), forTileOf: s.point)
            }
            try? context.save()
            Logger(subsystem: "app.contour", category: "demo")
                .notice("demo day -\(day.offset) written: \(items.count) items, \(samples.count) samples")
            await Task.yield()
        }
    }

    nonisolated static func build(_ day: DayPlan, on date: Date, calendar: Calendar) -> BuiltDay {
        let raw = day.kind == .ski
            ? DemoScenario.skiDay(on: date, calendar: calendar)
            : DemoScenario.cityDay(on: date, calendar: calendar, seed: day.seed)
        var filter = KalmanFilter2D()
        let smooth = raw.compactMap {
            filter.process($0, accelerationVariance: KalmanFilter2D.accelerationVariance(for: $0.motion,
                                                                                        speed: max(0, $0.speed)))
        }
        return BuiltDay(smooth: smooth, drafts: TimelineSegmenter.segment(smooth, context: DemoScenario.context))
    }

    /// Names visits after their landmark and adds plausible photos and health numbers.
    private static func decorate(_ item: TimelineItem, learner: PlaceLearner, seed: UInt64) {
        var rng = SeededRandom(seed: seed &+ UInt64(abs(item.startDate.timeIntervalSince1970)))
        if item.isVisit {
            if learner.attach(item) == nil, let landmark = DemoScenario.landmarkName(near: item.center) {
                learner.createPlace(for: item, name: landmark.name, category: landmark.category, source: "demo",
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
