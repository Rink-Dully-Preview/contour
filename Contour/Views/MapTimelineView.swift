import MapKit
import SwiftData
import SwiftUI
import os

/// The whole app on one screen: a full-bleed dark 3D map behind a three-detent sheet.
struct MapTimelineView: View {
    @Environment(AppModel.self) private var model
    @State private var ui: TimelineUIState
    @Namespace private var ns

    init() {
        let model = AppModel.shared
        let ui = TimelineUIState(day: model.initialDay())
        // Screenshot runs start from the same state every time (a fog switch left on by one run must not leak).
        if model.launchScreen != nil {
            ui.showFog = false
            ui.logsCameras = true
        }
        _ui = State(initialValue: ui)
    }

    var body: some View {
        DayScene(day: ui.day, ui: ui, ns: ns)
            .sheet(isPresented: $ui.showSettings) {
                SettingsView(ui: ui)
                    .presentationDetents([.large])
                    .presentationBackground(Theme.sheet)
            }
            .sheet(isPresented: $ui.showCalendar) {
                CalendarSheet(ui: ui)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(Theme.sheet)
            }
            .sheet(item: $ui.placeDetail) { place in
                PlaceDetailView(ui: ui, place: place)
                    .presentationDetents([.large])
                    .presentationBackground(Theme.sheet)
            }
            // Every Red Hat font follows the reader's text size (and is rebuilt when it changes).
            .modifier(DynamicTypeRoot())
    }
}

/// One day: its items feed both the map and the sheet.
struct DayScene: View {
    @Bindable var ui: TimelineUIState
    let ns: Namespace.ID
    @Query private var items: [TimelineItem]
    @Query(sort: \Place.visitCount, order: .reverse) private var places: [Place]
    @Environment(AppModel.self) private var model
    @State private var didSetUp = false
    @Namespace private var mapScope

    init(day: Date, ui: TimelineUIState, ns: Namespace.ID) {
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        _items = Query(filter: #Predicate<TimelineItem> { $0.endDate > start && $0.startDate < end },
                       sort: \TimelineItem.startDate)
        self.ui = ui
        self.ns = ns
    }

