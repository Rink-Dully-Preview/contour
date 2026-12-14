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
                HStack {
                    Text(label(kind)).font(Theme.sans(12, .medium))
                    Spacer(minLength: 4)
                    Ticker(value: comparison?.distance ?? 0, format: Fmt.km, font: Theme.num(13, .semibold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if kind != .selected {
                        delta(comparison)
                    }
                }
                .frame(height: 22)
                .opacity(annual && kind == .yearAgo ? 0 : 1)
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

    private func delta(_ comparison: InsightComparison?) -> some View {
        let difference = comparison?.difference ?? 0
        let color = difference > 0 ? TransportMode.walking.color : difference < 0 ? Color(hex: 0xFFA581) : Theme.secondary
        return HStack(spacing: 3) {
            Image(systemName: difference > 0 ? "arrow.up" : difference < 0 ? "arrow.down" : "minus")
                .font(.system(size: 9, weight: .semibold))
            Ticker(value: abs(comparison?.change ?? 0) * 100, format: {
                if comparison?.change != nil { return String(format: "%.0f%%", $0) }
                return difference == 0 ? "0%" : "New"
            }, font: Theme.num(12, .semibold), color: color)
        }
        .foregroundStyle(color)
        .frame(width: 68, alignment: .trailing)
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(difference > 0 ? "Increase from this period" : difference < 0 ? "Decrease from this period" : "No change")
        .accessibilityValue(comparison?.change.map { String(format: "%.0f percent", abs($0) * 100) }
                            ?? (difference == 0 ? "Zero" : "New distance"))
    }
}

struct InsightModeSplit: View {
    let totals: [ModeTotal]
    @Binding var mode: TransportMode?

    var body: some View {
        InsightCard("Transport") {
            HStack {
                Text(mode.map { "Chart filtered to \($0.title)" } ?? "Tap a mode to filter the chart")
                    .font(Theme.sans(12)).foregroundStyle(Theme.secondary).lineLimit(1)
                Spacer()
                Button("Show all") { withAnimation(Theme.snap) { mode = nil } }
                    .font(Theme.sans(12, .semibold)).foregroundStyle(Theme.accent)
                    .opacity(mode == nil ? 0 : 1)
                    .disabled(mode == nil)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if totals.isEmpty {
                        Text("Recorded trips appear here.")
                            .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                    }
                    ForEach(totals) { total in
                        Button {
                            withAnimation(Theme.snap) { mode = mode == total.mode ? nil : total.mode }
                        } label: {
                            tile(total)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(mode == total.mode ? .isSelected : [])
                    }
                }
                .frame(height: 118)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func tile(_ total: ModeTotal) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(total.mode.title, systemImage: total.mode.symbol)
                .font(Theme.sans(13, .semibold))
                .foregroundStyle(total.mode.color)
                .lineLimit(1)
            numberPair("Distance", total.distance, Fmt.km, share: total.distanceShare)
            numberPair("Time", total.duration, { String(format: "%.2f h", $0 / 3_600) }, share: total.timeShare)
            numberPair("Avg speed", total.averageSpeed, Fmt.kmh)
            numberPair("Max speed", total.maxSpeed, { $0 > 0 ? Fmt.kmh($0) : "—" })
        }
        .padding(10)
        .frame(width: 206)
        .background(mode == total.mode ? Theme.selection : Theme.fill, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func numberPair(_ title: String, _ value: Double, _ format: @escaping (Double) -> String,
                            share: Double? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title).font(Theme.sans(11)).foregroundStyle(Theme.secondary)
            Spacer(minLength: 0)
            Ticker(value: value, format: format, font: Theme.num(11, .semibold))
                .lineLimit(1).minimumScaleFactor(0.65)
            if let share {
                Ticker(value: share * 100, format: { String(format: "%.0f%%", $0) },
                       font: Theme.num(11), color: Theme.secondary)
                    .frame(width: 28, alignment: .trailing)
            }
        }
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
            legend(color.opacity(0.50), "Distance")
            legend(color, "7-day average")
        }
        .font(Theme.num(11))
        .foregroundStyle(Theme.secondary)
    }

    private var chart: some View {
        let upper: Double = Double(length) + 0.5
        return Chart(days) { (day: InsightChartDay) in
            BarMark(x: .value("Day", Double(day.position)), y: .value("Distance (km)", day.distance / 1_000))
                .foregroundStyle(color.opacity(0.50))
            LineMark(x: .value("Day", Double(day.position)), y: .value("7-day average (km)", day.average / 1_000))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.7))
        }
        .chartXScale(domain: 0.5...upper)
        .chartYScale(domain: 0...yMax)
        .chartXAxis { xAxis }
        .chartYAxis { yAxis }
        .frame(height: 124)
    }

    private var xAxis: some AxisContent {
        AxisMarks(values: ticks) { (tick: AxisValue) in
            AxisValueLabel {
                if let offset = tick.as(Double.self) {
                    Text(tickLabel(Int(offset))).font(Theme.num(10)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private var yAxis: some AxisContent {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
            AxisValueLabel().font(Theme.num(10)).foregroundStyle(Theme.secondary)
        }
    }

    private func tickLabel(_ offset: Int) -> String {
        guard let date = Calendar.current.date(byAdding: .day, value: offset - 1, to: firstDay) else { return "" }
        return date.formatted(annual ? .dateTime.month(.abbreviated) : .dateTime.day())
    }

    private func legend(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(color).frame(width: 10, height: 3)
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
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    let places = ranking == .time ? summary.topPlaces : summary.placesByVisits
                    if places.isEmpty {
                        Text("Recorded visits appear here.")
                            .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                    }
                    ForEach(places) { place in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(place.name).font(Theme.sans(14, .semibold)).lineLimit(1)
                            Ticker(value: place.duration,
                                   format: { String(format: "%.2f h · %d visits", $0 / 3_600, place.visits) },
                                   font: Theme.num(12), color: Theme.secondary)
                            HStack(spacing: 5) {
                                if place.isNew { badge("New this period") }
                                if place.isFirstVisit { badge("First visit") }
                            }
                            .frame(height: 19)
                        }
                        .frame(width: 164, alignment: .leading)
                        .padding(10)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(height: 84)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func badge(_ title: String) -> some View {
        Text(title)
            .font(Theme.sans(9, .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(Theme.accent.opacity(0.12), in: Capsule())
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
                Label("Ends", systemImage: "circle.fill").foregroundStyle(Color(hex: 0xFFAD82))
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
                .foregroundStyle(Color(hex: 0xFFAD82))
        }
        .chartXAxis { hourAxis }
        .chartYAxis { countAxis }
        .frame(height: 84)
    }

    private var hourAxis: some AxisContent {
        AxisMarks(values: [0, 6, 12, 18, 23]) { (value: AxisValue) in
            AxisValueLabel {
                if let hour = value.as(Int.self) {
                    Text(String(format: "%02d", hour)).font(Theme.num(10)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private var countAxis: some AxisContent {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
            AxisValueLabel().font(Theme.num(10)).foregroundStyle(Theme.secondary)
        }
    }
}

struct InsightFog: View {
    let report: InsightReport

    var body: some View {
        InsightCard("Fog of world") {
            let walked = report.summary.distanceByMode.first { $0.mode == .walking }?.distance ?? 0
            HStack(spacing: 16) {
                StatCell(label: "Distance walked", value: walked, format: Fmt.km)
                StatCell(label: "New cells cleared", value: Double(report.newCells), format: Fmt.integer)
            }
            Text(report.undatedCells > 0 ? "Some older cells have an unknown discovery date." : "Across all travel modes.")
                .font(Theme.sans(11)).foregroundStyle(Theme.secondary)
                .lineLimit(2)
        }
    }
}
