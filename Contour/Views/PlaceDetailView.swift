import Charts
import SwiftData
import SwiftUI

/// The place screen (issue #8): photos taken there, notes and connected items, visit stats.
/// Presented by `MapTimelineView` when `ui.placeDetail` is set (`ui.showPlace(_:)`).
///
/// Visits are copied into plain values once per open (`PlaceStats`), and photos are gathered once per place
/// and cached on it (`PhotoMatcher.gatherPhotos`), so a busy place opens instantly after the first time.
struct PlaceDetailView: View {
    @Bindable var ui: TimelineUIState
    let place: Place
    @Environment(AppModel.self) private var model

    @State private var stats = PlaceStats.empty
    @State private var recent: [TimelineItem] = []
    @State private var trips: [TripLink] = []
    @State private var loaded = false
    @State private var photoIDs: [String] = []
    @State private var gatheringPhotos = false
    @State private var viewer: PhotoPick?
    @State private var noteText = ""
    @FocusState private var noteFocused: Bool
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                header
                actions
                statsSection
                photosSection
                noteSection
                if !place.aliases.isEmpty { aliasesSection }
                if !recent.isEmpty { visitsSection }
                if !trips.isEmpty { tripsSection }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.sheet)
        .preferredColorScheme(.dark)
        .task(id: place.id) {
            load()
            await gatherPhotos()
        }
        .onDisappear(perform: saveNote)
        .alert("Rename place", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") {
                if place.applyUserName(newName) { try? model.context.save() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every visit here, past and future, uses this name.")
        }
        .fullScreenCover(item: $viewer) { pick in
            PlacePhotoViewer(ids: photoIDs, start: pick.id)
        }
        .sensoryFeedback(.selection, trigger: viewer)
    }

    // MARK: Loading

    /// Copies the visits into values once; nothing here runs again while scrolling.
    private func load() {
        let visits = place.visits.filter(\.isVisit).sorted { $0.startDate > $1.startDate }
        let values = visits.map {
            PlaceVisit(start: $0.startDate, end: $0.endDate, steps: $0.steps, activeEnergy: $0.activeEnergy)
        }
        stats = PlaceStats.compute(values, now: Date(), calendar: .current)
        recent = Array(visits.prefix(10))
        trips = connectedTrips(around: Array(visits.prefix(5)))
        noteText = place.note ?? ""
        photoIDs = place.photoIDs
        loaded = true
    }

    /// The trips that arrived at, or left from, the most recent visits.
    private func connectedTrips(around visits: [TimelineItem]) -> [TripLink] {
        var links: [TripLink] = []
        var seen = Set<UUID>()
        for visit in visits {
            let n = model.context.neighbours(of: visit)
            if let next = n.next, next.isTrip, seen.insert(next.id).inserted {
                links.append(TripLink(item: next, arriving: false))
            }
            if let previous = n.previous, previous.isTrip, seen.insert(previous.id).inserted {
                links.append(TripLink(item: previous, arriving: true))
            }
        }
        return links.sorted { $0.item.startDate > $1.item.startDate }
    }

    private func gatherPhotos() async {
        gatheringPhotos = true
        let changed = await model.photos.gatherPhotos(for: place, searchLibrary: !model.isDemo)
        if changed { try? model.context.save() }
        withAnimation(Theme.spring) { photoIDs = place.photoIDs }
        gatheringPhotos = false
    }

    private func saveNote() {
        let clean = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String? = clean.isEmpty ? nil : clean
        guard value != place.note else { return }
        place.note = value
        try? model.context.save()
    }

    // MARK: Header

    private var visitTotal: Int { loaded && stats.visitCount > 0 ? stats.visitCount : place.visitCount }

    private var sinceLine: String {
        let n = visitTotal
        guard n > 0 else { return "No visits recorded here yet" }
        guard let first = stats.firstVisit ?? place.firstVisit else {
            return n == 1 ? "You have been here once" : "You have been here \(n) times"
        }
        let date = first.formatted(.dateTime.day().month(.abbreviated).year())
        return n == 1 ? "You have been here once, on \(date)" : "You have been here \(n) times since \(date)"
    }

    private var subtitle: String {
        [place.category.map(Self.readableCategory), place.locality]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// "MKPOICategoryCafe" → "Cafe"; plain categories ("park") get a capital.
    private static func readableCategory(_ raw: String) -> String {
        let trimmed = raw.hasPrefix("MKPOICategory") ? String(raw.dropFirst("MKPOICategory".count)) : raw
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: place.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.primary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Theme.surface))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(place.name)
                            .font(Theme.sans(26, .semibold))
                            .foregroundStyle(Theme.primary)
                            .lineLimit(2)
                        if place.isUserNamed {
                            Image(systemName: "checkmark.seal").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                        }
                    }
                    if !subtitle.isEmpty {
                        Text(subtitle).font(Theme.sans(13, .medium)).foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 8)
                Button { ui.placeDetail = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Theme.surface))
                        .frame(width: Theme.minTap, height: Theme.minTap)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("Close")
            }
            Text(sinceLine)
                .font(Theme.num(14))
                .foregroundStyle(Theme.primary.opacity(0.86))
                .contentTransition(.numericText())
                .animation(Theme.snap, value: visitTotal)
            if let here = model.lastFix {
                Text("\(Format.distance(Geo.distance(here, place.center))) from you")
                    .font(Theme.num(12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            HairlineAction(title: "Show on map", symbol: "map") {
                ui.placeDetail = nil
                ui.fly(to: place.center, span: 700)
            }
            HairlineAction(title: "Rename", symbol: "character.cursor.ibeam") {
                newName = place.name
                renaming = true
            }
        }
        .padding(.vertical, 4)
        .surfaceCard(cornerRadius: 16)
    }

    // MARK: Stats

    private var statEntries: [StatGrid.Entry] {
        typealias E = StatGrid.Entry
        var e: [E] = [
            E(label: "Visits", value: Double(stats.visitCount), format: Fmt.integer),
            E(label: "Time here", value: stats.totalDuration, format: Fmt.minutes),
            E(label: "Average stay", value: stats.averageDuration, format: Fmt.minutes),
            E(label: "Longest stay", value: stats.longestVisit?.duration, format: Fmt.minutes),
        ]
        if let steps = stats.steps { e.append(E(label: "Steps here", value: Double(steps), format: Fmt.integer)) }
        if let energy = stats.activeEnergy { e.append(E(label: "Energy here", value: energy, format: Fmt.kcal)) }
        return e
    }

    @ViewBuilder private var statsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            InstrumentLabel(text: "Visits")
            if loaded && stats.visitCount == 0 {
                Text("No visits are linked to this place yet. They appear here after the next one.")
                    .font(Theme.sans(13))
                    .foregroundStyle(Theme.secondary)
            } else {
                StatGrid(entries: statEntries)
                datesRow
                monthChart
            }
        }
    }

    private var datesRow: some View {
        HStack(alignment: .top, spacing: 0) {
            dateCell("First visit", stats.firstVisit)
            dateCell("Last visit", stats.lastVisit)
            VStack(alignment: .leading, spacing: 4) {
                InstrumentLabel(text: "Usually arrive")
                Text(stats.typicalArrivalHour.map { String(format: "%02d:00", $0) } ?? "—")
                    .font(Theme.num(14, .medium))
                    .foregroundStyle(stats.typicalArrivalHour == nil ? Theme.tertiary : Theme.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dateCell(_ label: String, _ date: Date?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(text: label)
            Text(date.map { $0.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits)) } ?? "—")
                .font(Theme.num(14, .medium))
                .foregroundStyle(date == nil ? Theme.tertiary : Theme.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var monthChart: some View {
        let top = max(1, stats.monthly.map(\.count).max() ?? 1)
        return VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel(text: "Visits per month")
            Chart(stats.monthly) { m in
                BarMark(x: .value("Month", m.month, unit: .month), y: .value("Visits", m.count))
                    .foregroundStyle(Color.white.opacity(m.count > 0 ? 0.78 : 0.0))
                    .cornerRadius(2)
            }
            .chartYScale(domain: 0...top)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, top]) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.hairline)
                    AxisValueLabel().font(Theme.num(11)).foregroundStyle(Theme.secondary)
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(format: Date.FormatStyle.dateTime.month(.narrow))
                        .font(Theme.num(11)).foregroundStyle(Theme.secondary)
                }
            }
            .frame(height: 96)
            .animation(Theme.spring, value: stats.monthly)
        }
        .padding(14)
        .surfaceCard(cornerRadius: 16)
    }

    // MARK: Photos

    @ViewBuilder private var photosSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                InstrumentLabel(text: "Photos taken here")
                if !photoIDs.isEmpty {
                    Text("\(photoIDs.count)")
                        .font(Theme.num(12, .semibold))
                        .foregroundStyle(Theme.tertiary)
                        .contentTransition(.numericText())
                        .animation(Theme.snap, value: photoIDs.count)
                }
                Spacer()
                if gatheringPhotos { ProgressView().controlSize(.mini).tint(Theme.tertiary) }
            }
            if !photoIDs.isEmpty {
                PlacePhotoGrid(ids: photoIDs) { viewer = PhotoPick(id: $0) }
            } else if gatheringPhotos {
                quietLine("Looking for photos taken here…")
            } else if !model.isDemo && !model.photosAuthorized {
                HStack(spacing: 12) {
                    quietLine("Photo access is off")
                    Spacer()
                    Button {
                        Task {
                            await model.requestPhotos()
                            await gatherPhotos()
                        }
                    } label: {
                        Text("Connect")
                            .font(Theme.sans(13, .semibold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(PressScale())
                }
            } else {
                quietLine("No photos taken here yet")
            }
        }
    }

    private func quietLine(_ text: String) -> some View {
        Text(text).font(Theme.sans(13)).foregroundStyle(Theme.secondary)
    }

    // MARK: Notes and connected items

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                InstrumentLabel(text: "Your note")
                Spacer()
                if noteFocused {
                    Button("Done") { noteFocused = false }
                        .font(Theme.sans(13, .semibold))
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(PressScale())
                }
            }
            TextField("What this place is to you", text: $noteText, axis: .vertical)
                .font(Theme.sans(15))
                .foregroundStyle(Theme.primary)
                .lineLimit(1...8)
                .focused($noteFocused)
                .padding(14)
                .surfaceCard(cornerRadius: 14)
        }
        .onChange(of: noteFocused) { _, focused in
            if !focused { saveNote() }
        }
    }

    private var aliasesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(text: "Also known as")
            Text(place.aliases.joined(separator: " · "))
                .font(Theme.sans(14))
                .foregroundStyle(Theme.secondary)
        }
    }

    private var visitsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(text: recent.count < visitTotal ? "Last \(recent.count) visits" : "Visits")
            LazyVStack(spacing: 0) {
                ForEach(recent) { visit in
                    Button { ui.showOnTimeline(visit) } label: { VisitLinkRow(visit: visit) }
                        .buttonStyle(PressScale())
                    if visit.id != recent.last?.id { Hairline() }
                }
            }
        }
    }

    private var tripsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(text: "Recent trips here")
            LazyVStack(spacing: 0) {
                ForEach(trips) { link in
                    Button { ui.showOnTimeline(link.item) } label: { TripLinkRow(link: link) }
                        .buttonStyle(PressScale())
                    if link.id != trips.last?.id { Hairline() }
                }
            }
        }
    }
}

