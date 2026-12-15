import SwiftData
import SwiftUI

/// An expanded visit or trip. The sheet header carries the way back and the title (`SheetHeader`); this view leads
/// with a one-line summary, scrolls at every sheet height, and keeps engine diagnostics behind "Details".
struct ItemDetailView: View {
    @Bindable var ui: TimelineUIState
    let item: TimelineItem
    let items: [TimelineItem]
    let ns: Namespace.ID
    @Environment(AppModel.self) private var model
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var confirmEdit = false
    @State private var mergeTarget: TimelineItem?
    @State private var showsDetails = false
    @State private var shareURLs: [URL] = []
    @State private var exportProblem: String?

    private var geometry: RouteGeometry { ui.geometry(for: item) }
    private var index: Int? { items.firstIndex { $0.id == item.id } }
    private var previous: TimelineItem? { index.flatMap { $0 > 0 ? items[$0 - 1] : nil } }
    private var next: TimelineItem? { index.flatMap { $0 + 1 < items.count ? items[$0 + 1] : nil } }
    private var noun: String { item.isVisit ? "visit" : "trip" }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 18)
                .padding(.top, 2)
                .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background {
            Rectangle().fill(Color.clear).matchedGeometryEffect(id: "card-\(item.id)", in: ns)
        }
        .modifier(ItemDetailDialogs(item: item, renaming: $renaming, newName: $newName,
                                    confirmDelete: $confirmDelete, confirmEdit: $confirmEdit,
                                    mergeTarget: mergeTarget, onDelete: delete, onEdit: performEdit))
        .sheet(isPresented: Binding(get: { !shareURLs.isEmpty }, set: { if !$0 { shareURLs = [] } })) {
            ActivityView(items: shareURLs)
        }
        .task(id: item.id) {
            if item.healthFetchedAt == nil { await model.refreshHealth(for: item) }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            ItemSummary(item: item)
            if item.isTrip {
                // The same one-tap strip as the timeline row (issue #4).
                ModeStrip(ui: ui, item: item)
            }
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
            editSection
            detailsSection
        }
    }

    // MARK: Parts

    /// Opens the place screen (issue #8).
    private func placeButton(_ place: Place) -> some View {
        VStack(spacing: 0) {
            CardButtonRow(title: "Place details", detail: place.visitCount == 1 ? "1 visit" : "\(place.visitCount) visits",
                          symbol: "mappin.and.ellipse", chevron: true) { ui.showPlace(place) }
        }
        .surfaceCard(cornerRadius: 16)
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
        // Health figures only when Health has them: a row of dashes says nothing.
        if let steps = item.steps { e.append(E(label: "Steps", value: Double(steps), format: Fmt.integer)) }
        if let hr = item.heartRateAverage { e.append(E(label: "Avg heart rate", value: hr, format: Fmt.bpm)) }
        if let kcal = item.activeEnergy { e.append(E(label: "Energy", value: kcal, format: Fmt.kcal)) }
        if let flights = item.flightsClimbed { e.append(E(label: "Floors", value: Double(flights), format: Fmt.integer)) }
        if let hrMax = item.heartRateMax { e.append(E(label: "Max heart rate", value: hrMax, format: Fmt.bpm)) }
        return e
    }

    /// "≈" when part of the distance crosses a silence (issue #5).
    private var distanceFormat: (Double) -> String {
        if item.hasEstimatedSegments { return { meters in "≈ " + Fmt.km(meters) } }
        return Fmt.km
    }

    // MARK: Editing

    /// Where Split cuts: the scrub marker when there is one, otherwise the middle.
    private var splitDate: Date {
        if let i = ui.scrubIndex, geometry.times.indices.contains(i) { return geometry.times[i] }
        return item.startDate.addingTimeInterval(item.duration / 2)
    }

    private var canSplit: Bool {
        item.isClosed && splitDate.timeIntervalSince(item.startDate) > 20 && item.endDate.timeIntervalSince(splitDate) > 20
    }

    /// Rename, share, then the edits that change the timeline's shape, and Delete last on its own.
    private var editSection: some View {
        CardSection(title: "Edit", footer: item.isClosed ? nil : liveNote) {
            CardButtonRow(title: item.isVisit ? "Name this place" : "Rename trip", symbol: "character.cursor.ibeam") {
                newName = item.isVisit ? (item.place?.name ?? "") : item.title
                // A rename makes an earlier edit's undo invalid; don't offer one that would do nothing.
                ui.editUndo = nil
                renaming = true
            }
            CardDivider(inset: 52)
            CardButtonRow(title: "Share \(noun)", detail: "Route as GPX, details as JSON",
                          symbol: "square.and.arrow.up") { share() }
            CardDivider(inset: 52)
            structuralEdits
            CardDivider(inset: 52)
            CardButtonRow(title: "Delete \(noun)", symbol: "trash", role: .destructive) { confirmDelete = true }
            if let exportProblem {
                CardMessage(text: exportProblem, isError: true)
            }
        }
    }

    @ViewBuilder private var structuralEdits: some View {
        CardButtonRow(title: item.isVisit ? "Change to a trip" : "Change to a visit",
                      symbol: "arrow.triangle.swap") { requestEdit() }
            .disabled(!item.isClosed)
        CardDivider(inset: 52)
        CardButtonRow(title: "Split", detail: splitDetail, symbol: "scissors") { split() }
            .disabled(!canSplit)
        if let p = previous {
            CardDivider(inset: 52)
            CardButtonRow(title: "Merge with previous", detail: p.title, symbol: "arrow.up.to.line") {
                requestEdit(merging: p)
            }
            .disabled(!item.isClosed || !p.isClosed)
        }
        if let n = next {
            CardDivider(inset: 52)
            CardButtonRow(title: "Merge with next", detail: n.title, symbol: "arrow.down.to.line") {
                requestEdit(merging: n)
            }
            .disabled(!item.isClosed || !n.isClosed)
        }
    }

    private var splitDetail: String {
        ui.scrubIndex == nil
            ? "In the middle, at \(Theme.clock(splitDate)). Drag the profile to choose."
            : "At the marker, \(Theme.clock(splitDate))"
    }

    /// Why the shape edits are switched off while an item is still being recorded.
    private var liveNote: String {
        item.isVisit
            ? "Change, split and merge open once you leave this place."
            : "Change, split and merge open once this trip ends."
    }

    private func requestEdit(merging target: TimelineItem? = nil) {
        mergeTarget = target
        confirmEdit = true
    }

    private func split() {
        let date = splitDate
        guard canSplit else { return }
        let undo = ItemEditUndo(item: item) { model.editor.split(item, at: date) }
        offerUndo(undo, message: "Split at \(Theme.clock(date))", symbol: "scissors")
        ui.scrub(to: nil, in: geometry)
    }

    private func performEdit() {
        guard item.isClosed, item.modelContext === model.context else { return }
        if let target = mergeTarget {
            guard target.modelContext === model.context, target.isClosed,
                  target === previous || target === next else { return }
            let message = "Merged with \(target.title)"
            let undo = ItemEditUndo(item: item, merging: target) {
                model.editor.merge(keep: item, absorb: target)
                return nil
            }
            offerUndo(undo, message: message, symbol: "arrow.triangle.merge")
        } else {
            let message = item.isVisit ? "Changed to a trip" : "Changed to a visit"
            let undo = ItemEditUndo(item: item) {
                model.editor.convert(item, to: item.isVisit ? .trip : .visit)
                return nil
            }
            offerUndo(undo, message: message, symbol: "arrow.triangle.swap")
        }
    }

    private func offerUndo(_ undo: ItemEditUndo, message: String, symbol: String) {
        withAnimation(Theme.spring) {
            ui.modeUndo = nil
            ui.editUndo = EditUndoNotice(undo: undo, message: message, symbol: symbol)
        }
    }

    private func delete() {
        ui.collapse()
        ui.selectedID = nil
        ui.editUndo = nil
        model.editor.delete(item)
    }

    private func share() {
        do {
            exportProblem = nil
            shareURLs = try model.exporter.shareableFiles(from: item.startDate, to: item.endDate)
        } catch {
            exportProblem = "Could not export this \(noun). \(error.localizedDescription)"
        }
    }

    // MARK: Details

    /// The engine's own numbers, for checking a detection: collapsed by default.
    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(Theme.snap) { showsDetails.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Details").font(Theme.sans(13, .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(showsDetails ? 0 : -90))
                    Spacer()
                }
                .foregroundStyle(Theme.tertiary)
                .frame(minHeight: Theme.minTap)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsDetails ? "Shown" : "Hidden")
            if showsDetails {
                ItemDiagnostics(item: item)
                    .transition(.opacity)
            }
        }
    }
}

