import CoreText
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
    static let secondary = Color.white.opacity(0.56)
    static let tertiary = Color.white.opacity(0.34)
    static let fill = Color.white.opacity(0.06)
    /// Sheet detents, day changes, tab and pill slides, and camera moves all share one spring.
    static let spring = Animation.spring(response: 0.36, dampingFraction: 0.86)
    /// Small state changes (a button turning on, a row highlighting).
    static let snap = Animation.spring(response: 0.28, dampingFraction: 0.86)

    /// Numbers that must not jitter: Red Hat Text with tabular figures.
    static func num(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        AppFont.font(.text, size: size, weight: weight, tabular: true)
    }

    /// Words: Red Hat Display from 20 pt up, Red Hat Text below.
    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        AppFont.font(size >= 20 ? .display : .text, size: size, weight: weight, tabular: false)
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

/// The bundled Red Hat variable fonts (SIL Open Font License 1.1, Resources/Fonts/OFL.txt). They are registered
/// once at launch and instanced at the weight asked for; the system font stands in if a file is missing.
/// Japanese falls back to the system's Hiragino Sans.
enum AppFont {
    enum Family: String {
        case text = "RedHatText-Regular", display = "RedHatDisplay-Regular"
    }

    static func register() {
        for name in ["RedHatText-Variable", "RedHatDisplay-Variable"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    static func font(_ family: Family, size: CGFloat, weight: Font.Weight, tabular: Bool) -> Font {
        Font(uiFont(family, size: size, weight: weight, tabular: tabular))
    }

    static func uiFont(_ family: Family, size: CGFloat, weight: Font.Weight, tabular: Bool) -> UIFont {
        let wghtAxis = 0x7767_6874 // 'wght'
        var attributes: [UIFontDescriptor.AttributeName: Any] = [
            .name: family.rawValue,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtAxis: axisValue(weight, family)],
        ]
        if tabular {
            attributes[.featureSettings] = [[UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                                             UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]]
        }
        let font = UIFont(descriptor: UIFontDescriptor(fontAttributes: attributes), size: size)
        guard font.fontName.hasPrefix("RedHat") else {
            let fallback = UIFont.systemFont(ofSize: size, weight: systemWeight(weight))
            return tabular ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: systemWeight(weight)) : fallback
        }
        return font
    }

    /// Red Hat Text runs from 300 to 700, Display from 300 to 900.
    private static func axisValue(_ weight: Font.Weight, _ family: Family) -> Double {
        let value: Double
        switch weight {
        case .ultraLight, .thin, .light: value = 300
        case .medium: value = 500
        case .semibold: value = 600
        case .bold: value = 700
        case .heavy: value = 800
        case .black: value = 900
        default: value = 400
        }
        return min(value, family == .text ? 700 : 900)
    }

    private static func systemWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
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
                withAnimation(.easeOut(duration: 0.9)) { shown = value }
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