    private var isSkiDay: Bool { items.filter { $0.mode == .skiing }.count >= 2 }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                ContourMapView(ui: ui, items: items, isSkiDay: isSkiDay, scope: mapScope)
                    .ignoresSafeArea()
                MapHUD(ui: ui, items: items, isSkiDay: isSkiDay, scope: mapScope)
                    .opacity(ui.detent == .full ? 0 : 1)
                    .animation(Theme.spring, value: ui.detent)
                ContourSheet(detent: $ui.detent) {
                    SheetHeader(ui: ui)
                } content: { isFull in
                    SheetBody(ui: ui, items: items, isSkiDay: isSkiDay, ns: ns, isFull: isFull)
                }
                if let change = ui.modeUndo {
                    // "Changed to Cycle · Undo" over the bottom of the screen (issue #4).
                    ModeUndoToast(change: change) { undo(change) }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .id(change.id)
                        .task(id: change.id) {
                            try? await Task.sleep(nanoseconds: 4_000_000_000)
                            guard !Task.isCancelled, ui.modeUndo?.id == change.id else { return }
                            withAnimation(Theme.spring) { ui.modeUndo = nil }
                        }
                        .zIndex(5)
                }
                if ui.expandedPhotoID != nil {
                    let item = items.first { $0.photoIDs.contains(ui.expandedPhotoID ?? "") }
                    PhotoViewer(ids: item?.photoIDs ?? [ui.expandedPhotoID ?? ""], current: $ui.expandedPhotoID,
                                caption: photoCaption(item), ns: ns) {
                        withAnimation(Theme.spring) { ui.expandedPhotoID = nil }
                    }
                    .zIndex(10)
                }
            }
            .onAppear {
                ui.screenSize = CGSize(width: geo.size.width,
                                       height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
                ui.topInset = geo.safeAreaInsets.top
                ui.bottomInset = geo.safeAreaInsets.bottom
            }
        }
        .background(Color.black)
        .mapScope(mapScope)
        .task { await setUp() }
        .onAppear { _ = expandPending() }
        .onChange(of: ui.day) { _, _ in
            // A mode change on another day can no longer be undone from here.
            if ui.modeUndo != nil { ui.modeUndo = nil }
            if expandPending() { return }
            // An item already opened on the new day (from the place screen) stays open.
            if let id = ui.expandedID, items.contains(where: { $0.id == id }) { return }
            ui.collapse()
            ui.selectedID = nil
            Task {
                try? await Task.sleep(nanoseconds: 150_000_000)
                if !expandPending() && ui.selectedID == nil { ui.frameDay(items) }
            }
        }
        .onChange(of: items.map(\.id)) { _, _ in _ = expandPending() }
        .onChange(of: ui.tab) { old, new in
            // The Places tab shows the places on the map; leaving it brings the day back.
            if new == .places {
                // The places around the busiest one: a ski trip far away must not zoom the map out to the country.
                guard let home = places.first?.center else { return }
                ui.framePlaces(places.prefix(40).map(\.center).filter { Geo.distance($0, home) < 30_000 })
            } else if old == .places {
                ui.frameDay(items)
            }
        }
        .onChange(of: ui.pendingExpandID) { _, _ in _ = expandPending() }
        .onChange(of: ui.showFog) { _, on in
            if model.launchScreen == nil { UserDefaults.standard.set(on, forKey: AppSettings.fogVisible) }
        }
        .onChange(of: items.isEmpty) { wasEmpty, isEmpty in
            // The day arrived after the first frame (demo days are written in the background): frame it.
            if wasEmpty && !isEmpty && ui.selectedID == nil { ui.frameDay(items) }
        }
    }

    /// "Yoyogi Park · 07:50", or "Demo photo · Yoyogi Park" for the bundled demo pictures.
    private func photoCaption(_ item: TimelineItem?) -> String {
        guard let item else { return "Photo" }
        if ui.expandedPhotoID?.hasPrefix("demo:") == true { return "Demo photo · \(item.title)" }
        return "\(item.title) · \(Theme.clock(item.startDate))"
    }

    /// Opens the item the place screen asked for (`ui.showOnTimeline`) once this day's items include it.
    @discardableResult
    private func expandPending() -> Bool {
        guard let id = ui.pendingExpandID, let item = items.first(where: { $0.id == id }) else { return false }
        ui.pendingExpandID = nil
        ui.expand(item, skiDay: isSkiDay)
        return true
    }

    /// Undo from the toast: finds the changed trip among the day's items and puts its mode back.
    private func undo(_ change: ModeChange) {
        if let item = items.first(where: { $0.id == change.itemID }) {
            model.editor.undo(change, on: item)
        }
        withAnimation(Theme.spring) { ui.modeUndo = nil }
    }

    /// First appearance: frame the day, then (for screenshot runs) open the requested screen.
    private func setUp() async {
        guard !didSetUp else { return }
        didSetUp = true
        try? await Task.sleep(nanoseconds: 400_000_000)
        ui.frameDay(items)
        guard let screen = model.launchScreen else { return }
        while model.demoLoading { try? await Task.sleep(nanoseconds: 200_000_000) }
        ui.frameDay(items)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        await open(screen)
        // Tell scripts/screenshots.sh the screen is ready (its animations have settled).
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        ui.logScreenState("screen \(screen)")
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("contour-screen-ready")
        try? Data(screen.utf8).write(to: marker)
        Logger(subsystem: "app.contour", category: "screens").notice("screen \(screen, privacy: .public) ready, route colour \(ui.routeColorAmount)")
        // The camera once more just before the screenshot (a correction may still have been on its way).
        try? await Task.sleep(nanoseconds: 2_800_000_000)
        ui.logScreenState("before shot \(screen)")
    }

    private func open(_ screen: String) async {
        switch screen {
        case "full":
            withAnimation(Theme.spring) { ui.detent = .full }
        case "trip":
            if let train = items.first(where: { $0.mode == .train }) ?? items.first(where: \.isTrip) {
                ui.expand(train, skiDay: isSkiDay)
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                let g = ui.geometry(for: train)
                ui.scrub(to: g.index(atDistance: g.length * 0.46), in: g)
            }
        case "ski":
            let runs = items.filter { $0.mode == .skiing }
            if let run = runs.dropFirst(2).first ?? runs.first {
                ui.expand(run, skiDay: true)
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                let g = ui.geometry(for: run)
                ui.scrub(to: g.index(atDistance: g.length * 0.55), in: g)
                let first = g.display.first, last = g.display.last, marker = ui.scrubCoordinate
                Logger(subsystem: "app.contour", category: "screens").notice(
                    "ski run \(g.display.count) points from \(first?.latitude ?? 0, format: .fixed(precision: 5)),\(first?.longitude ?? 0, format: .fixed(precision: 5)) to \(last?.latitude ?? 0, format: .fixed(precision: 5)),\(last?.longitude ?? 0, format: .fixed(precision: 5)); marker \(marker?.latitude ?? 0, format: .fixed(precision: 5)),\(marker?.longitude ?? 0, format: .fixed(precision: 5))")
            }
        case "skiday":
            withAnimation(Theme.spring) { ui.detent = .half }
        case "fog":
            ui.showFog = true
            withAnimation(Theme.spring) { ui.tab = .explore }
        case "insights":
            withAnimation(Theme.spring) {
                ui.tab = .insights
                ui.detent = .full
            }
        case "places":
            withAnimation(Theme.spring) { ui.tab = .places }
        case "close":
            // Zoomed in on the morning run: routes show their transport colours up close.
            if let run = items.first(where: { $0.mode == .running }) ?? items.first(where: \.isTrip) {
                let close = MapCamera(centerCoordinate: run.coordinate, distance: 1_800, heading: 0, pitch: 40)
                ui.flight = TimelineUIState.Flight(id: ui.flight.id + 1, target: close)
            }
        case "photo":
            if let visit = items.first(where: { !$0.photoIDs.isEmpty }) {
                ui.expand(visit, skiDay: false)
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                withAnimation(Theme.spring) { ui.expandedPhotoID = visit.photoIDs.first }
            }
        default:
            break
        }
    }
}

