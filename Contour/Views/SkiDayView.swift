import Charts
import SwiftUI

/// The ski day header: runs, vertical drop, top speed and ski distance, counting up when the day opens,
/// with every run's drop as a bar (lifts in slate between them).
struct SkiDaySummary: View {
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
        let value: Double
    }

    private var legs: [Leg] {
        items.filter { $0.mode.isSki }.enumerated().map { i, item in
            Leg(id: i, isRun: item.mode == .skiing, value: item.mode == .skiing ? item.elevationLoss : item.elevationGain)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "mountain.2").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TransportMode.skiing.color)
                InstrumentLabel(text: "Ski day")
                Spacer()
                Text("TOP \(Int(topAltitude.rounded())) M").font(Theme.mono(10, .medium)).foregroundStyle(Theme.tertiary)
            }
            HStack(alignment: .top, spacing: 0) {
                counter("Runs", Double(runs.count), Fmt.integer)
                counter("Vertical", vertical, { "\(Int($0.rounded())) m" })
                counter("Top speed", topSpeed * 3.6, { String(format: "%.1f", $0) }, unit: "km/h")
                counter("Ski", skiDistance / 1_000, { String(format: "%.1f", $0) }, unit: "km")
            }
            Chart(legs) { leg in
                BarMark(x: .value("Leg", leg.id), y: .value("Metres", leg.isRun ? -leg.value : leg.value), width: .ratio(0.55))
                    .foregroundStyle(leg.isRun ? TransportMode.skiing.color : TransportMode.lift.color.opacity(0.7))
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 56)
            Hairline()
            HStack(spacing: 14) {
                Text("\(lifts.count) lifts").font(Theme.mono(11))
                Text("lift time \(Format.duration(liftTime))").font(Theme.mono(11))
                Spacer()
                Text("\(lifts.filter { $0.detail == "Gondola" }.count) gondola · \(lifts.filter { $0.detail == "Chairlift" }.count) chair")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.tertiary)
            }
            .foregroundStyle(Theme.secondary)
        }
        .padding(16)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
    }

    private func counter(_ label: String, _ value: Double, _ format: @escaping (Double) -> String,
                         unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(text: label)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                CountUpTicker(value: value, format: format, font: Theme.mono(22, .semibold))
                if let unit { Text(unit).font(Theme.mono(10)).foregroundStyle(Theme.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
