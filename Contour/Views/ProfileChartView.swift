import Charts
import SwiftUI

/// Elevation or speed along a trip. Dragging across it moves a marker along the real route on the map, with a
/// selection tick every few metres.
struct ProfileChartView: View {
    @Bindable var ui: TimelineUIState
    let geometry: RouteGeometry
    let mode: TransportMode

    private struct Point: Identifiable {
        let id: Int
        let km: Double
        let elevation: Double
        let speed: Double
    }

    private var points: [Point] {
        let n = geometry.points.count
        let step = max(1, n / 320)
        var out: [Point] = []
        for i in stride(from: 0, to: n, by: step) {
            out.append(Point(id: i, km: geometry.cumulative[i] / 1_000, elevation: geometry.displayAltitudes[i],
                             speed: geometry.displaySpeeds[i] * 3.6))
        }
        if let last = out.last, last.id != n - 1, n > 0 {
            out.append(Point(id: n - 1, km: geometry.cumulative[n - 1] / 1_000,
                             elevation: geometry.displayAltitudes[n - 1], speed: geometry.displaySpeeds[n - 1] * 3.6))
        }
        return out
    }

    private func value(_ p: Point) -> Double { ui.profileMetric == .elevation ? p.elevation : p.speed }

    private var domain: ClosedRange<Double> {
        let values = points.map(value)
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        let pad = max(2, (hi - lo) * 0.15)
        if ui.profileMetric == .speed { return 0...max(5, hi + pad) }
        return (lo - pad)...(hi + pad)
    }

    /// Changes every ~2% of the route, so the haptic ticks feel like detents rather than a buzz.
    private var hapticTick: Int {
        guard let i = ui.scrubIndex else { return -1 }
        return i / max(1, geometry.points.count / 50)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                InstrumentLabel(text: "Profile")
                Spacer()
                PillSegment(selection: $ui.profileMetric, options: ProfileMetric.allCases) { $0.title }
            }
            readout
            chart
        }
    }

    private var readout: some View {
        let i = ui.scrubIndex ?? (geometry.points.count - 1)
        let safe = min(max(0, i), max(0, geometry.points.count - 1))
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            reading("Elev", Ticker(value: geometry.displayAltitudes[safe], format: Fmt.meters,
                                   font: Theme.mono(15, .medium)))
            reading("Speed", Ticker(value: geometry.displaySpeeds[safe], format: Fmt.kmh, font: Theme.mono(15, .medium)))
            reading("Dist", Ticker(value: geometry.cumulative[safe], format: Fmt.km, font: Theme.mono(15, .medium)))
            reading("Time", Text(Theme.clockSeconds(geometry.times[safe])).font(Theme.mono(15, .medium)).monospacedDigit())
        }
        .opacity(ui.scrubIndex == nil ? 0.55 : 1)
    }

    private func reading<V: View>(_ label: String, _ value: V) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            InstrumentLabel(text: label)
            value
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chart: some View {
        let pts = points
        let base = domain.lowerBound
        return Chart {
            ForEach(pts) { p in
                AreaMark(x: .value("km", p.km), yStart: .value("base", base), yEnd: .value("value", value(p)))
                    .foregroundStyle(mode.color.opacity(0.10))
                    .interpolationMethod(.catmullRom)
                LineMark(x: .value("km", p.km), y: .value("value", value(p)))
                    .foregroundStyle(mode.color)
                    .lineStyle(StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.catmullRom)
            }
            if let i = ui.scrubIndex, geometry.cumulative.indices.contains(i) {
                RuleMark(x: .value("km", geometry.cumulative[i] / 1_000))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 0.5))
                PointMark(x: .value("km", geometry.cumulative[i] / 1_000),
                          y: .value("value", ui.profileMetric == .elevation
                                        ? geometry.displayAltitudes[i] : geometry.displaySpeeds[i] * 3.6))
                    .foregroundStyle(Color.white)
                    .symbolSize(36)
            }
        }
        .chartYScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
                AxisValueLabel().font(Theme.mono(9)).foregroundStyle(Theme.tertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
                AxisValueLabel().font(Theme.mono(9)).foregroundStyle(Theme.tertiary)
            }
        }
        .frame(height: 132)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                guard let plot = proxy.plotFrame else { return }
                                let x = drag.location.x - geo[plot].origin.x
                                guard let km: Double = proxy.value(atX: x) else { return }
                                let target = min(max(0, km * 1_000), geometry.length)
                                ui.scrub(to: geometry.index(atDistance: target), in: geometry)
                            }
                    )
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTick)
    }
}
