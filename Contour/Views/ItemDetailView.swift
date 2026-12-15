import SwiftData
import SwiftUI

/// An expanded visit or trip. Its title and card grow out of the timeline row (matched geometry).
struct ItemDetailView: View {
    @Bindable var ui: TimelineUIState
    let item: TimelineItem
    let items: [TimelineItem]
    let isSkiDay: Bool
    let ns: Namespace.ID
    let isFull: Bool
    @Environment(AppModel.self) private var model
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var editUndo: ItemEditUndo?
    @State private var confirmEdit = false
    @State private var mergeTarget: TimelineItem?

    private var geometry: RouteGeometry { ui.geometry(for: item) }
    private var index: Int? { items.firstIndex { $0.id == item.id } }
    private var previous: TimelineItem? { index.flatMap { $0 > 0 ? items[$0 - 1] : nil } }
    private var next: TimelineItem? { index.flatMap { $0 + 1 < items.count ? items[$0 + 1] : nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if item.isTrip {
                    // The same one-tap strip as the timeline row (issue #4); the full picker stays below.
                    ModeStrip(ui: ui, item: item)
                }
                tripNotes
                if item.isTrip && geometry.points.count > 2 {
                    ProfileChartView(ui: ui, geometry: geometry, mode: item.mode)
                }
                StatGrid(entries: statEntries)
                if !item.photoIDs.isEmpty {
                    PhotoStrip(ids: item.photoIDs, ui: ui, ns: ns)
                }
                if item.isVisit, let place = item.place {
                    placeButton(place)
                }
                actions
                if let undo = editUndo, undo.itemID == item.id {
                    Button("Undo edit") {
                        undo.undo(using: model.editor)
                        editUndo = nil
                    }
                    .task(id: undo.id) {
                        try? await Task.sleep(for: .seconds(8))
                        if !Task.isCancelled && editUndo?.id == undo.id { editUndo = nil }
                    }
                }
                footer
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .scrollDisabled(!isFull)
        .scrollIndicators(.hidden)
        .background {
            Rectangle().fill(Color.clear).matchedGeometryEffect(id: "card-\(item.id)", in: ns)
        }
        .alert(item.isVisit ? "Name this place" : "Rename trip", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { model.editor.rename(item, to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(item.isVisit ? "Future visits here will use this name automatically." : "")
        }
        .confirmationDialog("Delete this \(item.isVisit ? "visit" : "trip") and its location data?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                ui.collapse()
                ui.selectedID = nil
                model.editor.delete(item)
            }
        }
        .confirmationDialog(mergeTarget == nil ? "Convert this item?" : "Merge these two items?",
                            isPresented: $confirmEdit, titleVisibility: .visible) {
            Button(mergeTarget == nil ? "Convert" : "Merge", role: .destructive) { performEdit() }
        }
        .onChange(of: ui.modeUndo?.id) { _, id in if id != nil { editUndo = nil } }
        .task(id: item.id) {
            if item.healthFetchedAt == nil { await model.refreshHealth(for: item) }
        }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { ui.collapse() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        Text("Day").font(Theme.sans(13, .medium))
                    }
                    .foregroundStyle(Theme.secondary)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                Spacer()
                if item.isUserEdited {
                    Text("Edited").font(Theme.sans(11, .medium)).foregroundStyle(Theme.secondary)
                }
            }
            HStack(alignment: .center, spacing: 10) {
                if item.isTrip {
                    ModeGlyph(mode: item.mode, size: 28)
                } else {
                    VisitDot(selected: true, size: 10)
                }
                Text(item.title)
                    .font(Theme.sans(26, .semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(2)
                    .matchedGeometryEffect(id: "title-\(item.id)", in: ns, properties: .position)
            }
            if let failure = namingFailure {
                // Why this visit has no name yet (issue #3).
                Text("Not named yet · \(failure)")
                    .font(Theme.sans(12, .medium))
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Text("\(Theme.clock(item.startDate))–\(Theme.clock(item.endDate))")
                Text("·")
                Text(Format.duration(item.duration))
                if let place = item.place, item.isVisit, place.visitCount > 1 {
                    Text("·")
                    Text("visit \(place.visitCount)")
                }
            }
            .font(Theme.num(12))
            .monospacedDigit()
            .foregroundStyle(Theme.secondary)
            .contentTransition(.numericText())
        }
    }

    private var namingFailure: String? {
        guard item.isVisit, item.place == nil || item.place?.name.isEmpty == true,
              let failure = item.namingFailure, !failure.isEmpty else { return nil }
        return failure
    }

    /// The transit line (issue #9) and how much of the line is estimated across a silence (issue #5).
    private var lineName: String? {
        guard item.isTrip, item.mode.isTransit, let name = item.routeName, !name.isEmpty else { return nil }
        return name
    }

    private var showsEstimate: Bool { item.isTrip && item.estimatedDistance > 50 }

    @ViewBuilder private var tripNotes: some View {
        if lineName != nil || showsEstimate {
            VStack(alignment: .leading, spacing: 8) {
                if let line = lineName {
                    HStack(spacing: 10) {
                        InstrumentLabel(text: "Line")
                        Spacer(minLength: 8)
                        Text(line)
                            .font(Theme.sans(15, .semibold))
                            .foregroundStyle(item.mode.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                if showsEstimate {
                    HStack(spacing: 8) {
                        DashedRule(color: Theme.secondary)
                            .frame(width: 18, height: 2)
                        Text("Includes \(Format.distance(item.estimatedDistance)) estimated across a gap")
                            .font(Theme.num(12))
                            .foregroundStyle(Theme.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// Opens the place screen (issue #8).
    private func placeButton(_ place: Place) -> some View {
        Button { ui.showPlace(place) } label: {
            HStack(spacing: 12) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Place details").font(Theme.sans(15, .semibold)).foregroundStyle(Theme.primary)
                    Text(place.visitCount == 1 ? "1 visit" : "\(place.visitCount) visits")
                        .font(Theme.num(12))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .surfaceCard(cornerRadius: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }

    private var statEntries: [StatGrid.Entry] {
        typealias E = StatGrid.Entry
        var e: [E] = []
        if item.isTrip {
            if item.mode == .skiing {
                e.append(E(label: "Vertical", value: item.elevationLoss, format: Fmt.meters))
                e.append(E(label: "Top speed", value: item.maxSpeed, format: Fmt.kmh))
                e.append(E(label: "Distance", value: item.distance, format: distanceFormat))
            } else {
                e.append(E(label: "Distance", value: item.distance, format: distanceFormat))
                e.append(E(label: "Avg speed", value: item.averageSpeed, format: Fmt.kmh))
                e.append(E(label: "Max speed", value: item.maxSpeed, format: Fmt.kmh))
            }
            e.append(E(label: "Climb", value: item.elevationGain, format: Fmt.meters))
            e.append(E(label: "Descent", value: item.elevationLoss, format: Fmt.meters))
            e.append(E(label: "Top", value: item.maxAltitude, format: Fmt.meters))
        } else {
            e.append(E(label: "Stayed", value: item.duration, format: Fmt.minutes))
            e.append(E(label: "Visits here", value: Double(item.place?.visitCount ?? 1), format: Fmt.integer))
            e.append(E(label: "Altitude", value: item.maxAltitude, format: Fmt.meters))
        }
        e.append(E(label: "Steps", value: item.steps.map { Double($0) }, format: Fmt.integer))
        e.append(E(label: "Avg HR", value: item.heartRateAverage, format: Fmt.bpm))
        e.append(E(label: "Energy", value: item.activeEnergy, format: Fmt.kcal))
        if let flights = item.flightsClimbed {
            e.append(E(label: "Floors", value: Double(flights), format: Fmt.integer))
        }
        if let hrMax = item.heartRateMax {
            e.append(E(label: "Max HR", value: hrMax, format: Fmt.bpm))
        }
        return e
    }

    /// "≈" when part of the distance crosses a silence (issue #5).
    private var distanceFormat: (Double) -> String {
        if item.hasEstimatedSegments { return { meters in "≈ " + Fmt.km(meters) } }
        return Fmt.km
    }

    private func requestEdit(merging target: TimelineItem? = nil) {
        mergeTarget = target
        confirmEdit = true
    }

    private func performEdit() {
        guard item.isClosed, item.modelContext === model.context else { return }
        if let target = mergeTarget {
            guard target.modelContext === model.context, target.isClosed,
                  target === previous || target === next else { return }
        }
        ui.modeUndo = nil
        editUndo = ItemEditUndo(item: item, merging: mergeTarget) {
            if let target = mergeTarget {
                model.editor.merge(keep: item, absorb: target)
            } else {
                model.editor.convert(item, to: item.isVisit ? .trip : .visit)
            }
            return nil
        }
    }

    private var actions: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 0) {
                HairlineAction(title: "Rename", symbol: "character.cursor.ibeam") {
                    newName = item.isVisit ? (item.place?.name ?? "") : item.title
                    editUndo = nil
                    ui.modeUndo = nil
                    renaming = true
                }
                if item.isTrip {
                    Menu {
                        ForEach(TransportMode.editable) { mode in
                            Button {
                                let change = model.editor.setMode(item, mode)
                                withAnimation(Theme.spring) { ui.modeUndo = change }
                            } label: {
                                Label(mode.title, systemImage: mode.symbol)
                            }
                        }
                        Divider()
                        Button("It was a visit") { requestEdit() }.disabled(!item.isClosed)
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: item.mode.symbol).font(.system(size: 15))
                            Text("Mode").font(Theme.sans(11, .medium))
                        }
                        .foregroundStyle(Theme.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                } else {
                    HairlineAction(title: "Trip", symbol: "arrow.triangle.swap") {
                        requestEdit()
                    }
                    .disabled(!item.isClosed)
                }
                HairlineAction(title: "Split", symbol: "scissors") {
                    let date: Date
                    if let i = ui.scrubIndex, geometry.times.indices.contains(i) {
                        date = geometry.times[i]
                    } else {
                        date = item.startDate.addingTimeInterval(item.duration / 2)
                    }
                    guard date.timeIntervalSince(item.startDate) > 20, item.endDate.timeIntervalSince(date) > 20 else { return }
                    ui.modeUndo = nil
                    editUndo = ItemEditUndo(item: item) { model.editor.split(item, at: date) }
                    ui.scrub(to: nil, in: geometry)
                }
                .disabled(!item.isClosed)
                HairlineAction(title: "Merge ↑", symbol: "arrow.up.to.line") {
                    if let p = previous { requestEdit(merging: p) }
                }
                .disabled(!item.isClosed || previous?.isClosed != true)
                .opacity(previous == nil ? 0.35 : 1)
                HairlineAction(title: "Merge ↓", symbol: "arrow.down.to.line") {
                    if let n = next { requestEdit(merging: n) }
                }
                .disabled(!item.isClosed || next?.isClosed != true)
                .opacity(next == nil ? 0.35 : 1)
                HairlineAction(title: "Delete", symbol: "trash", role: .destructive) {
                    confirmDelete = true
                }
            }
            Hairline()
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Format.coordinate(item.center))
            if item.isVisit {
                Text("radius \(Int(item.radius)) m · \(item.samples.count) fixes")
            } else {
                Text("\(item.samples.count) fixes · confidence \(Int(item.confidence * 100))%")
            }
        }
        .font(Theme.num(10))
        .foregroundStyle(Theme.tertiary)
    }
}
