import Charts
import SwiftUI

/// The ski day header: a 2×2 grid of runs, vertical drop, top speed and ski distance (counting up when the day
/// opens), the day's rhythm as bars with a legend (lifts up in slate, runs down in blue), and the lift summary.
struct SkiDayCard: View {
    let items: [TimelineItem]

    private var runs: [TimelineItem] { items.filter { $0.mode == .skiing } }
    private var lifts: [TimelineItem] { items.filter { $0.mode == .lift } }
    private var vertical: Double { runs.reduce(0) { $0 + $1.elevationLoss } }
    private var topSpeed: Double { runs.map(\.maxSpeed).max() ?? 0 }
    private var skiDistance: Double { runs.reduce(0) { $0 + $1.distance } }
    private var topAltitude: Double { items.map(\.maxAltitude).max() ?? 0 }
    private var liftTime: TimeInterval { lifts.reduce(0) { $0 + $1.duration } }

    private struct Leg: Identifiable {
        let id: Int
        let isRun: Bool
        let metres: Double
        var key: String { String(id) }
    }

    private var legs: [Leg] {
        items.filter { $0.mode.isSki }.enumerated().map { i, item in
            let isRun = item.mode == .skiing
            return Leg(id: i, isRun: isRun, metres: isRun ? -item.elevationLoss : item.elevationGain)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "mountain.2.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(TransportMode.skiing.color)
                    .accessibilityHidden(true)
                Text("Ski day").font(Theme.sans(20, .semibold)).foregroundStyle(Theme.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Top \(Int(topAltitude.rounded()).formatted()) m")
                    .font(Theme.num(13, .medium)).foregroundStyle(Theme.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 16) {
                GridRow {
                    stat("Runs", Double(runs.count), Fmt.integer)
                    stat("Vertical", vertical, { Int($0.rounded()).formatted() }, unit: "m")
                }
                GridRow {
                    stat("Top speed", topSpeed * 3.6, { String(format: "%.1f", $0) }, unit: "km/h")
                    stat("Ski distance", skiDistance / 1_000, { String(format: "%.1f", $0) }, unit: "km")
                }
            }
            if legs.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        legend(TransportMode.lift.color, "Lifts up")
                        legend(TransportMode.skiing.color, "Runs down")
                    }
                    rhythm
                }
            }
            HStack(spacing: 12) {
                Text("\(count(lifts.count, "lift")) · \(Format.duration(liftTime))")
                Spacer()
                Text(liftKinds)
            }
            .font(Theme.num(13))
            .foregroundStyle(Theme.secondary)
            .lineLimit(1)
        }
        .padding(16)
        .surfaceCard()
    }

    /// "3 gondolas · 6 chairlifts".
    private var liftKinds: String {
        let gondolas = lifts.filter { $0.detail == "Gondola" }.count
        let chairs = lifts.filter { $0.detail == "Chairlift" }.count
        return [gondolas > 0 ? count(gondolas, "gondola") : nil, chairs > 0 ? count(chairs, "chairlift") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private func legend(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 8, height: 8)
            Text(title).font(Theme.sans(12)).foregroundStyle(Theme.secondary)
        }
        .accessibilityHidden(true)
    }

    /// Every lift (up) and run (down) of the day in order, so the rhythm of the day reads at a glance.
    /// The x axis is categorical so each leg gets a real bar width.
    private var rhythm: some View {
        Chart {
            ForEach(legs) { leg in
                BarMark(x: .value("Leg", leg.key), y: .value("Metres", leg.metres), width: .ratio(0.62))
                    .foregroundStyle(leg.isRun ? TransportMode.skiing.color : TransportMode.lift.color)
                    .cornerRadius(2.5)
            }
            RuleMark(y: .value("Zero", 0))
                .foregroundStyle(Color.white.opacity(0.08))
                .lineStyle(StrokeStyle(lineWidth: Theme.hairlineWidth))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rhythm of the day")
        .accessibilityValue("\(count(lifts.count, "lift")) up and \(count(runs.count, "run")) down, in order")
    }

    private func stat(_ label: String, _ value: Double, _ format: @escaping (Double) -> String,
                      unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            InstrumentLabel(text: label)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                CountUpTicker(value: value, format: format, font: Theme.num(26, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit).font(Theme.num(13, .medium)).foregroundStyle(Theme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(format(value) + (unit.map { " \($0)" } ?? ""))
    }
}