/// "09:43–09:50 · 6 min · 3.7 km · 32.7 km/h avg": the answer to "how long, how far, how fast" in one line, with
/// a note under it when part of the route is estimated or the item is still being recorded.
struct ItemSummary: View {
    let item: TimelineItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(line)
                .font(Theme.num(16, .medium))
                .foregroundStyle(Theme.primary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.numericText())
            if let note {
                HStack(spacing: 8) {
                    if showsEstimate {
                        DashedRule(color: Theme.secondary).frame(width: 18, height: 2)
                    }
                    Text(note).font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var line: String {
        let end = item.isClosed ? Theme.clock(item.endDate) : "now"
        var parts = ["\(Theme.clock(item.startDate))–\(end)", Format.duration(item.duration)]
        if item.isTrip {
            parts.append((item.hasEstimatedSegments ? "≈ " : "") + Format.distance(item.distance))
            if item.mode == .skiing {
                parts.append("\(Fmt.meters(item.elevationLoss)) down")
            } else if item.averageSpeed > 0 {
                parts.append("\(Format.speedKmh(item.averageSpeed)) avg")
            }
        } else if let count = item.place?.visitCount, count > 1 {
            parts.append("\(count) visits here")
        }
        return parts.joined(separator: " · ")
    }

    private var showsEstimate: Bool { item.isTrip && item.estimatedDistance > 50 }

    private var note: String? {
        if !item.isClosed { return item.isVisit ? "You're here now" : "Recording this trip now" }
        if showsEstimate { return "Includes \(Format.distance(item.estimatedDistance)) estimated across a gap" }
        return nil
    }
}

/// What the engine measured: coordinates, fixes, confidence, the modes it weighed and why a place has no name.
struct ItemDiagnostics: View {
    let item: TimelineItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label).font(Theme.sans(12, .medium)).foregroundStyle(Theme.tertiary)
                        .frame(width: 96, alignment: .leading)
                    Text(row.value).font(Theme.num(12)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.bottom, 8)
    }

