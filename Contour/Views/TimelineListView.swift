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
                ItemDetailView(ui: ui, item: item, items: items, ns: ns)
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
                } else if !items.isEmpty {
                    DaySummary(items: items)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 6)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    // One tap opens the item (the map flies to it and draws it in at the same time). A tap on the
                    // map only previews: the row is then selected and offers the one-tap mode fix.
                    TimelineRow(ui: ui, item: item, destination: destination(after: index),
                                isFirst: index == 0, isLast: index == items.count - 1,
                                isSelected: ui.selectedID == item.id, ns: ns) {
                        ui.expand(item, skiDay: isSkiDay)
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

    /// Where a trip went: the visit right after it (the last leg of a journey names it, earlier legs don't
    /// repeat it).
    private func destination(after index: Int) -> String? {
        guard items[index].isTrip, index + 1 < items.count, items[index + 1].isVisit else { return nil }
        return items[index + 1].title
    }
}

/// The day at a glance above the list: distance, time moving and places.
struct DaySummary: View {
    let items: [TimelineItem]

    var body: some View {
        let trips = items.filter(\.isTrip)
        let distance = trips.reduce(0) { $0 + $1.distance }
        let moving = trips.reduce(0) { $0 + $1.duration }
        let places = Set(items.filter(\.isVisit).map { $0.place?.id.uuidString ?? $0.title }).count
        HStack(spacing: 6) {
            Text(Format.distance(distance)).foregroundStyle(Theme.primary)
            Text("·")
            Text("\(Format.duration(moving)) moving")
            Text("·")
            Text(places == 1 ? "1 place" : "\(places) places")
            Spacer(minLength: 0)
        }
        .font(Theme.num(14, .medium))
        .foregroundStyle(Theme.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Day summary")
        .accessibilityValue("\(Format.distance(distance)), \(Format.duration(moving)) moving, \(places) places")
    }
}

struct TimelineRow: View {
    @Bindable var ui: TimelineUIState
    let item: TimelineItem
    var destination: String?
    let isFirst: Bool
    let isLast: Bool
    let isSelected: Bool
    let ns: Namespace.ID
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) { main }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenLabel)
                .accessibilityHint("Opens the details")
                .accessibilityAddTraits(.isButton)
            if isSelected && item.isTrip {
                // One tap fixes the mode (issue #4); only the selected row grows, so the list never jumps.
                // Next to the spine it starts flush and fades out at the sheet's trailing edge.
                ModeStrip(ui: ui, item: item, inset: 0)
                    .padding(.leading, 18 + 46 + 26 + 12)
                    .padding(.bottom, 8)
                    .background(alignment: .leading) { spineContinuation }
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .background(alignment: .bottom) {
            if !isLast { Hairline().padding(.leading, 18 + 46 + 26 + 12).padding(.trailing, 18) }
        }
        .background {
            Rectangle()
                .fill(isSelected ? Theme.rowSelected : Color.clear)
                .matchedGeometryEffect(id: "card-\(item.id)", in: ns)
        }
        .animation(Theme.snap, value: isSelected)
    }

    /// The spine keeps running past the mode strip.
    private var spineContinuation: some View {
        Rectangle().fill(item.mode.color).frame(width: 2)
            .padding(.leading, 18 + 46 + 12)
    }

    private var main: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(Theme.clock(item.startDate))
                .font(Theme.num(13, .medium))
                .foregroundStyle(isSelected ? Theme.primary : Theme.secondary)
                .frame(width: 46, alignment: .leading)
                .padding(.top, item.isVisit ? 15 : 13)
            Spine(item: item, isFirst: isFirst, isLast: isLast && !(isSelected && item.isTrip), isSelected: isSelected)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                if item.isVisit { visitContent } else { tripContent }
            }
            .padding(.vertical, item.isVisit ? 12 : 10)
            .padding(.leading, 12)
            Spacer(minLength: 6)
        }
        .padding(.leading, 18)
        .padding(.trailing, 18)
        .frame(minHeight: item.isVisit ? 66 : 60, alignment: .top)
        .contentShape(Rectangle())
    }

    private var visitContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
                .font(Theme.sans(17, .semibold))
                .foregroundStyle(Theme.primary)
                .lineLimit(2)
                .matchedGeometryEffect(id: "title-\(item.id)", in: ns, properties: .position)
            HStack(spacing: 6) {
                Text(Format.duration(item.duration)).font(Theme.num(13))
                if let locality = item.place?.locality {
                    Text("·").font(Theme.num(13))
                    Text(locality).font(Theme.sans(13)).lineLimit(1)
                }
                if !item.photoIDs.isEmpty {
                    Text("·").font(Theme.num(13))
                    Image(systemName: "photo").font(.system(size: 11))
                    Text("\(item.photoIDs.count)").font(Theme.num(13))
                }
            }
            .foregroundStyle(Theme.secondary)
        }
    }

    private var tripContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(item.title)
                    .font(Theme.sans(16, .semibold))
                    .foregroundStyle(Theme.primary)
                    .contentTransition(.opacity)
                    .matchedGeometryEffect(id: "title-\(item.id)", in: ns, properties: .position)
                if let destination {
                    Text("to \(destination)")
                        .font(Theme.sans(16, .medium))
                        .foregroundStyle(Theme.secondary)
                }
                if item.confidence < 0.42 && !item.isUserEdited {
                    Text("?").font(Theme.num(13, .bold)).foregroundStyle(Theme.secondary)
                }
            }
            .lineLimit(1)
            HStack(spacing: 6) {
                Text(Format.duration(item.duration))
                Text("·")
                // "≈": part of the line crosses a silence and is estimated (issue #5).
                Text((item.hasEstimatedSegments ? "≈ " : "") + Format.distance(item.distance))
                if item.mode == .skiing {
                    Text("·")
                    Text("↓\(Int(item.elevationLoss.rounded())) m")
                } else if item.averageSpeed > 0.5 {
                    Text("·")
                    Text(Format.speedKmh(item.averageSpeed))
                }
            }
            .font(Theme.num(13))
            .foregroundStyle(Theme.secondary)
            .contentTransition(.numericText())
            .lineLimit(1)
            if item.hasEstimatedSegments {
                // The same dashes as the map, so the "≈" has a meaning on the list too.
                HStack(spacing: 6) {
                    DashedRule(color: Theme.tertiary).frame(width: 16, height: 2)
                    Text("Part of the route is estimated").font(Theme.sans(12)).foregroundStyle(Theme.tertiary)
                }
            }
        }
    }

    private var spokenLabel: String {
        let time = "\(Theme.clock(item.startDate)) to \(Theme.clock(item.endDate))"
        if item.isVisit {
            var parts = [item.title, time, Format.duration(item.duration)]
            if let locality = item.place?.locality { parts.append(locality) }
            if !item.photoIDs.isEmpty { parts.append("\(item.photoIDs.count) photos") }
            return parts.joined(separator: ", ")
        }
        var parts = [item.title + (destination.map { " to \($0)" } ?? ""), time, Format.duration(item.duration),
                     (item.hasEstimatedSegments ? "about " : "") + Format.distance(item.distance)]
        if item.averageSpeed > 0.5 && item.mode != .skiing { parts.append(Format.speedKmh(item.averageSpeed)) }
        if item.hasEstimatedSegments { parts.append("part of the route is estimated") }
        return parts.joined(separator: ", ")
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
        item.isTrip ? (isSelected ? item.mode.color : Theme.routeBlue.opacity(0.75)) : Color.white.opacity(0.24)
    }

    private var lineWidth: CGFloat { item.isTrip ? 2 : 1 }

    @ViewBuilder private var node: some View {
        if item.isVisit {
            VisitDot(selected: isSelected, size: 10)
        } else {
            // The ring and icon in the mode's colour, so trips read apart at a glance; the spine stays blue.
            ModeGlyph(mode: item.mode, size: 24, tint: isSelected ? item.mode.color : item.mode.color.opacity(0.8))
        }
    }
}

struct EmptyDayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            content
            if !model.demoLoading && !model.trackingEnabled && !model.isDemo {
                Button("Start recording") { model.setTracking(true) }
                    .font(Theme.sans(15, .semibold))
                    .foregroundStyle(Theme.canvas)
                    .padding(.horizontal, 18)
                    .frame(minHeight: Theme.minTap)
                    .background(Capsule().fill(Theme.accent))
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var content: some View {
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
                 : "Contour records where you go, on this phone only. Demo data is in Settings.")
                .font(Theme.sans(14))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
        }
    }
}
