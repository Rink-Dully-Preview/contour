import SwiftUI
import UIKit

/// Quiet night map: OLED black, near-black sheets, cards as layered surfaces rather than outlined boxes, no
/// shadows. Routes are one Google-Timeline blue at a glance and take their transport colours as you zoom in.
/// Red Hat Display for titles, Red Hat Text for everything else, with tabular figures for numbers.
enum Theme {
    /// Every route at a glance, the selected-state accent and links.
    static let routeBlue = Color(hex: 0x4F8EF7)
    /// The darker rim under a blue route, like Google Timeline's line casing.
    static let routeCasing = Color(hex: 0x163A82)
    static let accent = Color(hex: 0x6AA2FF)
    static let canvas = Color.black
    static let sheet = Color(hex: 0x0A0A0C)
    /// A card or control on the sheet: one step lighter than the sheet, no border.
    static let surface = Color(hex: 0x121214)
    /// The selected pill inside a surface.
    static let selection = Color.white.opacity(0.13)
    static let hairline = Color.white.opacity(0.12)
    static let hairlineWidth: CGFloat = 0.5
    static let primary = Color.white
    static let secondary = Color.white.opacity(0.62)
    /// Small supporting text: at least 4.5:1 on both the sheet and a surface.
    static let tertiary = Color.white.opacity(0.5)
    /// Switched-off or unavailable controls only, never text that must be read.
    static let disabled = Color.white.opacity(0.3)
    static let fill = Color.white.opacity(0.06)
    /// The selected row on the sheet.
    static let rowSelected = Color.white.opacity(0.045)
    /// The sheet's drag handle.
    static let grabber = Color.white.opacity(0.28)
    /// Delete and other destructive actions.
    static let destructive = Color(hex: 0xF87171)
    /// More than the period before (always paired with an arrow, never colour alone).
    static let up = Color(hex: 0x6EE7A8)
    /// Less than the period before.
    static let down = Color(hex: 0xFFA581)
    /// Sheet detents, day changes, tab and pill slides, and camera moves all share one spring. With Reduce Motion
    /// on it becomes a short ease with no overshoot.
    static var spring: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.36, dampingFraction: 0.86)
    }
    /// Small state changes (a button turning on, a row highlighting).
    static var snap: Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 0.86)
    }
    /// The system Reduce Motion switch, readable outside views (camera flights, the route draw-in).
    static var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    /// The smallest comfortable tap target.
    static let minTap: CGFloat = 44

    /// Numbers that must not jitter: Red Hat Text with tabular figures.
    static func num(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        AppFont.font(.text, size: size, weight: weight, tabular: true)
    }

    /// Words: Red Hat Display from 20 pt up, Red Hat Text below.
    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        AppFont.font(size >= 20 ? .display : .text, size: size, weight: weight, tabular: false)
    }

    /// A title in Red Hat Display at any size (a 17 pt card title, a hero figure's line).
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold, tabular: Bool = false) -> Font {
        AppFont.font(.display, size: size, weight: weight, tabular: tabular)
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

/// Small label above a group, in sentence case.
struct InstrumentLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.sans(12, .semibold))
            .foregroundStyle(Theme.tertiary)
    }
}

/// A live number that rolls digit by digit instead of jumping.
struct Ticker: View {
    let value: Double
    let format: (Double) -> String
    var font: Font = Theme.num(15, .medium)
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
    var font: Font = Theme.num(28, .semibold)
    @State private var shown: Double = 0

    var body: some View {
        Ticker(value: shown, format: format, font: font)
            .onAppear {
                // With Reduce Motion the number simply shows; it does not count.
                if Theme.reduceMotion { shown = value } else { withAnimation(.easeOut(duration: 0.9)) { shown = value } }
            }
            .onChange(of: value) { _, new in
                withAnimation(Theme.snap) { shown = new }
            }
    }
}

/// Transport mode icon in a hairline ring, tinted with the mode colour unless a tint is given.
struct ModeGlyph: View {
    let mode: TransportMode
    var size: CGFloat = 22
    var tint: Color?

    var body: some View {
        let color = tint ?? mode.color
        ZStack {
            Circle().fill(Color.black)
            Circle().strokeBorder(color.opacity(0.9), lineWidth: 1)
            Image(systemName: mode.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(color)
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

/// Round glass button over the map, 44 pt. Switched on, its icon and a thin ring turn the accent colour (a solid
/// white disc used to be the brightest thing on the map). Always give it a spoken label.
struct InstrumentButton: View {
    let symbol: String
    var active = false
    var label: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(active ? Theme.accent : Color.white)
                .frame(width: Theme.minTap, height: Theme.minTap)
                .background {
                    ZStack {
                        Circle().fill(.ultraThinMaterial)
                        Circle().fill(Color.black.opacity(0.32))
                        if active { Circle().strokeBorder(Theme.accent.opacity(0.8), lineWidth: 1.5) }
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressScale())
        .animation(Theme.snap, value: active)
        .sensoryFeedback(.selection, trigger: active)
        .accessibilityLabel(label ?? symbol)
        .accessibilityValue(active ? "On" : "")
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
            .foregroundStyle(role == .destructive ? Theme.destructive : Theme.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
