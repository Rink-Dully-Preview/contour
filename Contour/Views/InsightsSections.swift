import Charts
import SwiftUI

struct InsightCard<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Theme.sans(20, .semibold))
            content
        }
        .foregroundStyle(Theme.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .surfaceCard()
    }
}

struct InsightTrends: View {
    let report: InsightReport
    let annual: Bool

    var body: some View {
        InsightCard("Distance trends") {
            Text(report.isPartialPeriod ? "Same elapsed days in each period" : "Full periods")
                .font(Theme.sans(12)).foregroundStyle(Theme.secondary)
                .lineLimit(1)
            ForEach(InsightComparison.Kind.allCases, id: \.self) { kind in
                let comparison = report.comparisons.first { $0.id == kind }
                // Against an empty period there is nothing to compare: say so instead of "0.00 km ↑ New".
                let empty = kind != .selected && (comparison?.distance ?? 0) <= 0
                HStack {
                    Text(label(kind)).font(Theme.sans(13, .medium))
                    Spacer(minLength: 4)
                    if empty {
                        Text("No data").font(Theme.sans(13)).foregroundStyle(Theme.tertiary)
                    } else {
                        Ticker(value: comparison?.distance ?? 0, format: Fmt.km, font: Theme.num(13, .semibold))
                            .lineLimit(1)
                    }
                    if kind != .selected && !empty {
                        delta(comparison)
                    }
                }
                .frame(minHeight: 22)
                .opacity(annual && kind == .yearAgo ? 0 : 1)
                .accessibilityElement(children: .combine)
                .accessibilityHidden(annual && kind == .yearAgo)
            }
        }
    }

    private func label(_ kind: InsightComparison.Kind) -> String {
        switch kind {
        case .selected: return annual ? "Selected year" : "Selected month"
        case .previous: return annual ? "Previous year" : "Previous month"
        case .yearAgo: return "Same month last year"
        }
    }

    /// The change against a non-empty baseline: an arrow and a percentage, in white (colour means transport mode).
    private func delta(_ comparison: InsightComparison?) -> some View {
        let change = comparison?.change ?? 0
        let symbol = change > 0.005 ? "arrow.up" : change < -0.005 ? "arrow.down" : "minus"
        return HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            Ticker(value: abs(change) * 100, format: { String(format: "%.0f%%", $0) },
                   font: Theme.num(13, .semibold), color: Theme.secondary)
        }
        .foregroundStyle(Theme.secondary)
        .frame(minWidth: 64, alignment: .trailing)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(change > 0 ? "Up" : change < 0 ? "Down" : "No change")
        .accessibilityValue(String(format: "%.0f percent", abs(change) * 100))
    }
}

/// Distance by transport mode as a list: glyph, name, a share bar in the mode's colour, distance, time and share.
/// Tapping a row filters the daily chart right below the card.
struct InsightModeSplit: View {
    let totals: [ModeTotal]
    @Binding var mode: TransportMode?

    var body: some View {
        InsightCard("Transport") {
            HStack {
                Text(mode.map { "Chart below shows \($0.title.lowercased()) only" } ?? "Tap a mode to filter the chart below")
                    .font(Theme.sans(13)).foregroundStyle(Theme.secondary).lineLimit(2)
                Spacer()
                if mode != nil {
                    Button("Show all") { withAnimation(Theme.snap) { mode = nil } }
                        .font(Theme.sans(13, .semibold)).foregroundStyle(Theme.accent)
                        .frame(minHeight: Theme.minTap)
                }
            }
            if totals.isEmpty {
                Text("Recorded trips appear here.")
                    .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            }
            VStack(spacing: 0) {
                ForEach(totals) { total in
                    Button {
                        withAnimation(Theme.snap) { mode = mode == total.mode ? nil : total.mode }
                    } label: {
                        ModeTotalRow(total: total, dimmed: mode != nil && mode != total.mode)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(mode == total.mode ? .isSelected : [])
                    .accessibilityHint("Filters the daily distance chart")
                }
            }
        }
    }
}

/// One mode's share of the period.
struct ModeTotalRow: View {
    let total: ModeTotal
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 12) {
            ModeGlyph(mode: total.mode, size: 30)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(total.mode.title).font(Theme.sans(15, .semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(Format.distance(total.distance)).font(Theme.num(15, .semibold)).lineLimit(1)
                }
                ShareBar(share: total.distanceShare, color: total.mode.color)
                HStack {
                    Text(Format.duration(total.duration))
                    Text("·")
                    Text(Fmt.kmh(total.averageSpeed) + " avg")
                    Spacer(minLength: 6)
                    Text(String(format: "%.0f%%", total.distanceShare * 100))
                }
                .font(Theme.num(12))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: Theme.minTap)
        .contentShape(Rectangle())
        .opacity(dimmed ? 0.45 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(total.mode.title)
        .accessibilityValue("\(Format.distance(total.distance)), \(Format.duration(total.duration)), "
                            + String(format: "%.0f percent of distance", total.distanceShare * 100))
    }
}

/// A thin bar showing a share, in a mode's colour, on a faint track.
struct ShareBar: View {
    let share: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule().fill(color).frame(width: max(3, geo.size.width * CGFloat(min(1, max(0, share)))))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

struct InsightDistanceChart: View {
    let days: [InsightChartDay]
    let mode: TransportMode?
    let dayCount: Int
    let firstDay: Date
    let annual: Bool

