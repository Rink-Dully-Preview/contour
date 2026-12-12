import SwiftUI

/// Text tabs with a sliding underline that springs between them (no chunky tab bar).
struct PillTabs<T: Hashable>: View {
    @Binding var selection: T
    let tabs: [T]
    let title: (T) -> String
    @Namespace private var underline

    var body: some View {
        HStack(spacing: 22) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.8)) { selection = tab }
                } label: {
                    VStack(spacing: 7) {
                        Text(title(tab))
                            .font(Theme.sans(13, .semibold))
                            .foregroundStyle(selection == tab ? Theme.primary : Theme.tertiary)
                        ZStack {
                            Color.clear.frame(height: 2)
                            if selection == tab {
                                Capsule().fill(Color.white).frame(height: 2)
                                    .matchedGeometryEffect(id: "underline", in: underline)
                            }
                        }
                    }
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// A capsule segmented control whose white pill slides to the chosen option.
struct PillSegment<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let title: (T) -> String
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { selection = option }
                } label: {
                    Text(title(option))
                        .font(Theme.sans(12, .semibold))
                        .foregroundStyle(selection == option ? Color.black : Theme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            if selection == option {
                                Capsule().fill(Color.white).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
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
                Text(placeholder).font(Theme.mono(16, .medium)).foregroundStyle(Theme.tertiary)
            } else {
                Ticker(value: value, format: format, font: Theme.mono(16, .medium))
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

enum Fmt {
    static func km(_ meters: Double) -> String { String(format: "%.2f km", meters / 1_000) }
    static func kmh(_ mps: Double) -> String { String(format: "%.1f km/h", max(0, mps) * 3.6) }
    static func meters(_ m: Double) -> String { "\(Int(m.rounded())) m" }
    static func integer(_ v: Double) -> String { "\(Int(v.rounded()))" }
    static func bpm(_ v: Double) -> String { "\(Int(v.rounded())) bpm" }
    static func kcal(_ v: Double) -> String { "\(Int(v.rounded())) kcal" }
    static func minutes(_ seconds: Double) -> String { Format.duration(seconds) }
}