/// A trip that arrived at (or left from) the place.
struct TripLink: Identifiable {
    let item: TimelineItem
    let arriving: Bool
    var id: UUID { item.id }
}

private struct VisitLinkRow: View {
    let visit: TimelineItem

    var body: some View {
        HStack(spacing: 12) {
            VisitDot(size: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(visit.startDate.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()))
                    .font(Theme.sans(14, .medium))
                    .foregroundStyle(Theme.primary)
                Text("\(Theme.clock(visit.startDate))–\(Theme.clock(visit.endDate))")
                    .font(Theme.num(12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
            Text(Format.duration(visit.duration))
                .font(Theme.num(13, .medium))
                .monospacedDigit()
                .foregroundStyle(Theme.secondary)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

private struct TripLinkRow: View {
    let link: TripLink

    var body: some View {
        HStack(spacing: 12) {
            ModeGlyph(mode: link.item.mode, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(link.item.title)
                    .font(Theme.sans(14, .medium))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                Text("\(link.arriving ? "Arrived" : "Left") \(link.item.startDate.formatted(.dateTime.day().month(.abbreviated))) · \(Theme.clock(link.item.startDate))")
                    .font(Theme.num(12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(Format.duration(link.item.duration))
                if link.item.distance > 0 { Text(Format.distance(link.item.distance)) }
            }
            .font(Theme.num(12, .medium))
            .monospacedDigit()
            .foregroundStyle(Theme.secondary)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.tertiary)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}