    // Split into small typed pieces: as one expression the body was too much for the type checker.
    private var color: Color { mode?.color ?? Theme.accent }
    private var length: Int { max(dayCount, 2) }
    private var ticks: [Double] { Set([1, length / 2, length]).sorted().map { Double($0) } }
    private var yMax: Double {
        let distance: Double = days.map(\.distance).max() ?? 0
        let average: Double = days.map(\.average).max() ?? 0
        return max(1, distance / 1_000, average / 1_000) * 1.08
    }

    var body: some View {
        InsightCard("Daily distance") {
            legendRow
            chart
        }
    }

    private var legendRow: some View {
        HStack(spacing: 12) {
            legend(color.opacity(0.50), "Distance", dashed: false)
            legend(color, "7-day average", dashed: true)
        }
        .font(Theme.sans(12))
        .foregroundStyle(Theme.secondary)
    }

    private var chart: some View {
        let upper: Double = Double(length) + 0.5
        return Chart(days) { (day: InsightChartDay) in
            BarMark(x: .value("Day", Double(day.position)), y: .value("Distance (km)", day.distance / 1_000))
                .foregroundStyle(color.opacity(0.50))
            LineMark(x: .value("Day", Double(day.position)), y: .value("7-day average (km)", day.average / 1_000))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.7, dash: [4, 3]))
        }
        .chartXScale(domain: 0.5...upper)
        .chartYScale(domain: 0...yMax)
        .chartXAxis { xAxis }
        .chartYAxis { yAxis }
        .frame(height: 124)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily distance\(mode.map { ", \($0.title)" } ?? "")")
        .accessibilityValue(summary)
    }

    /// One sentence for VoiceOver: the busiest day and how many days had any distance.
    private var summary: String {
        let moving = days.filter { $0.distance > 0 }
        guard let best = days.max(by: { $0.distance < $1.distance }), best.distance > 0 else { return "No distance recorded" }
        let label = tickLabel(best.position)
        return "\(moving.count) days with distance; the most was \(Format.distance(best.distance)) on \(annual ? label : "day " + label)"
    }

