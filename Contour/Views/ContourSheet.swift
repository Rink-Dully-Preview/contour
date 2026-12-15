import SwiftUI

/// Detent heights for the bottom sheet, measured inside the safe area.
struct SheetMetrics {
    /// Safe-area height (screen minus status bar and home indicator).
    let container: CGFloat
    /// The status bar's height: at full height the sheet covers it too, so no sliver of map shows above it.
    var top: CGFloat = 0

    func height(_ detent: SheetDetent) -> CGFloat {
        switch detent {
        case .peek: return 152
        case .half: return max(300, container * 0.5)
        case .full: return container + top
        }
    }

    func clamped(_ proposed: CGFloat) -> CGFloat {
        let low = height(.peek), high = height(.full)
        if proposed > high { return high + (proposed - high) * 0.15 }
        if proposed < low { return low - (low - proposed) * 0.3 }
        return proposed
    }
}

/// A three-detent draggable sheet (peek, half, full) drawn in the instrument style: solid #0A0A0C, a faint lit top
/// edge, no shadow. Below full height its content does not scroll and every drag moves the sheet; at full height it
/// covers the whole screen (status bar included, with square corners), the content scrolls and the header still
/// drags it down. With `contentScrolls` (an open visit or trip) the content scrolls at every height and only the
/// header moves the sheet.
struct ContourSheet<Header: View, Content: View>: View {
    @Binding var detent: SheetDetent
    var contentScrolls = false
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
            let metrics = SheetMetrics(container: geo.size.height - top - bottom, top: top)
            let height = metrics.clamped(metrics.height(detent) - drag)
            // How far the sheet reaches into the status bar: its content starts below it.
            let overlap = max(0, min(top, height - metrics.container))
            let radius: CGFloat = overlap > top * 0.5 ? 0 : 22
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Theme.grabber)
                        .frame(width: 36, height: 4)
                        .padding(.top, 8 + overlap)
                        .padding(.bottom, 8)
                        .accessibilityHidden(true)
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
                    .gesture(dragGesture(metrics), including: detent == .full || contentScrolls ? .subviews : .all)
            }
            .frame(width: geo.size.width, height: height + bottom, alignment: .top)
            // Solid: the sheet is the same #0A0A0C over any map, so cards on it always read the same.
            .background(Theme.sheet)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous))
            .overlay {
                // A faint lit edge where the sheet meets the map, not an outline.
                UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(overlap > 0 ? 0 : 0.07), lineWidth: Theme.hairlineWidth)
            }
            .position(x: geo.size.width / 2, y: geo.size.height - (height + bottom) / 2)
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