/// Top of the map: what is happening now, and the layer switches.
struct MapHUD: View {
    @Bindable var ui: TimelineUIState
    let items: [TimelineItem]
    let isSkiDay: Bool
    let scope: Namespace.ID
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                LiveChip(live: model.live, isDemo: model.isDemo, isLoading: model.demoLoading)
                MapScaleView(scope: scope)
            }
            .padding(.top, 8)
            Spacer()
            VStack(spacing: 10) {
                // The fog switch lives in Explore → Map layers, next to the explanation of what fog is.
                InstrumentButton(symbol: "view.3d", active: ui.is3D, label: "3D map") {
                    ui.toggle3D(items: items, skiDay: isSkiDay)
                }
                InstrumentButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Show the whole day") {
                    ui.clearSelection(items: items)
                }
                // Appears only while the map is turned away from north (ski runs face down the slope).
                MapCompass(scope: scope)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
    }
}

/// A small glass pill over the map: what is happening now (or that this is demo data), never a heavy box.
struct LiveChip: View {
    let live: LiveStatus
    let isDemo: Bool
    var isLoading = false

    var body: some View {
        HStack(spacing: 6) {
            if !isDemo {
                Circle()
                    .fill(live.isTracking && live.powerState != .sleeping ? Color.white : Theme.tertiary)
                    .frame(width: 5, height: 5)
            }
            Text(title)
                .font(Theme.sans(12, .semibold))
                .foregroundStyle(Theme.primary)
                .lineLimit(1)
            if live.isTracking {
                Ticker(value: live.speed * 3.6, format: { String(format: "%.1f km/h", $0) },
                       font: Theme.num(12, .medium), color: Theme.secondary)
            } else if let detail {
                Text(detail)
                    .font(Theme.sans(12, .medium))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .glassCapsule()
        .animation(Theme.snap, value: isLoading)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        if isDemo { return isLoading ? "Demo" : "Demo data" }
        guard live.isTracking else { return "Not recording" }
        if let mode = live.mode { return mode.liveTitle }
        return live.placeName ?? "Stationary"
    }

    private var detail: String? {
        if isDemo { return isLoading ? "Building days…" : nil }
        return live.isTracking ? nil : "Paused"
    }
}

/// The top of the sheet. On Timeline: the day (tap for the calendar), Today, the day arrows grouped at the trailing
/// edge so they never move, and settings. On the other tabs: the tab's own title and settings, since the day
/// controls nothing there. The tabs sit below, hidden while a visit or trip is open (its detail has its own back
/// link), and today's live strip under them.
struct SheetHeader: View {
    @Bindable var ui: TimelineUIState
    @Environment(AppModel.self) private var model

    private var isToday: Bool { Calendar.current.isDateInToday(ui.day) }
    private var showsDay: Bool { ui.tab == .timeline }
    private var showsTabs: Bool { ui.expandedID == nil || ui.tab != .timeline }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 4) {
                if showsDay { dayTitle } else { tabTitle }
                Spacer(minLength: 8)
                if showsDay { dayControls }
                RoundIconButton(symbol: "gearshape", label: "Settings") { ui.showSettings = true }
            }
            .frame(minHeight: 48)
            .foregroundStyle(Theme.primary)
            if showsTabs {
                PillTabs(selection: $ui.tab, tabs: SheetTab.allCases) { $0.title }
                    .transition(.opacity)
            }
            if model.live.isTracking && isToday && ui.tab == .timeline && ui.expandedID == nil {
                LiveStrip(live: model.live)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.bottom, 4)
        .animation(Theme.spring, value: isToday)
        .animation(Theme.spring, value: showsTabs)
        .sensoryFeedback(.selection, trigger: ui.day)
    }

