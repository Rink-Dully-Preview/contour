import SwiftData
import SwiftUI

struct InsightsView: View {
    private enum Period: String, CaseIterable {
        case month, year
    }

    private struct CacheKey: Hashable {
        let period: Period
        let start: Date
        let today: Date
        let calendar: Calendar
        let store: UUID
        let fogVersion: Int
        let revision: Int
    }

    @Bindable var ui: TimelineUIState
    let isFull: Bool
    @Environment(\.modelContext) private var context
    @Environment(AppModel.self) private var model
    @State private var period: Period = .month
    @State private var anchor = Date()
    @State private var mode: TransportMode?
    @State private var report = InsightReport()
    @State private var cache: [CacheKey: InsightReport] = [:]
    @State private var revision = 0
    @State private var today = Date()

    var body: some View {
        let calendar = Calendar.current
        let interval = InsightAggregates.interval(containing: anchor, annual: annual, calendar: calendar)
        let key = CacheKey(period: period, start: interval.start, today: calendar.startOfDay(for: today),
                           calendar: calendar, store: model.storeID, fogVersion: model.fog.version, revision: revision)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                navigation(interval, calendar: calendar)
                hero(interval)
                InsightTrends(report: report, annual: annual)
                InsightModeSplit(totals: report.summary.distanceByMode, mode: $mode)
                InsightDistanceChart(days: report.charts[mode] ?? report.charts[nil] ?? [],
                                     mode: mode, dayCount: report.dayCount, firstDay: interval.start, annual: annual)
                InsightPlaces(summary: report.summary)
                InsightCalendar(report: report)
                InsightProfile(summary: report.summary)
                InsightFog(report: report, annual: annual) {
                    withAnimation(Theme.spring) { ui.tab = .explore }
                }
                if report.summary.skiDays > 0 {
                    InsightCard("Snow") {
                        StatGrid(entries: [
                            .init(label: "Ski days", value: Double(report.summary.skiDays), format: Fmt.integer),
                            .init(label: "Runs", value: Double(report.summary.skiRuns), format: Fmt.integer),
                            .init(label: "Vertical", value: report.summary.skiVertical, format: Fmt.meters)
                        ])
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .scrollDisabled(!isFull)
        .scrollIndicators(.hidden)
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave, object: context)) { _ in
            revision += 1
            cache.removeAll(keepingCapacity: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = Date() }
        .task(id: key) { await load(key, interval: interval) }
    }

    private var annual: Bool { period == .year }

    private func navigation(_ interval: DateInterval, calendar: Calendar) -> some View {
        HStack {
            PillSegment(selection: $period, options: Period.allCases) { $0.rawValue.capitalized }
            Spacer()
            Button { move(-1, calendar: calendar) } label: {
                Image(systemName: "chevron.left").frame(width: Theme.minTap, height: Theme.minTap)
            }
            .accessibilityLabel("Previous period")
            Button { move(1, calendar: calendar) } label: {
                Image(systemName: "chevron.right").frame(width: Theme.minTap, height: Theme.minTap)
            }
            .accessibilityLabel("Next period")
            .disabled(interval.end > Date())
            .opacity(interval.end > Date() ? 0.3 : 1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.primary)
    }

    private func hero(_ interval: DateInterval) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(interval.start.formatted(annual ? .dateTime.year() : .dateTime.month(.wide).year()))
                .font(Theme.display(21, .semibold, tabular: true))
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Ticker(value: report.summary.totalDistance / 1_000, format: { String(format: "%.1f", $0) },
                       font: Theme.num(46, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text("km moved").font(Theme.sans(15)).foregroundStyle(Theme.secondary)
            }
            Ticker(value: Double(report.summary.activeDays), format: { "\(Fmt.integer($0)) active days" },
                   font: Theme.num(13), color: Theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .foregroundStyle(Theme.primary)
        .padding(.vertical, 4)
    }

    private func move(_ step: Int, calendar: Calendar) {
        let current = InsightAggregates.interval(containing: anchor, annual: annual, calendar: calendar).start
        anchor = calendar.date(byAdding: annual ? .year : .month, value: step, to: current) ?? current
    }

    @MainActor
    private func load(_ key: CacheKey, interval: DateInterval) async {
        if let existing = cache[key] {
            show(existing)
            return
        }
        // Coalesce bursts of SwiftData and fog updates before fetching on the main actor.
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        let annual = key.period == .year
        let calendar = key.calendar
        let now = Date()
        let baselineStarts = InsightAggregates.baselines(for: interval, annual: annual, calendar: calendar)
            .map { $0.1.start }
        let lookback = calendar.date(byAdding: .day, value: -6, to: interval.start) ?? interval.start
        let items = context.items(from: min(baselineStarts.min() ?? lookback, lookback), to: interval.end)
            .map { item in
                let place = item.place
                let key = place?.id.uuidString ?? (item.isVisit ? "cell-\(FogGrid.key(for: item.center))" : nil)
                return InsightItem(isVisit: item.isVisit, mode: item.mode, start: item.startDate, end: item.endDate,
                                   distance: item.distance, placeKey: key, placeName: place?.name ?? (item.isVisit ? item.title : nil),
                                   placeFirstSeen: place?.firstVisit, verticalDrop: item.mode == .skiing ? item.elevationLoss : 0,
                                   maxSpeed: item.maxSpeed, lifetimePlaceVisits: place?.visitCount, hasPlaceHistory: place != nil)
            }
        let dates = model.fog.firstSeen
        let undated = model.fog.cells.count - dates.count
        let work = Task.detached(priority: .userInitiated) {
            InsightAggregates.report(items, period: interval, annual: annual, now: now,
                                     datedCells: dates, undatedCells: undated, calendar: calendar)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        if cache.count >= 16 { cache.removeAll(keepingCapacity: true) }
        cache[key] = result
        show(result)
    }

    private func show(_ result: InsightReport) {
        withAnimation(Theme.snap) {
            if let mode, result.charts[mode] == nil { self.mode = nil }
            report = result
        }
    }
}
