import SwiftUI

/// One-tap mode fix (issue #4): the trip's likely modes as titled chips in a scrolling row, the current one lit in
/// its mode colour, and "Other" at the end for the full list. A tap sets the mode (tapping the current one confirms
/// it) and offers the change for undo. The layout is the same for every trip.
struct ModeStrip: View {
    @Bindable var ui: TimelineUIState
    let item: TimelineItem
    @Environment(AppModel.self) private var model
    @State private var picks = 0

    /// How far the parent insets its content: the row runs to the sheet's edges and starts at the same inset.
    var inset: CGFloat = 18

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(item.quickModes.filter { $0 != .unknown }) { mode in
                    chip(mode)
                }
                otherMenu
            }
            .padding(.horizontal, inset)
        }
        .scrollIndicators(.hidden)
        .mask { edgeFade }
        .padding(.horizontal, -inset)
        .sensoryFeedback(.selection, trigger: picks)
    }

    /// Chips fade out at the sheet's edges instead of being cut off there, which also says the row scrolls.
    private var edgeFade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: inset)
            Rectangle().fill(Color.black)
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 72)
        }
    }

    private func chip(_ mode: TransportMode) -> some View {
        let isCurrent = mode == item.mode
        return Button {
            pick(mode)
        } label: {
            chipLabel(symbol: mode.symbol, title: mode.title, tint: isCurrent ? mode.color : Theme.secondary,
                      fill: isCurrent ? mode.color.opacity(0.2) : Theme.fill)
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .animation(Theme.snap, value: isCurrent)
    }

    /// Every mode, plus "Not sure".
    private var otherMenu: some View {
        Menu {
            ForEach(TransportMode.editable) { mode in
                Button { pick(mode) } label: { Label(mode.title, systemImage: mode.symbol) }
            }
            Divider()
            Button { pick(.unknown) } label: { Label("Not sure", systemImage: "questionmark") }
        } label: {
            chipLabel(symbol: "ellipsis", title: item.mode == .unknown ? "Not sure" : "Other",
                      tint: Theme.secondary, fill: Theme.fill)
        }
        .accessibilityLabel("Other modes")
    }

    private func chipLabel(symbol: String, title: String, tint: Color, fill: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(title).font(Theme.sans(13, .semibold)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 11)
        .frame(minHeight: 32)
        .background(Capsule().fill(fill))
        .frame(minHeight: Theme.minTap)
        .contentShape(Rectangle())
    }

    private func pick(_ mode: TransportMode) {
        let change = model.editor.setMode(item, mode)
        withAnimation(Theme.spring) {
            ui.editUndo = nil
            ui.modeUndo = change
        }
        picks += 1
    }
}

/// "Changed to Cycle · Undo": the undo bar after a mode change, with the new mode's glyph.
struct ModeUndoToast: View {
    let change: ModeChange
    let onUndo: () -> Void

    var body: some View {
        UndoToast(message: message, onUndo: onUndo) {
            ModeGlyph(mode: change.to, size: 24)
        }
    }

    private var message: String {
        let name = change.to == .unknown ? "Not sure" : change.to.title
        return change.from == change.to ? "Kept \(name)" : "Changed to \(name)"
    }
}