    /// "Yesterday ⌄ / Sunday 13 December": a button that opens the calendar.
    private var dayTitle: some View {
        Button { ui.showCalendar = true } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(title).font(Theme.sans(22, .semibold)).foregroundStyle(Theme.primary)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.secondary)
                }
                Text(subtitle).font(Theme.num(13, .medium)).foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityHint("Opens the calendar")
        .accessibilityAddTraits(.isHeader)
    }

    private var tabTitle: some View {
        Text(ui.tab.title)
            .font(Theme.sans(22, .semibold))
            .foregroundStyle(Theme.primary)
            .accessibilityAddTraits(.isHeader)
    }

    /// Today (only away from today), then previous and next day side by side at a fixed place.
    private var dayControls: some View {
        HStack(spacing: 0) {
            if !isToday {
                TodayPill {
                    withAnimation(Theme.spring) { ui.day = Calendar.current.startOfDay(for: Date()) }
                }
                .padding(.trailing, 4)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            RoundIconButton(symbol: "chevron.left", label: "Previous day", style: .plain) { shift(-1) }
            RoundIconButton(symbol: "chevron.right", label: "Next day", style: .plain) { shift(1) }
                .disabled(isToday)
                .opacity(isToday ? 0.3 : 1)
        }
    }

    private var title: String {
        let cal = Calendar.current
        if cal.isDateInToday(ui.day) { return "Today" }
        if cal.isDateInYesterday(ui.day) { return "Yesterday" }
        return ui.day.formatted(.dateTime.weekday(.wide))
    }

    private var subtitle: String {
        // "Friday 11 December" in the phone's own date order; no weekday when the title already is one, and the
        // year only when it isn't this year.
        let cal = Calendar.current
        var style = Date.FormatStyle.dateTime.day().month(.wide)
        if cal.isDateInToday(ui.day) || cal.isDateInYesterday(ui.day) { style = style.weekday(.wide) }
        if !cal.isDate(ui.day, equalTo: Date(), toGranularity: .year) { style = style.year() }
        return ui.day.formatted(style)
    }

    private func shift(_ days: Int) {
        guard let next = Calendar.current.date(byAdding: .day, value: days, to: ui.day) else { return }
        withAnimation(Theme.spring) { ui.day = Calendar.current.startOfDay(for: next) }
    }
}

/// Today's live numbers under the tabs.
struct LiveStrip: View {
    let live: LiveStatus

    var body: some View {
        HStack(spacing: 10) {
            if let mode = live.mode {
                Image(systemName: mode.symbol).foregroundStyle(mode.color).font(.system(size: 12, weight: .semibold))
                Text(mode.liveTitle).font(Theme.sans(13, .semibold))
            } else {
                Circle().fill(Color.white).frame(width: 6, height: 6)
                Text(live.placeName ?? "Here").font(Theme.sans(13, .semibold)).lineLimit(1)
            }
            if let since = live.since {
                Text("since \(Theme.clock(since))").font(Theme.num(11)).foregroundStyle(Theme.tertiary)
            }
            Spacer()
            Ticker(value: live.speed * 3.6, format: { String(format: "%.1f km/h", $0) }, font: Theme.num(12, .medium))
            Ticker(value: live.todayDistance / 1_000, format: { String(format: "%.2f km", $0) },
                   font: Theme.num(12, .medium), color: Theme.secondary)
        }
        .foregroundStyle(Theme.primary)
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .surfaceCard(cornerRadius: 12)
    }
}

struct SheetBody: View {
    @Bindable var ui: TimelineUIState
    let items: [TimelineItem]
    let isSkiDay: Bool
    let ns: Namespace.ID
    let isFull: Bool

    var body: some View {
        Group {
            switch ui.tab {
            case .timeline:
                TimelineTab(ui: ui, items: items, isSkiDay: isSkiDay, ns: ns, isFull: isFull)
            case .places:
                PlacesView(ui: ui, isFull: isFull)
            case .insights:
                InsightsView(ui: ui, isFull: isFull)
            case .explore:
                ExploreView(ui: ui, isFull: isFull)
            }
        }
        .transition(.opacity)
        .animation(Theme.spring, value: ui.tab)
    }
}
