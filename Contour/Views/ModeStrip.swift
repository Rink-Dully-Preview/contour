import SwiftUI

/// One-tap mode fix (issue #4): the trip's likely modes as chips, the current one lit in its mode colour.
/// A tap sets the mode (tapping the current one confirms it) and offers the change for undo.
struct ModeStrip: View {
    @Bindable var ui: TimelineUIState
    let item: TimelineItem
    @Environment(AppModel.self) private var model
    @State private var picks = 0

    var body: some View {
        // Titles on every chip when they fit, only on the current one when not, and a scrolling row as a last
        // resort (large Dynamic Type).
        ViewThatFits(in: .horizontal) {
            chips(titles: .all)
            chips(titles: .current)
            ScrollView(.horizontal) {
                chips(titles: .current)
            }
            .scrollIndicators(.hidden)
        }
        .sensoryFeedback(.selection, trigger: picks)
    }

    private enum Titles { case all, current }

    private func chips(titles: Titles) -> some View {
        HStack(spacing: 6) {
            ForEach(item.quickModes) { mode in
                chip(mode, showsTitle: titles == .all || mode == item.mode)
            }
        }
    }

    private func chip(_ mode: TransportMode, showsTitle: Bool) -> some View {
        let isCurrent = mode == item.mode
        let tint = isCurrent ? mode.color : Theme.secondary
        return Button {
            pick(mode)
        } label: {
            HStack(spacing: 5) {
                if mode == .unknown {
                    Text("?").font(Theme.num(13, .bold))
                } else {
                    Image(systemName: mode.symbol).font(.system(size: 11, weight: .semibold))
                    if showsTitle {
                        Text(mode.title).font(Theme.sans(12, .semibold)).lineLimit(1).fixedSize()
                    }
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, showsTitle && mode != .unknown ? 10 : 0)
            .frame(minWidth: 32, minHeight: 30)
            .background {
                Capsule().fill(isCurrent ? mode.color.opacity(0.2) : Theme.fill)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(mode == .unknown ? "Not sure" : mode.title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .animation(Theme.snap, value: isCurrent)
    }

    private func pick(_ mode: TransportMode) {
        let change = model.editor.setMode(item, mode)
        withAnimation(Theme.spring) { ui.modeUndo = change }
        picks += 1
    }
}

/// "Changed to Cycle · Undo": a glass pill over the bottom of the screen after a mode change.
struct ModeUndoToast: View {
    let change: ModeChange
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ModeGlyph(mode: change.to, size: 24)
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
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(minHeight: 44)
        .glassCapsule()
    }

    private var message: String {
        let name = change.to == .unknown ? "?" : change.to.title
        return change.from == change.to ? "Kept \(name)" : "Changed to \(name)"
    }
}