    private struct Row: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    private var rows: [Row] {
        var out = [Row(label: "Centre", value: Format.coordinate(item.center)),
                   Row(label: "Fixes", value: "\(item.samples.count)")]
        if item.isVisit {
            out.append(Row(label: "Radius", value: "\(Int(item.radius)) m"))
        } else {
            out.append(Row(label: "Confidence", value: "\(Int((item.confidence * 100).rounded()))%"))
            let candidates = item.modeCandidates.map(\.title)
            if !candidates.isEmpty { out.append(Row(label: "Also weighed", value: candidates.joined(separator: ", "))) }
            if let line = item.routeName, !line.isEmpty {
                out.append(Row(label: "Line match", value: "\(line), \(Int((item.routeConfidence * 100).rounded()))%"))
            }
        }
        if item.isVisit, let failure = item.namingFailure, !failure.isEmpty {
            out.append(Row(label: "Naming", value: "\(failure) (\(item.namingAttempts) tries)"))
        }
        if item.isUserEdited { out.append(Row(label: "Edited", value: "Yes, kept on rebuild")) }
        return out
    }
}

/// Rename, delete and the merge or convert confirmation, kept out of the detail's body so it type-checks quickly.
private struct ItemDetailDialogs: ViewModifier {
    let item: TimelineItem
    @Binding var renaming: Bool
    @Binding var newName: String
    @Binding var confirmDelete: Bool
    @Binding var confirmEdit: Bool
    let mergeTarget: TimelineItem?
    let onDelete: () -> Void
    let onEdit: () -> Void
    @Environment(AppModel.self) private var model

    private var noun: String { item.isVisit ? "visit" : "trip" }

    private var editTitle: String {
        if let target = mergeTarget { return "Merge with \(target.title)?" }
        return item.isVisit ? "Change this visit to a trip?" : "Change this trip to a visit?"
    }

    private var editMessage: String {
        mergeTarget == nil
            ? "Its recorded points stay; only how they are read changes. You can undo this for a few seconds."
            : "The two become one, from the earlier start to the later end. You can undo this for a few seconds."
    }

    func body(content: Content) -> some View {
        content
            .alert(item.isVisit ? "Name this place" : "Rename trip", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Save") { model.editor.rename(item, to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(item.isVisit ? "Future visits here will use this name automatically." : "")
            }
            .confirmationDialog("Delete this \(noun) and its location data?", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Delete \(noun)", role: .destructive, action: onDelete)
            } message: {
                Text("This can't be undone.")
            }
            .confirmationDialog(editTitle, isPresented: $confirmEdit, titleVisibility: .visible) {
                Button(mergeTarget == nil ? "Change" : "Merge", action: onEdit)
            } message: {
                Text(editMessage)
            }
    }
}
