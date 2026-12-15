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
            out.append(Point(id: i, km: geometry.distanceAlong(i) / 1_000, elevation: geometry.displayAltitudes[i],
                             speed: geometry.displaySpeeds[i] * 3.6))
        }
        if let last = out.last, last.id != n - 1, n > 0 {
            out.append(Point(id: n - 1, km: geometry.distanceAlong(n - 1) / 1_000,
                             elevation: geometry.displayAltitudes[n - 1], speed: geometry.displaySpeeds[n - 1] * 3.6))
        }
        return out
    }

    private func value(_ p: Point) -> Double { ui.profileMetric == .elevation ? p.elevation : p.speed }

    private func domain(_ points: [Point]) -> ClosedRange<Double> {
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

    /// What a profile means for this mode: speed for vehicles, elevation on foot, by bike and on skis.
    private var defaultMetric: ProfileMetric { mode.isMotorised || mode == .lift ? .speed : .elevation }

    var body: some View {
        // Built once per pass and shared by the domain and the chart (it was built twice per scrub frame).
        let pts = points
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                InstrumentLabel(text: "Profile")
                Spacer()
                PillSegment(selection: $ui.profileMetric, options: ProfileMetric.allCases) { $0.title }
            }
            readout
            chart(pts, domain: domain(pts))
        }
        .onChange(of: geometry.id, initial: true) { _, _ in
            if ui.profileMetric != defaultMetric { ui.profileMetric = defaultMetric }
        }
    }

    /// At rest the trip's own figures (highest point, average speed, distance, duration); while scrubbing the
    /// values at the marker. Plain text, so the digits keep up with the finger.
    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let i = ui.scrubIndex, geometry.points.indices.contains(i) {
                reading("Elevation", Fmt.meters(geometry.displayAltitudes[i]))
                reading("Speed", Fmt.kmh(geometry.displaySpeeds[i]))
                reading("Distance", Fmt.km(geometry.distanceAlong(i)))
                reading("At", Theme.clock(geometry.times[i]))
            } else {
                reading("Highest", Fmt.meters(geometry.displayAltitudes.max() ?? 0))
                reading("Average", Fmt.kmh(averageSpeed))
                reading("Distance", Fmt.km(geometry.reportedDistance))
                reading("Duration", Format.duration(duration))
            }
        }
    }

    private var duration: TimeInterval {
        guard let first = geometry.times.first, let last = geometry.times.last else { return 0 }
        return last.timeIntervalSince(first)
    }

    /// On the trip's own distance, like the summary line and the stat grid.
    private var averageSpeed: Double { duration > 0 ? geometry.reportedDistance / duration : 0 }

    private func reading(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            InstrumentLabel(text: label)
            Text(value).font(Theme.num(15, .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var unit: String { ui.profileMetric == .elevation ? "m" : "km/h" }

    private func summary(_ points: [Point]) -> String {
        let values = points.map(value)
        guard let lo = values.min(), let hi = values.max() else { return "No data" }
        return "\(ui.profileMetric.title) from \(Int(lo.rounded())) to \(Int(hi.rounded())) \(unit) over \(Fmt.km(geometry.reportedDistance))"
    }

    private func chart(_ pts: [Point], domain: ClosedRange<Double>) -> some View {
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
                AxisValueLabel().font(Theme.num(11)).foregroundStyle(Theme.secondary)
            }
        }
        .chartYAxis { yAxis }
        .frame(height: 132)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ui.profileMetric.title) profile")
        .accessibilityValue(summary(pts))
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
                                // The axis is on the trip's own scale (`reportedDistance`); the index search is on
                                // the drawn line's.
                                let scale = geometry.reportedDistance > 0 ? geometry.length / geometry.reportedDistance : 1
                                let target = min(max(0, km * 1_000 * scale), geometry.length)
                                ui.scrub(to: geometry.index(atDistance: target), in: geometry)
                            }
                    )
            }
        }
        .sensoryFeedback(.selection, trigger: hapticTick)
    }

    /// Values with their unit ("40 m", "30 km/h"), so the axis needs no decoding.
    private var yAxis: some AxisContent {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { (tick: AxisValue) in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
            AxisValueLabel {
                if let v = tick.as(Double.self) {
                    Text("\(Int(v.rounded())) \(unit)").font(Theme.num(11)).foregroundStyle(Theme.secondary)
                }
            }
        }
    }
}
