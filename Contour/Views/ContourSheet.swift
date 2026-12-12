import SwiftUI

/// Detent heights for the bottom sheet, measured inside the safe area.
struct SheetMetrics {
    /// Safe-area height (screen minus status bar and home indicator).
    let container: CGFloat

    func height(_ detent: SheetDetent) -> CGFloat {
        switch detent {
        case .peek: return 152
        case .half: return max(300, container * 0.5)
        case .full: return container - 6
        }
    }

    func clamped(_ proposed: CGFloat) -> CGFloat {
        let low = height(.peek), high = height(.full)
        if proposed > high { return high + (proposed - high) * 0.15 }
        if proposed < low { return low - (low - proposed) * 0.3 }
        return proposed
    }
}

/// A three-detent draggable sheet (peek, half, full) drawn in the instrument style: #0A0A0C over ultra-thin
/// material, a 0.5 pt hairline edge, no shadow. Below full height its content does not scroll and every drag moves
/// the sheet; at full height the content scrolls and the header still drags it down.
struct ContourSheet<Header: View, Content: View>: View {
    @Binding var detent: SheetDetent
    let onHeightChange: (CGFloat) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: (_ isFull: Bool) -> Content
    @State private var drag: CGFloat = 0

    var body: some View {
        // The outer reader respects the safe area, so it reports the real status bar and home indicator insets;
        // the inner one ignores it to draw edge to edge (and would report zero insets).
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            sheet(top: insets.top, bottom: insets.bottom)
        }
    }

    private func sheet(top: CGFloat, bottom: CGFloat) -> some View {
        GeometryReader { geo in
            let metrics = SheetMetrics(container: geo.size.height - top - bottom)
            let height = metrics.clamped(metrics.height(detent) - drag)
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color.white.opacity(0.28))
                        .frame(width: 36, height: 4)
                        .padding(.top, 8)
                        .padding(.bottom, 8)
                    header()
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(dragGesture(metrics))
                // Content runs to the bottom edge; lists get the home indicator as an inset, so they scroll
                // under it instead of stopping short of it.
                content(detent == .full)
                    .safeAreaPadding(.bottom, bottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipped()
                    .gesture(dragGesture(metrics), including: detent == .full ? .subviews : .all)
            }
            .frame(width: geo.size.width, height: height + bottom, alignment: .top)
            .background {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(Theme.sheet.opacity(0.84))
                }
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
            .overlay {
                // A faint lit edge where the sheet meets the map, not an outline.
                UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: Theme.hairlineWidth)
            }
            .position(x: geo.size.width / 2, y: geo.size.height - (height + bottom) / 2)
            .onChange(of: height, initial: true) { _, h in onHeightChange(h + bottom) }
            .sensoryFeedback(.impact(weight: .light), trigger: detent)
        }
        .ignoresSafeArea()
    }

    private func dragGesture(_ metrics: SheetMetrics) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                drag = value.translation.height
            }
            .onEnded { value in
                let projected = metrics.height(detent) - value.predictedEndTranslation.height
                let target = SheetDetent.allCases.min {
                    abs(metrics.height($0) - projected) < abs(metrics.height($1) - projected)
                } ?? detent
                withAnimation(Theme.spring) {
                    detent = target
                    drag = 0
                }
            }
    }
}
