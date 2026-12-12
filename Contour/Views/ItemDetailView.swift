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

    private var geometry: RouteGeometry { ui.geometry(for: item) }
    private var index: Int? { items.firstIndex { $0.id == item.id } }
    private var previous: TimelineItem? { index.flatMap { $0 > 0 ? items[$0 - 1] : nil } }
    private var next: TimelineItem? { index.flatMap { $0 + 1 < items.count ? items[$0 + 1] : nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if item.isTrip && geometry.points.count > 2 {
                    ProfileChartView(ui: ui, geometry: geometry, mode: item.mode)
                }
                StatGrid(entries: statEntries)
                if !item.photoIDs.isEmpty {
                    PhotoStrip(ids: item.photoIDs, ui: ui, ns: ns)
                }
                actions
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
                    Text("EDITED").font(Theme.mono(9, .medium)).foregroundStyle(Theme.tertiary)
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
            HStack(spacing: 8) {
                Text("\(Theme.clock(item.startDate))–\(Theme.clock(item.endDate))")
                Text("·")
                Text(Format.duration(item.duration))
                if let place = item.place, item.isVisit, place.visitCount > 1 {
                    Text("·")
                    Text("visit \(place.visitCount)")
                }
            }
            .font(Theme.mono(12))
            .monospacedDigit()
            .foregroundStyle(Theme.secondary)
        }
    }

    private var statEntries: [StatGrid.Entry] {
        typealias E = StatGrid.Entry
        var e: [E] = []
        if item.isTrip {
            if item.mode == .skiing {
                e.append(E(label: "Vertical", value: item.elevationLoss, format: Fmt.meters))
                e.append(E(label: "Top speed", value: item.maxSpeed, format: Fmt.kmh))
                e.append(E(label: "Distance", value: item.distance, format: Fmt.km))
            } else {
                e.append(E(label: "Distance", value: item.distance, format: Fmt.km))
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

    private var actions: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 0) {
                HairlineAction(title: "Rename", symbol: "character.cursor.ibeam") {
                    newName = item.isVisit ? (item.place?.name ?? "") : item.title
                    renaming = true
                }
                if item.isTrip {
                    Menu {
                        ForEach(TransportMode.editable) { mode in
                            Button {
                                model.editor.setMode(item, mode)
                            } label: {
                                Label(mode.title, systemImage: mode.symbol)
                            }
                        }
                        Divider()
                        Button("It was a visit") { model.editor.convert(item, to: .visit) }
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
                        model.editor.convert(item, to: .trip)
                    }
                }
                HairlineAction(title: "Split", symbol: "scissors") {
                    let date: Date
                    if let i = ui.scrubIndex, geometry.times.indices.contains(i) {
                        date = geometry.times[i]
                    } else {
                        date = item.startDate.addingTimeInterval(item.duration / 2)
                    }
                    model.editor.split(item, at: date)
                    ui.scrub(to: nil, in: geometry)
                }
                HairlineAction(title: "Merge ↑", symbol: "arrow.up.to.line") {
                    if let p = previous { model.editor.merge(keep: item, absorb: p) }
                }
                .disabled(previous == nil)
                .opacity(previous == nil ? 0.35 : 1)
                HairlineAction(title: "Merge ↓", symbol: "arrow.down.to.line") {
                    if let n = next { model.editor.merge(keep: item, absorb: n) }
                }
                .disabled(next == nil)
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
        .font(Theme.mono(10))
        .foregroundStyle(Theme.tertiary)
    }
}
