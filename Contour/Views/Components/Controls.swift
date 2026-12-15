import SwiftUI

/// Text tabs with a soft pill that slides to the chosen tab (matched geometry, one shared spring).
struct PillTabs<T: Hashable>: View {
    @Binding var selection: T
    let tabs: [T]
    let title: (T) -> String
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    withAnimation(Theme.spring) { selection = tab }
                } label: {
                    Text(title(tab))
                        .font(Theme.sans(14, .semibold))
                        .foregroundStyle(selection == tab ? Theme.primary : Theme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background {
                            if selection == tab {
                                Capsule().fill(Theme.selection).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .fixedSize()
                        .frame(minHeight: Theme.minTap)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// A segmented control on a borderless surface track; the selected pill slides between options.
struct PillSegment<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let title: (T) -> String
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(Theme.spring) { selection = option }
                } label: {
                    Text(title(option))
                        .font(Theme.sans(13, .semibold))
                        .foregroundStyle(selection == option ? Theme.primary : Theme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            if selection == option {
                                Capsule().fill(Theme.selection).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Theme.surface))
        .frame(minHeight: Theme.minTap)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// One number with a small label, for hairline stat grids.
struct StatCell: View {
    let label: String
    let value: Double
    let format: (Double) -> String
    var placeholder: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(text: label)
            if let placeholder {
                Text(placeholder).font(Theme.num(16, .medium)).foregroundStyle(Theme.tertiary)
            } else {
                Ticker(value: value, format: format, font: Theme.num(16, .medium))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }
}

/// Grid of stats in rows of three with hairlines between rows.
struct StatGrid: View {
    struct Entry: Identifiable {
        let label: String
        let value: Double?
        let format: (Double) -> String
        var id: String { label }
    }

    let entries: [Entry]

    var body: some View {
        let rows = stride(from: 0, to: entries.count, by: 3).map { Array(entries[$0..<min($0 + 3, entries.count)]) }
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { r in
                Hairline()
                HStack(spacing: 0) {
                    ForEach(rows[r]) { e in
                        StatCell(label: e.label, value: e.value ?? 0, format: e.format, placeholder: e.value == nil ? "—" : nil)
                    }
                    ForEach(0..<(3 - rows[r].count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                }
            }
            Hairline()
        }
    }
}

/// Stat-cell formats, as functions to pass around. Each is `Format`'s (shared with the engine), so a distance or a
/// speed reads the same in the list, the detail, Insights and Explore, and a broken number shows "—" instead of
/// trapping.
enum Fmt {
    static func km(_ meters: Double) -> String { Format.distance(meters) }
    static func kmh(_ mps: Double) -> String { Format.speedKmh(mps) }
    static func meters(_ m: Double) -> String { Format.elevation(m) }
    static func integer(_ v: Double) -> String { Format.count(v) }
    static func bpm(_ v: Double) -> String { unit(Format.count(v), "bpm") }
    static func kcal(_ v: Double) -> String { unit(Format.count(v), "kcal") }
    static func minutes(_ seconds: Double) -> String { Format.duration(seconds) }

    private static func unit(_ value: String, _ unit: String) -> String {
        value == Format.missing ? value : "\(value) \(unit)"
    }
}

/// A short dashed rule, the legend for a route stretch estimated across a silence (drawn dashed on the map).
struct DashedRule: View {
    var color: Color = Theme.secondary

    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 0, y: geo.size.height / 2))
                p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height / 2))
            }
            .stroke(color, style: StrokeStyle(lineWidth: geo.size.height, lineCap: .round, dash: [2, 4]))
        }
        .accessibilityHidden(true)
    }
}

/// A round icon button on the sheet: a #121214 disc (or none) inside a 44 pt target, always with a spoken label.
struct RoundIconButton: View {
    enum Style { case filled, plain }

    let symbol: String
    let label: String
    var style: Style = .filled
    var size: CGFloat = 36
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .frame(width: size, height: size)
                .background { if style == .filled { Circle().fill(Theme.surface) } }
                .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(label)
    }
}