    private var xAxis: some AxisContent {
        AxisMarks(values: ticks) { (tick: AxisValue) in
            AxisValueLabel {
                if let offset = tick.as(Double.self) {
                    Text(tickLabel(Int(offset))).font(Theme.num(11)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private var yAxis: some AxisContent {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
            AxisValueLabel().font(Theme.num(11)).foregroundStyle(Theme.secondary)
        }
    }

    private func tickLabel(_ offset: Int) -> String {
        guard let date = Calendar.current.date(byAdding: .day, value: offset - 1, to: firstDay) else { return "" }
        return date.formatted(annual ? .dateTime.month(.abbreviated) : .dateTime.day())
    }

    private func legend(_ color: Color, _ label: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            if dashed {
                DashedRule(color: color).frame(width: 14, height: 2)
            } else {
                Capsule().fill(color).frame(width: 10, height: 3)
            }
            Text(label)
        }
    }
}

struct InsightPlaces: View {
    private enum Ranking: String, CaseIterable { case time = "By time", visits = "By visits" }
    let summary: PeriodInsights
    @State private var ranking: Ranking = .time

    var body: some View {
        InsightCard("Time at places") {
            HStack {
                PillSegment(selection: $ranking, options: Ranking.allCases) { $0.rawValue }
                Spacer()
            }
            Ticker(value: Double(summary.newPlaces),
                   format: { "\(summary.placeCount) places · \(Fmt.integer($0)) new" },
                   font: Theme.num(11), color: Theme.secondary)
                .lineLimit(1)
            let places = Array((ranking == .time ? summary.topPlaces : summary.placesByVisits).prefix(5))
            if places.isEmpty {
                Text("Recorded visits appear here.")
                    .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            }
            VStack(spacing: 0) {
                ForEach(places) { place in
                    PlaceTotalRow(place: place)
                    if place.id != places.last?.id { Hairline() }
                }
            }
        }
    }
}

/// A place in the period: name, time and visits, and whether it is new.
struct PlaceTotalRow: View {
    let place: PlaceTotal

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(place.name).font(Theme.sans(15, .semibold)).lineLimit(1)
                Text("\(Format.duration(place.duration)) · \(place.visits) \(place.visits == 1 ? "visit" : "visits")")
                    .font(Theme.num(12)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 6)
            if place.isFirstVisit {
                badge("First visit")
            } else if place.isNew {
                badge("New")
            }
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func badge(_ title: String) -> some View {
        Text(title)
            .font(Theme.sans(11, .semibold))
            .foregroundStyle(Theme.accent)
    }
}

struct InsightCalendar: View {
    let report: InsightReport

    var body: some View {
        let days = report.charts[nil] ?? []
        let peak = max(1, days.map(\.distance).max() ?? 0)
        InsightCard("Activity calendar") {
            Canvas { context, size in
                let columns = max(1, report.weekCount)
                let stepX = size.width / CGFloat(columns)
                let stepY = size.height / 7
                let gap = min(3, stepX * 0.22)
                let width = min(stepX - gap, stepY - 2)
                for day in days {
                    let rect = CGRect(x: CGFloat(day.week) * stepX, y: CGFloat(day.weekday) * stepY,
                                      width: width, height: stepY - 2)
                    let color = day.distance > 0 ? Theme.accent.opacity(0.26 + 0.74 * day.distance / peak) : Theme.fill
                    context.fill(Path(roundedRect: rect, cornerRadius: min(2, width / 3)), with: .color(color))
                }
            }
            .frame(height: 76)
            .accessibilityLabel("Calendar heatmap of daily distance")
            StatGrid(entries: [
                .init(label: "Current streak", value: Double(report.streaks.current), format: dayCount),
                .init(label: "Longest streak", value: Double(report.streaks.longest), format: dayCount),
                .init(label: "Active days", value: Double(report.summary.activeDays), format: Fmt.integer)
            ])
        }
    }

    private func dayCount(_ value: Double) -> String { "\(Fmt.integer(value)) d" }
}

struct InsightProfile: View {
    let summary: PeriodInsights

    var body: some View {
        InsightCard("Movement profile") {
            StatGrid(entries: [
                .init(label: "Longest trip", value: summary.longestTrip?.distance, format: Fmt.km),
                .init(label: "Busiest day", value: summary.busiestDay?.distance, format: Fmt.km),
                .init(label: "Time moving", value: summary.movingTime, format: Fmt.minutes)
            ])
            HStack(spacing: 8) {
                Text(summary.longestTrip?.mode.title ?? "—").font(Theme.sans(11))
                Text(summary.busiestDay?.day.formatted(.dateTime.month(.abbreviated).day()) ?? "—")
                    .font(Theme.num(11))
                Ticker(value: Double(summary.tripCount), format: { "\(Fmt.integer($0)) trips" },
                       font: Theme.num(11), color: Theme.secondary)
            }
            .foregroundStyle(Theme.secondary)
            InstrumentLabel(text: "First and last movement by hour")
            HStack(spacing: 12) {
                Label("Starts", systemImage: "circle.fill").foregroundStyle(Theme.accent)
                Label("Ends", systemImage: "circle.fill").foregroundStyle(Theme.accent.opacity(0.45))
            }
            .font(Theme.sans(11))
            hoursChart
        }
    }

    private var hoursChart: some View {
        Chart(summary.hours) { (bin: HourActivity) in
            BarMark(x: .value("Hour", bin.hour), y: .value("Days", bin.starts))
                .position(by: .value("Activity", "Starts"))
                .foregroundStyle(Theme.accent)
            BarMark(x: .value("Hour", bin.hour), y: .value("Days", bin.ends))
                .position(by: .value("Activity", "Ends"))
                .foregroundStyle(Theme.accent.opacity(0.45))
        }
        .chartXAxis { hourAxis }
        .chartYAxis { countAxis }
        .frame(height: 84)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("First and last movement by hour")
        .accessibilityValue(hoursSummary)
    }

    private var hoursSummary: String {
        let start = summary.hours.max { $0.starts < $1.starts }
        let end = summary.hours.max { $0.ends < $1.ends }
        guard let start, let end, start.starts > 0 else { return "No trips" }
        return "Days most often start moving at \(start.hour):00 and stop at \(end.hour):00"
    }

    private var hourAxis: some AxisContent {
        AxisMarks(values: [0, 6, 12, 18, 23]) { (value: AxisValue) in
            AxisValueLabel {
                if let hour = value.as(Int.self) {
                    Text(String(format: "%02d", hour)).font(Theme.num(11)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private var countAxis: some AxisContent {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
            AxisValueLabel().font(Theme.num(11)).foregroundStyle(Theme.secondary)
        }
    }
}

/// New ground in the period, pointing to Explore, where the fog itself lives.
struct InsightFog: View {
    let report: InsightReport
    let annual: Bool
    let openExplore: () -> Void

    var body: some View {
        InsightCard("New ground") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Ticker(value: Double(report.newCells), format: Fmt.integer, font: Theme.num(28, .semibold))
                Text(report.newCells == 1 ? "new square cleared" : "new squares cleared")
                    .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            }
            Text(annual ? "This year, on foot or on the move." : "This month, on foot or on the move.")
                .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            Button(action: openExplore) {
                HStack(spacing: 4) {
                    Text("See the fog in Explore")
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                }
                .font(Theme.sans(14, .semibold))
                .foregroundStyle(Theme.accent)
                .frame(minHeight: Theme.minTap)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
