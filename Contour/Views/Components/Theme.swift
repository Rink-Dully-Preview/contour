import SwiftUI

/// Swiss topographic instrument: OLED black, translucent near-black sheets, 0.5 pt hairlines, no shadows,
/// no glows, colour only for transport modes. SF Pro for names, SF Mono with monospaced digits for every number.
enum Theme {
    static let canvas = Color.black
    static let sheet = Color(hex: 0x0A0A0C)
    static let hairline = Color.white.opacity(0.12)
    static let hairlineWidth: CGFloat = 0.5
    static let primary = Color.white
    static let secondary = Color.white.opacity(0.56)
    static let tertiary = Color.white.opacity(0.34)
    static let fill = Color.white.opacity(0.06)
    static let spring = Animation.spring(response: 0.45, dampingFraction: 0.86)
    static let snap = Animation.spring(response: 0.32, dampingFraction: 0.82)

    /// SF Mono for numbers that must not jitter.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let clockSecondsFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// 24-hour time, like an instrument.
    static func clock(_ date: Date) -> String { clockFormatter.string(from: date) }
    static func clockSeconds(_ date: Date) -> String { clockSecondsFormatter.string(from: date) }
}

/// A 0.5 pt rule.
struct Hairline: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: vertical ? Theme.hairlineWidth : nil, height: vertical ? nil : Theme.hairlineWidth)
    }
}

/// Small uppercase label above a group, in SF Mono.
struct InstrumentLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(Theme.mono(10, .medium))
            .tracking(1.2)
            .foregroundStyle(Theme.tertiary)
    }
}

/// A live number that rolls digit by digit instead of jumping.
struct Ticker: View {
    let value: Double
    let format: (Double) -> String
    var font: Font = Theme.mono(15, .medium)
    var color: Color = Theme.primary

    var body: some View {
        Text(format(value))
            .font(font)
            .monospacedDigit()
            .foregroundStyle(color)
            .contentTransition(.numericText(value: value))
            .animation(Theme.snap, value: value)
    }
}

/// Counts up from zero when it first appears (ski counters, insight totals).
struct CountUpTicker: View {
    let value: Double
    let format: (Double) -> String
    var font: Font = Theme.mono(28, .semibold)
    @State private var shown: Double = 0

    var body: some View {
        Ticker(value: shown, format: format, font: font)
            .onAppear {
                withAnimation(.easeOut(duration: 0.9)) { shown = value }
            }
            .onChange(of: value) { _, new in
                withAnimation(Theme.snap) { shown = new }
            }
    }
}

/// Transport mode icon in a hairline ring tinted with the mode colour.
struct ModeGlyph: View {
    let mode: TransportMode
    var size: CGFloat = 22

    var body: some View {
        ZStack {
            Circle().fill(Color.black)
            Circle().strokeBorder(mode.color.opacity(0.9), lineWidth: 1)
            Image(systemName: mode.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(mode.color)
        }
        .frame(width: size, height: size)
    }
}

/// The solid dot that marks a visit, on the timeline spine and on the map.
struct VisitDot: View {
    var selected = false
    var size: CGFloat = 10

    var body: some View {
        ZStack {
            Circle().fill(Color.black).frame(width: size + 6, height: size + 6)
            Circle().fill(Color.white).frame(width: size, height: size)
            if selected {
                Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1).frame(width: size + 14, height: size + 14)
            }
        }
    }
}

/// Square instrument button with a hairline border on translucent black.
struct InstrumentButton: View {
    let symbol: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? Color.black : Color.white)
                .frame(width: 40, height: 40)
                .background {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Rectangle().fill(active ? Color.white : Theme.sheet.opacity(0.7))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: active)
    }
}

/// Text button used in hairline action rows.
struct HairlineAction: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 15, weight: .regular))
                Text(title).font(Theme.sans(11, .medium))
            }
            .foregroundStyle(role == .destructive ? Color(hex: 0xF87171) : Theme.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// The sheet material: #0A0A0C over ultra-thin material, no shadow.
    func instrumentBackground(cornerRadius: CGFloat = 0) -> some View {
        background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Theme.sheet.opacity(0.82))
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}
