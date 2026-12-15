import CoreText
import SwiftUI
import UIKit

/// The bundled Red Hat variable fonts (SIL Open Font License 1.1, Resources/Fonts/OFL.txt). They are registered
/// once at launch (by the app and by the widget extension) and instanced at the weight asked for; the system font
/// stands in if a file is missing. Japanese falls back to the system's Hiragino Sans.
///
/// Sizes follow Dynamic Type: each size is scaled like the nearest system text style, with a cap so a hero number
/// or a dense row does not explode at the largest accessibility sizes.
enum AppFont {
    enum Family: String {
        case text = "RedHatText-Regular", display = "RedHatDisplay-Regular"
    }

    /// The reader's text size. `DynamicTypeRoot` keeps it in step with the environment before any font is built.
    nonisolated(unsafe) static var sizeCategory: UIContentSizeCategory = .large

    static func register() {
        for name in ["RedHatText-Variable", "RedHatDisplay-Variable"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// A Dynamic Type font: `size` is the size at the default text size.
    static func font(_ family: Family, size: CGFloat, weight: Font.Weight, tabular: Bool) -> Font {
        Font(uiFont(family, size: scaled(size), weight: weight, tabular: tabular))
    }

    /// A font at exactly `size` points (widgets, map labels that must fit a fixed shape).
    static func fixed(_ family: Family, size: CGFloat, weight: Font.Weight, tabular: Bool) -> Font {
        Font(uiFont(family, size: size, weight: weight, tabular: tabular))
    }

    /// `size` scaled for the reader's text size, like the nearest text style, and capped.
    static func scaled(_ size: CGFloat) -> CGFloat {
        guard sizeCategory != .large, sizeCategory != .unspecified else { return size }
        let traits = UITraitCollection(preferredContentSizeCategory: sizeCategory)
        let value = UIFontMetrics(forTextStyle: textStyle(for: size)).scaledValue(for: size, compatibleWith: traits)
        return min(value, size * maxScale(for: size))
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

    private static func textStyle(for size: CGFloat) -> UIFont.TextStyle {
        switch size {
        case ..<11.5: return .caption2
        case ..<12.5: return .caption1
        case ..<14: return .footnote
        case ..<15.5: return .subheadline
        case ..<16.5: return .callout
        case ..<19.5: return .body
        case ..<21.5: return .title3
        case ..<27: return .title2
        default: return .title1
        }
    }

    /// Small text may grow the most; titles less; hero numbers barely, so they keep their line.
    private static func maxScale(for size: CGFloat) -> CGFloat {
        switch size {
        case ..<16: return 1.7
        case ..<20: return 1.55
        case ..<28: return 1.35
        default: return 1.2
        }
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

/// Put at the root of a view tree: keeps `AppFont.sizeCategory` in step with the reader's text size and rebuilds
/// the tree when it changes, so every Red Hat font is built at the new size.
struct DynamicTypeRoot: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        AppFont.sizeCategory = UIContentSizeCategory(typeSize)
        return content.id(typeSize)
    }
}
