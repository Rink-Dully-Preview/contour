import SwiftData
import SwiftUI

struct ExploreView: View {
    private struct Request: Hashable {
        let store: UUID
        let fogVersion: Int
        let day: Date
        let revision: Int
    }

    private struct TimelineCache {
        let store: UUID
        let revision: Int
        let calendar: Calendar
        let localities: [UInt64: String]
        /// The tiles' prefecture and country: districts are keyed by them (EF-6).
        let regions: [UInt64: ExploreRegion]
        let timeline: ExploreTimeline
        let home: GeoPoint?
        /// When it was worked out: while recording, saves come every few seconds, and the whole history is not
        /// read again for each of them.
        var builtAt = Date()
    }

    struct Selection: Equatable {
        let title: String
        let records: ExploreRecords
        let firstSeen: Date?
    }

    @Bindable var ui: TimelineUIState
    let isFull: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var context
    @State private var report = ExploreReport()
    @State private var timelineCache: TimelineCache?
    @State private var selected: Selection?
    @State private var openedFact: ExploreFact?
    @State private var factDay: Date?
    @State private var unlocked: Set<ExploreBadge> = []
    @State private var celebration = 0
    @State private var revision = 0
    @State private var today = Date()

    var body: some View {
        let calendar = Calendar.current
        let request = Request(store: model.storeID, fogVersion: model.fog.version,
                              day: calendar.startOfDay(for: today), revision: revision)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ExploreProgress(report: report)
                ExploreLayers(showFog: $ui.showFog, showHeatmap: $ui.showHeatmap)
                if let openedFact {
                    ExploreFactCard(fact: openedFact, fly: selectCell)
                }
                ExploreMilestones(badges: report.badges, celebrating: unlocked)
                ExploreDistricts(districts: report.districts, select: selectDistrict)
                if !report.recentCells.isEmpty {
                    ExploreRecent(cells: report.recentCells, dates: model.fog.firstSeen,
                                  name: { placeName(near: FogGrid.center(of: $0)) }, select: selectCell)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .scrollDisabled(!isFull)
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selected {
                ExploreRecordCard(selection: selected) {
                    withAnimation(Theme.snap) { self.selected = nil }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
            }
        }
        .overlay(alignment: .top) {
            if !unlocked.isEmpty {
                Label(unlocked.count == 1 ? "Milestone unlocked" : "\(unlocked.count) milestones unlocked",
                      systemImage: "sparkles")
                    .font(Theme.sans(14, .semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .foregroundStyle(Theme.canvas)
                    .background(Theme.accent, in: Capsule())
                    .padding(.top, 6)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity))
            }
        }
        .sensoryFeedback(.success, trigger: celebration)
        .onChange(of: model.fog.selectedHeatmapCell) { _, cell in
            guard let cell else { return }
            model.fog.selectedHeatmapCell = nil
            let tile = FogGrid.coordinates(of: cell.key)
            let bounds = FogGrid.bounds(x: tile.x, y: tile.y, zoom: cell.zoom)
            let firstSeen = cell.zoom == FogGrid.zoom ? model.fog.firstSeen[cell.key] : nil
            focus(Selection(title: placeName(near: bounds.center), records: cell.records, firstSeen: firstSeen),
                  on: bounds.center, span: min(1_000_000, max(350, bounds.widthMeters * 3)))
        }
        .onChange(of: ui.showHeatmap) { _, shown in
            if shown && ui.detent == .full { withAnimation(Theme.spring) { ui.detent = .half } }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = Date() }
        .task(id: request) { await load(request, calendar: calendar) }
        .task(id: celebration) {
            guard !unlocked.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            withAnimation(Theme.snap) { unlocked = [] }
        }
    }

    private func selectDistrict(_ district: ExploreDistrict) {
        focus(Selection(title: district.name, records: district.records,
                        firstSeen: model.fog.firstSeen[district.representativeCell]),
              on: FogGrid.center(of: district.representativeCell), span: 3_500)
    }

    private func selectCell(_ key: UInt64) {
        let records = model.fog.heatmap.levels[FogGrid.zoom]?[key] ?? ExploreRecords()
        focus(Selection(title: placeName(near: FogGrid.center(of: key)), records: records, firstSeen: model.fog.firstSeen[key]),
              on: FogGrid.center(of: key), span: 350)
    }

    /// "Near Shibuya" from the districts found so far, or a plain "This spot".
    private func placeName(near point: GeoPoint) -> String {
        let tile = FogGrid.key(for: point, zoom: FogStore.localityZoom)
        return model.fog.localities[tile].map { "Near \($0)" } ?? "This spot"
    }

    private func focus(_ selection: Selection, on point: GeoPoint, span: Double) {
        withAnimation(Theme.spring) {
            selected = selection
            if ui.detent != .half { ui.detent = .half }
        }
        ui.fly(to: point, span: span)
    }

    @MainActor
    private func load(_ request: Request, calendar: Calendar) async {
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        let fog = model.fog
        let container = model.container
        let cells = fog.cells
        let dates = fog.firstSeen
        let localities = fog.localities
        let areas = fog.areaEstimates
        let regions = fog.regions
        let now = Date()
        let existing: TimelineCache? = timelineCache.flatMap { (cache: TimelineCache) -> TimelineCache? in
            usable(cache, for: request, calendar: calendar, localities: localities, regions: regions, now: now)
                ? cache : nil
        }
        // First what the fog store alone knows (area, cells, districts), with the last trip summary while a new
        // one is worked out: the headline never waits on the whole history, and a save mid-way cannot keep it at 0.
        let previous: TimelineCache? = existing ?? timelineCache.flatMap { $0.store == request.store ? $0 : nil }
        let previousTimeline: ExploreTimeline = previous?.timeline ?? ExploreTimeline()
        let previousHome: GeoPoint? = previous?.home
        let quick: ExploreReport = await Task.detached(priority: .userInitiated) {
            ExploreStats.report(cells: cells, firstSeen: dates, localities: localities, estimates: areas,
                                regions: regions, timeline: previousTimeline, home: previousHome, now: now,
                                calendar: calendar)
        }.value
        guard !Task.isCancelled else { return }
        if existing != nil {
            publish(quick, day: request.day)
            return
        }
        withAnimation(Theme.snap) { self.report = quick }

        let work = Task.detached(priority: .userInitiated) { () -> (ExploreReport, TimelineCache)? in
            let background = ModelContext(container)
            guard let items = try? background.fetch(FetchDescriptor<TimelineItem>()) else { return nil }
            let tracks = items.lazy.map { item in
                let samples = item.isVisit || item.mode == .airplane ? [] : item.sortedSamples.map(\.geoSample)
                let endpoints = [item.leadIn, item.leadOut].compactMap { $0 }
                return ExploreTrack(start: item.startDate, end: item.endDate, isVisit: item.isVisit,
                                    mode: item.mode, distance: item.distance,
                                    anchors: item.isVisit || endpoints.isEmpty ? [item.center] : endpoints, samples: samples)
            }
            let timeline = ExploreStats.timeline(tracks, localities: localities, regions: regions, calendar: calendar)
            guard !Task.isCancelled else { return nil }
            let homeNames = ["home", "自宅", "家"]
            let home = background.allPlaces().first { homeNames.contains($0.name.lowercased()) }?.center
            let snapshot = TimelineCache(store: request.store, revision: request.revision, calendar: calendar,
                                         localities: localities, regions: regions, timeline: timeline, home: home)
            let report = ExploreStats.report(cells: cells, firstSeen: dates, localities: localities,
                                             estimates: areas, regions: regions, timeline: timeline,
                                             home: home, now: now, calendar: calendar)
            return (report, snapshot)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard let (report, snapshot) = result, !Task.isCancelled else { return }
        timelineCache = snapshot
        fog.setHeatmap(snapshot.timeline.heatmap)
        publish(report, day: request.day)
    }

    /// Whether a trip summary still holds: same store, calendar and districts, and either nothing was saved since
    /// or it is under two minutes old.
    private func usable(_ cache: TimelineCache, for request: Request, calendar: Calendar,
                        localities: [UInt64: String], regions: [UInt64: ExploreRegion], now: Date) -> Bool {
        guard cache.store == request.store, cache.calendar == calendar, cache.localities == localities,
              cache.regions == regions else { return false }
        let recent: Bool = now.timeIntervalSince(cache.builtAt) < 120
        return cache.revision == request.revision || recent
    }

    /// Shows a complete report: its numbers, the day's fact and any milestone reached since last time.
    private func publish(_ report: ExploreReport, day: Date) {
        withAnimation(Theme.snap) {
            self.report = report
            if factDay != day || openedFact == nil {
                openedFact = report.fact
                factDay = day
            }
        }
        celebrate(report.badges)
    }

    private func celebrate(_ badges: Set<ExploreBadge>) {
        let defaults = UserDefaults.standard
        let key = model.isDemo ? "explore.shownDemoBadges" : "explore.shownBadges"
        let shown = Set(defaults.stringArray(forKey: key) ?? [])
        let new = badges.filter { !shown.contains($0.rawValue) }
        guard !new.isEmpty else { return }
        defaults.set(shown.union(new.map(\.rawValue)).sorted(), forKey: key)
        withAnimation(Theme.spring) {
            unlocked.formUnion(new)
            celebration += 1
        }
    }
}
