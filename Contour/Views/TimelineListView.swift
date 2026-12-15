import SwiftData
import SwiftUI

/// The day as a route spine: solid dots for visits, mode glyphs for trips, borderless hairline rows.
struct TimelineTab: View {
    @Bindable var ui: TimelineUIState
    let items: [TimelineItem]
    let isSkiDay: Bool
    let ns: Namespace.ID
    let isFull: Bool

    var body: some View {
        ZStack(alignment: .top) {
            if let id = ui.expandedID, let item = items.first(where: { $0.id == id }) {
                ItemDetailView(ui: ui, item: item, items: items, isSkiDay: isSkiDay, ns: ns, isFull: isFull)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity))
            } else {
                list.transition(.opacity)
            }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 0) {
                if isSkiDay {
                    SkiDayCard(items: items)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 14)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    TimelineRow(ui: ui, item: item, isFirst: index == 0, isLast: index == items.count - 1,
                                isSelected: ui.selectedID == item.id, ns: ns) {
                        ui.expand(item, skiDay: isSkiDay)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if ui.selectedID == item.id {
                            ui.expand(item, skiDay: isSkiDay)
                        } else {
                            ui.select(item, skiDay: isSkiDay)
                        }
                    }
                }
                if items.isEmpty {
                    EmptyDayView()
                        .padding(.top, 30)
                }
            }
            .padding(.bottom, 40)
        }
        .scrollDisabled(!isFull)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, offset in
            if isFull && offset < -70 {
                withAnimation(Theme.spring) { ui.detent = .half }
            }
        }
        .sensoryFeedback(.selection, trigger: ui.selectedID)
    }
}

struct TimelineRow: View {
    @Bindable var ui: TimelineUIState
    let item: TimelineItem
    let isFirst: Bool
    let isLast: Bool
    let isSelected: Bool
    let ns: Namespace.ID
    let onExpand: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(Theme.clock(item.startDate))
                .font(Theme.num(11, .medium))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Theme.primary : Theme.secondary)
                .frame(width: 46, alignment: .leading)
                .padding(.top, item.isVisit ? 17 : 15)
            Spine(item: item, isFirst: isFirst, isLast: isLast, isSelected: isSelected)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                if item.isVisit { visitContent } else { tripContent }
            }
            .padding(.vertical, item.isVisit ? 12 : 10)
            .padding(.leading, 12)
            Spacer(minLength: 6)
            if isSelected {
                Button(action: onExpand) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .padding(.top, item.isVisit ? 9 : 7)
                .transition(.opacity)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(minHeight: item.isVisit ? 66 : 56, alignment: .top)
        .background(alignment: .bottom) {
            if !isLast { Hairline().padding(.leading, 18 + 46 + 26 + 12) }
        }
        .background {
            Rectangle()
                .fill(isSelected ? Color.white.opacity(0.045) : Color.clear)
                .matchedGeometryEffect(id: "card-\(item.id)", in: ns)
        }
        .animation(Theme.snap, value: isSelected)
    }

    private var visitContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isSelected, item.place != nil {
                // The selected visit's name opens its place screen (issue #8).
                Button { ui.showPlace(item.place) } label: {
                    HStack(spacing: 6) {
                        visitTitle
                        Image(systemName: "info.circle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .accessibilityHint("Shows the place")
            } else {
                visitTitle
            }
            HStack(spacing: 6) {
                Text(Format.duration(item.duration)).font(Theme.num(12)).monospacedDigit()
                if let locality = item.place?.locality {
                    Text("·").font(Theme.num(12))
                    Text(locality).font(Theme.sans(12)).lineLimit(1)
                }
                if !item.photoIDs.isEmpty {
                    Image(systemName: "photo").font(.system(size: 10))
                    Text("\(item.photoIDs.count)").font(Theme.num(11)).monospacedDigit()
                }
            }
            .foregroundStyle(Theme.secondary)
        }
    }

    private var visitTitle: some View {
        Text(item.title)
            .font(Theme.sans(17, .semibold))
            .foregroundStyle(Theme.primary)
            .lineLimit(1)
            .matchedGeometryEffect(id: "title-\(item.id)", in: ns, properties: .position)
    }

    private var tripContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(Theme.sans(15, .semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .matchedGeometryEffect(id: "title-\(item.id)", in: ns, properties: .position)
                if item.confidence < 0.42 && !item.isUserEdited {
                    Text("?").font(Theme.num(11, .bold)).foregroundStyle(Theme.secondary)
                        .accessibilityLabel("Low confidence")
                }
            }
            HStack(spacing: 10) {
                Text(Format.duration(item.duration))
                // "≈": part of the line crosses a silence and is estimated (issue #5).
                Text((item.hasEstimatedSegments ? "≈ " : "") + Format.distance(item.distance))
                if item.mode == .skiing {
                    Text("↓\(Int(item.elevationLoss.rounded())) m")
                } else if item.averageSpeed > 0.5 {
                    Text(Format.speedKmh(item.averageSpeed))
                }
            }
            .font(Theme.num(12))
            .monospacedDigit()
            .foregroundStyle(Theme.secondary)
            .contentTransition(.numericText())
            if isSelected {
                // One tap fixes the mode (issue #4); only the selected row grows, so the list never jumps.
                ModeStrip(ui: ui, item: item)
                    .padding(.top, 6)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
    }
}

/// The vertical route spine through one row, with the row's node.
struct Spine: View {
    let item: TimelineItem
    let isFirst: Bool
    let isLast: Bool
    let isSelected: Bool

    var body: some View {
        GeometryReader { geo in
            let nodeY: CGFloat = item.isVisit ? 24 : 21
            let x = geo.size.width / 2
            ZStack {
                if !isFirst {
                    Rectangle().fill(lineColor).frame(width: lineWidth, height: nodeY)
                        .position(x: x, y: nodeY / 2)
                }
                if !isLast {
                    Rectangle().fill(lineColor).frame(width: lineWidth, height: max(0, geo.size.height - nodeY))
                        .position(x: x, y: nodeY + (geo.size.height - nodeY) / 2)
                }
                node.position(x: x, y: nodeY)
            }
        }
    }

    private var lineColor: Color {
        // One blue for every trip, like the zoomed-out map; the selected trip shows its transport colour.
        item.isTrip ? (isSelected ? item.mode.color : Theme.routeBlue.opacity(0.75)) : Color.white.opacity(0.2)
    }

    private var lineWidth: CGFloat { item.isTrip ? 2 : 1 }

    @ViewBuilder private var node: some View {
        if item.isVisit {
            VisitDot(selected: isSelected, size: 10)
        } else {
            ModeGlyph(mode: item.mode, size: 22, tint: isSelected ? item.mode.color : Theme.routeBlue)
        }
    }
}

struct EmptyDayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Theme.tertiary)
            Text(model.demoLoading ? "Building demo days…"
                 : model.trackingEnabled ? "Nothing recorded yet." : "Recording is off.")
                .font(Theme.sans(15, .semibold))
            Text(model.demoLoading
                 ? "Synthetic days around public landmarks, run through the real engine."
                 : model.trackingEnabled
                 ? "Your visits and trips appear here as you move."
                 : "Turn on recording in Settings, or try the demo data.")
                .font(Theme.sans(13))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity)
    }
}
