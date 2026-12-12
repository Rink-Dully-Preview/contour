import Charts
import SwiftData
import SwiftUI

/// Wrapped: a minimal month or year in numbers.
struct InsightsView: View {
    enum Period: String, CaseIterable, Identifiable {
        case month, year
        var id: String { rawValue }
    }

    @Bindable var ui: TimelineUIState
    let isFull: Bool
    @Environment(\.modelContext) private var context
    @State private var period: Period = .month
    @State private var anchor = Date()
    @State private var insights = PeriodInsights()
    @State private var interval = DateInterval(start: Date(), duration: 1)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    PillSegment(selection: $period, options: Period.allCases) { $0.rawValue.capitalized }
                    Spacer()
                    Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 30, height: 30) }
                    Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 30, height: 30) }
                        .disabled(interval.end > Date())
                        .opacity(interval.end > Date() ? 0.3 : 1)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Theme.sans(22, .semibold))
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        CountUpTicker(value: insights.totalDistance / 1_000, format: { String(format: "%.1f", $0) },
                                      font: Theme.mono(46, .semibold))
                        Text("km moved").font(Theme.mono(13)).foregroundStyle(Theme.secondary)
                    }
                    Text("\(insights.activeDays) active days · \(insights.placeCount) places · \(insights.newPlaces) new")
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.secondary)
                }

                Chart(bars) { bar in
                    BarMark(x: .value("When", bar.day, unit: period == .month ? .day : .month),
                            y: .value("km", bar.distance / 1_000))
                        .foregroundStyle(Color.white.opacity(0.78))
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
                        AxisValueLabel().font(Theme.mono(9)).foregroundStyle(Theme.tertiary)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisValueLabel(format: period == .month ? Date.FormatStyle.dateTime.day()
                                                         : Date.FormatStyle.dateTime.month(.narrow))
                            .font(Theme.mono(9)).foregroundStyle(Theme.tertiary)
                    }
                }
                .frame(height: 110)

                section("By mode") {
                    let total = max(1, insights.distanceByMode.map(\.distance).max() ?? 1)
                    ForEach(insights.distanceByMode) { m in
                        ModeBar(total: m, scale: total)
                    }
                }

                section("Most time") {
                    ForEach(insights.topPlaces) { p in
                        HStack {
                            Text(p.name).font(Theme.sans(14, .medium)).lineLimit(1)
                            Spacer()
                            Text("\(p.visits)×").font(Theme.mono(11)).foregroundStyle(Theme.tertiary)
                            Text(Format.duration(p.duration)).font(Theme.mono(12)).monospacedDigit()
                        }
                        .padding(.vertical, 8)
                        Hairline()
                    }
                }

                if insights.skiDays > 0 {
                    section("Snow") {
                        HStack(spacing: 0) {
                            figure("Ski days", Double(insights.skiDays), Fmt.integer)
                            figure("Runs", Double(insights.skiRuns), Fmt.integer)
                            figure("Vertical", insights.skiVertical, { "\(Int($0.rounded())) m" })
                        }
                    }
                }

                section("Highlights") {
                    if let longest = insights.longestTrip {
                        highlight("Longest trip", "\(longest.mode.title) · \(Format.distance(longest.distance))",
                                  longest.start.formatted(.dateTime.month(.abbreviated).day()))
                    }
                    if let busiest = insights.busiestDay {
                        highlight("Busiest day", Format.distance(busiest.distance),
                                  busiest.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    }
                    highlight("Time moving", Format.duration(insights.movingTime), "\(insights.tripCount) trips")
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .scrollDisabled(!isFull)
        .scrollIndicators(.hidden)
        .task(id: "\(period.rawValue)-\(anchor.timeIntervalSince1970)") { compute() }
    }

    private struct Bar: Identifiable {
        let day: Date
        let distance: Double
        var id: Date { day }
    }

    private var bars: [Bar] {
        if period == .month { return insights.dailyDistance.map { Bar(day: $0.day, distance: $0.distance) } }
        var byMonth: [Date: Double] = [:]
        let cal = Calendar.current
        for d in insights.dailyDistance {
            let m = cal.dateInterval(of: .month, for: d.day)?.start ?? d.day
            byMonth[m, default: 0] += d.distance
        }
        return byMonth.keys.sorted().map { Bar(day: $0, distance: byMonth[$0] ?? 0) }
    }

    private var title: String {
        period == .month ? interval.start.formatted(.dateTime.month(.wide).year())
            : interval.start.formatted(.dateTime.year())
    }

    private func move(_ step: Int) {
        let component: Calendar.Component = period == .month ? .month : .year
        anchor = Calendar.current.date(byAdding: component, value: step, to: anchor) ?? anchor
    }

    private func compute() {
        let cal = Calendar.current
        interval = period == .month ? InsightsCalculator.month(containing: anchor, calendar: cal)
            : InsightsCalculator.year(containing: anchor, calendar: cal)
        let items = context.items(from: interval.start, to: interval.end)
        let flat = items.map {
            InsightItem(isVisit: $0.isVisit, mode: $0.mode, start: $0.startDate, end: $0.endDate, distance: $0.distance,
                        placeKey: $0.place?.id.uuidString, placeName: $0.place?.name ?? ($0.isVisit ? $0.title : nil),
                        placeFirstSeen: $0.place?.firstVisit,
                        verticalDrop: $0.mode == .skiing ? $0.elevationLoss : 0)
        }
        withAnimation(Theme.snap) {
            insights = InsightsCalculator.compute(flat, in: interval, calendar: cal)
        }
    }

    private func section<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel(text: label)
            content()
        }
    }

    private func figure(_ label: String, _ value: Double, _ format: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(text: label)
            Ticker(value: value, format: format, font: Theme.mono(18, .semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func highlight(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                Spacer()
                Text(value).font(Theme.mono(13, .medium))
                Text(detail).font(Theme.mono(11)).foregroundStyle(Theme.tertiary)
            }
            .padding(.vertical, 8)
            Hairline()
        }
    }
}

/// Distance by one mode as a 2 pt bar in the mode's colour.
struct ModeBar: View {
    let total: ModeTotal
    let scale: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: total.mode.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(total.mode.color)
                    .frame(width: 18)
                Text(total.mode.title).font(Theme.sans(13, .medium))
                Spacer()
                Text(Format.duration(total.duration)).font(Theme.mono(11)).foregroundStyle(Theme.tertiary)
                Text(Format.distance(total.distance)).font(Theme.mono(12, .medium)).monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.hairline).frame(height: 2)
                    Rectangle().fill(total.mode.color).frame(width: geo.size.width * CGFloat(total.distance / scale), height: 2)
                }
            }
            .frame(height: 2)
        }
        .padding(.vertical, 6)
    }
}
