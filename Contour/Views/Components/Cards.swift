import SwiftUI

/// The app's own grouped list: a sentence-case title, a borderless #121214 card of rows and an optional footnote.
/// Put a `CardDivider` between rows.
struct CardSection<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(Theme.sans(13, .semibold))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content() }
                .surfaceCard(cornerRadius: 16)
            if let footer {
                Text(footer)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// A 0.5 pt rule between rows on a card, inset like the row text.
struct CardDivider: View {
    var inset: CGFloat = 16

    var body: some View {
        Hairline().padding(.leading, inset)
    }
}

/// The icon column of a card row, so titles line up whether or not a row has a symbol.
private struct RowSymbol: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

/// Title and optional detail line of a card row.
private struct RowText: View {
    let title: String
    let detail: String?
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.sans(15, .medium))
                .foregroundStyle(color)
            if let detail {
                Text(detail)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A label and its value on a card: "Version · 1.4".
struct CardValueRow: View {
    let title: String
    let value: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 12) {
            if let symbol { RowSymbol(symbol: symbol, color: Theme.secondary) }
            Text(title).font(Theme.sans(15, .medium)).foregroundStyle(Theme.primary)
            Spacer(minLength: 12)
            Text(value)
                .font(Theme.num(14))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
    }
}

/// A tappable card row: symbol, title, what it does, and a chevron when it opens a page.
struct CardButtonRow: View {
    let title: String
    var detail: String?
    var symbol: String?
    var role: ButtonRole?
    var chevron = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    private var tint: Color {
        if !isEnabled { return Theme.disabled }
        return role == .destructive ? Theme.destructive : Theme.primary
    }

    var body: some View {
        Button(role: role, action: action) {
            CardRowLabel(title: title, detail: detail, symbol: symbol, tint: tint, chevron: chevron)
        }
        .buttonStyle(CardRowStyle())
    }
}

/// The inside of a tappable row, shared by buttons, menus and navigation links.
struct CardRowLabel: View {
    let title: String
    var detail: String?
    var symbol: String?
    var tint: Color = Theme.primary
    var chevron = false
    var value: String?

    var body: some View {
        HStack(spacing: 12) {
            if let symbol { RowSymbol(symbol: symbol, color: tint) }
            RowText(title: title, detail: detail, color: tint)
            if let value {
                Text(value).font(Theme.num(14)).foregroundStyle(Theme.secondary)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}

/// A switch on a card, in Red Hat, tinted with the accent.
struct CardToggleRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            RowText(title: title, detail: detail, color: Theme.primary)
        }
        .tint(Theme.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 50)
    }
}

/// Something that needs the person: what is wrong, why it matters, and one action that fixes it.
struct CardStatusRow: View {
    let symbol: String
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RowSymbol(symbol: symbol, color: Theme.primary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 8) {
                RowText(title: title, detail: detail, color: Theme.primary)
                Button(action: action) {
                    Text(actionTitle)
                        .font(Theme.sans(14, .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                        .frame(minHeight: Theme.minTap)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

/// A short line of feedback under a card's rows: secondary, or destructive red for an error.
struct CardMessage: View {
    let text: String
    var isError = false

    var body: some View {
        Text(text)
            .font(Theme.sans(13))
            .foregroundStyle(isError ? Theme.destructive : Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
    }
}

/// A row that lights up while pressed instead of shrinking (rows are full width).
struct CardRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.fill : Color.clear)
    }
}

/// "Merged · Undo": a glass pill over the bottom of the screen after an edit that can be taken back.
struct UndoToast<Glyph: View>: View {
    let message: String
    let onUndo: () -> Void
    @ViewBuilder let glyph: () -> Glyph

    var body: some View {
        HStack(spacing: 10) {
            glyph()
            Text(message)
                .font(Theme.sans(14, .semibold))
                .foregroundStyle(Theme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("·").font(Theme.sans(14, .semibold)).foregroundStyle(Theme.tertiary)
            Button(action: onUndo) {
                Text("Undo")
                    .font(Theme.sans(14, .bold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6)
                    .frame(minHeight: Theme.minTap)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(minHeight: 44)
        .glassCapsule()
        .accessibilityElement(children: .contain)
    }
}

/// A white symbol in a hairline ring: the toast glyph for an edit that has no transport mode.
struct EditGlyph: View {
    let symbol: String
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            Circle().fill(Color.black)
            Circle().strokeBorder(Color.white.opacity(0.7), lineWidth: 1)
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(Color.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
