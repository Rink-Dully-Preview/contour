import SwiftUI

/// Swiss topographic instrument: OLED black, translucent near-black sheets, cards as quiet layered surfaces
/// rather than outlined boxes, no shadows, colour only for transport modes. SF Pro for names, SF Mono with
/// monospaced digits for every number.
enum Theme {
    static let canvas = Color.black
    static let sheet = Color(hex: 0x0A0A0C)
    /// A card or control on the sheet: one step lighter than the sheet, no border.
    static let surface = Color(hex: 0x121214)
    /// The selected pill inside a surface.
    static let selection = Color.white.opacity(0.13)
    static let hairline = Color.white.opacity(0.12)
    static let hairlineWidth: CGFloat = 0.5
    static let primary = Color.white
    static let secondary = Color.white.opacity(0.56)
    static let tertiary = Color.white.opacity(0.34)
    static let fill = Color.white.opacity(0.06)
    /// Sheet detents, day changes, tab and pill slides, and camera moves all share one spring.
    static let spring = Animation.spring(response: 0.36, dampingFraction: 0.86)
    /// Small state changes (a button turning on, a row highlighting).
    static let snap = Animation.spring(response: 0.28, dampingFraction: 0.86)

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

/// Round glass button over the map: ultra-thin material, white when switched on.
struct InstrumentButton: View {
    let symbol: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? Color.black : Color.white)
                .frame(width: 42, height: 42)
                .background {
                    ZStack {
                        Circle().fill(.ultraThinMaterial)
                        Circle().fill(active ? Color.white : Color.black.opacity(0.22))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .animation(Theme.snap, value: active)
        .sensoryFeedback(.selection, trigger: active)
    }
}

/// Shrinks a little while pressed, springing back on release.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(Theme.snap, value: configuration.isPressed)
    }
}

extension View {
    /// Glass for small things floating over the map (chips, the compass column).
    func glassCapsule() -> some View {
        background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.black.opacity(0.22))
            }
        }
    }

    /// A card on the sheet: the surface colour with continuous corners, no outline.
    func surfaceCard(cornerRadius: CGFloat = 18) -> some View {
        background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Theme.surface))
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
