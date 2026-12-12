import SwiftUI

/// Fog of World: toggle the layer, see how much is cleared, and "% explored" per ward or city.
struct ExploreView: View {
    @Bindable var ui: TimelineUIState
    let isFull: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let fog = model.fog
        let stats = fog.localityStats()
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        InstrumentLabel(text: "Fog of world")
                        Text("The map clears wherever you have been.")
                            .font(Theme.sans(13))
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    Toggle("Fog layer", isOn: $ui.showFog)
                        .labelsHidden()
                        .tint(Color(hex: 0x38BDF8))
                }
                HStack(spacing: 0) {
                    figure("Explored", Ticker(value: fog.exploredArea / 1_000_000, format: { String(format: "%.2f km²", $0) },
                                              font: Theme.mono(18, .semibold)))
                    figure("Cells", Ticker(value: Double(fog.cells.count), format: Fmt.integer, font: Theme.mono(18, .semibold)))
                    figure("Districts", Ticker(value: Double(stats.count), format: Fmt.integer, font: Theme.mono(18, .semibold)))
                }
                InstrumentLabel(text: "By ward / city")
                VStack(spacing: 0) {
                    let largest = stats.compactMap(\.fraction).max() ?? 0
                    ForEach(stats) { stat in
                        LocalityRow(stat: stat, largestFraction: largest)
                        Hairline()
                    }
                }
                if stats.isEmpty {
                    Text("Districts appear once Contour has looked up where your explored cells are. This happens slowly in the background.")
                        .font(Theme.sans(13))
                        .foregroundStyle(Theme.secondary)
                }
                Text("Cells are about 60 m across. Ward areas for Tokyo's 23 wards are built in; other areas are estimated (≈).")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .scrollDisabled(!isFull)
        .scrollIndicators(.hidden)
        .task {
            if !model.isDemo { await fog.resolveLocalities() }
        }
    }

    private func figure<V: View>(_ label: String, _ value: V) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(text: label)
            value
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LocalityRow: View {
    let stat: FogStore.LocalityStat
    /// Bars are relative to the most explored district, so small shares stay readable; the number is absolute.
    let largestFraction: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(stat.name).font(Theme.sans(15, .semibold))
                Spacer()
                if let f = stat.fraction {
                    Ticker(value: f * 100, format: { (stat.isApproximate ? "≈" : "") + String(format: "%.2f%%", $0) },
                           font: Theme.mono(14, .semibold))
                } else {
                    Text("—").font(Theme.mono(14)).foregroundStyle(Theme.tertiary)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.hairline).frame(height: 2)
                    Rectangle().fill(Color.white)
                        .frame(width: geo.size.width * CGFloat(barShare), height: 2)
                }
            }
            .frame(height: 2)
            Text(areaText).font(Theme.mono(10)).foregroundStyle(Theme.tertiary)
        }
        .padding(.vertical, 12)
    }

    private var barShare: Double {
        guard let f = stat.fraction, largestFraction > 0 else { return 0.004 }
        return min(1, max(0.004, f / largestFraction))
    }

    private var areaText: String {
        let explored = String(format: "%.2f", stat.exploredArea / 1_000_000)
        guard let total = stat.totalArea else { return "\(explored) km² cleared" }
        return "\(explored) of \(String(format: "%.1f", total / 1_000_000)) km²"
    }
}
