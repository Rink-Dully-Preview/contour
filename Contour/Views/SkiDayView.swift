import Charts
import SwiftUI

/// The ski day header: a 2×2 grid of runs, vertical drop, top speed and ski distance (counting up when the day
/// opens), the day's rhythm as bars (lifts up in slate, runs down in blue), and the lift summary.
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
            HStack(spacing: 8) {
                Image(systemName: "mountain.2.fill").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TransportMode.skiing.color)
                InstrumentLabel(text: "Ski day")
                Spacer()
                Text("TOP \(Int(topAltitude.rounded())) M").font(Theme.mono(10, .medium)).foregroundStyle(Theme.tertiary)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 16) {
                GridRow {
                    stat("Runs", Double(runs.count), Fmt.integer)
                    stat("Vertical", vertical, { "\(Int($0.rounded()))" }, unit: "m")
                }
                GridRow {
                    stat("Top speed", topSpeed * 3.6, { String(format: "%.1f", $0) }, unit: "km/h")
                    stat("Ski distance", skiDistance / 1_000, { String(format: "%.1f", $0) }, unit: "km")
                }
            }
            if legs.count > 1 {
                rhythm
            }
            HStack(spacing: 12) {
                Text("\(lifts.count) lifts · \(Format.duration(liftTime))").font(Theme.mono(11))
                Spacer()
                Text("\(lifts.filter { $0.detail == "Gondola" }.count) gondola · \(lifts.filter { $0.detail == "Chairlift" }.count) chair")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.tertiary)
            }
            .foregroundStyle(Theme.secondary)
        }
        .padding(16)
        .surfaceCard()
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
    }

    private func stat(_ label: String, _ value: Double, _ format: @escaping (Double) -> String,
                      unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            InstrumentLabel(text: label)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                CountUpTicker(value: value, format: format, font: Theme.mono(26, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit).font(Theme.mono(11, .medium)).foregroundStyle(Theme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
