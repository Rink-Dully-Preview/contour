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
    }
}

/// One day: its items feed both the map and the sheet.
struct DayScene: View {
    @Bindable var ui: TimelineUIState
    let ns: Namespace.ID
    @Query private var items: [TimelineItem]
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
                if let photo = ui.expandedPhotoID {
                    PhotoViewer(id: photo, ns: ns) {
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
        .onChange(of: ui.pendingExpandID) { _, _ in _ = expandPending() }
        .onChange(of: ui.showFog) { _, on in
            if model.launchScreen == nil { UserDefaults.standard.set(on, forKey: AppSettings.fogVisible) }
        }
        .onChange(of: items.isEmpty) { wasEmpty, isEmpty in
            // The day arrived after the first frame (demo days are written in the background): frame it.
            if wasEmpty && !isEmpty && ui.selectedID == nil { ui.frameDay(items) }
        }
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
                InstrumentButton(symbol: "cloud.fog", active: ui.showFog) {
                    withAnimation(Theme.snap) { ui.showFog.toggle() }
                }
                InstrumentButton(symbol: "view.3d", active: ui.is3D) {
                    ui.toggle3D(items: items, skiDay: isSkiDay)
                }
                InstrumentButton(symbol: "scope", active: false) {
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
            Circle()
                .fill(live.isTracking && live.powerState != .sleeping ? Color.white : Theme.tertiary)
                .frame(width: 5, height: 5)
            Text(title)
                .font(Theme.sans(11, .semibold))
                .foregroundStyle(Theme.primary)
                .lineLimit(1)
            if live.isTracking {
                Ticker(value: live.speed * 3.6, format: { String(format: "%.1f km/h", $0) },
                       font: Theme.num(10, .medium), color: Theme.secondary)
            } else if let detail {
                Text(detail)
                    .font(Theme.sans(11, .medium))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .glassCapsule()
        .animation(Theme.snap, value: isLoading)
    }

    private var title: String {
        if isDemo { return "Demo" }
        guard live.isTracking else { return "Not recording" }
        if let mode = live.mode { return mode.liveTitle }
        return live.placeName ?? "Stationary"
    }

    private var detail: String? {
        if isDemo { return isLoading ? "Building days…" : "Public landmarks" }
        return live.isTracking ? nil : "Paused"
    }
}

/// Date navigation, tabs and the live strip at the top of the sheet.
struct SheetHeader: View {
    @Bindable var ui: TimelineUIState
    @Environment(AppModel.self) private var model

    private var isToday: Bool { Calendar.current.isDateInToday(ui.day) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Button { shift(-1) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                Button { ui.showCalendar = true } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(Theme.sans(20, .semibold)).foregroundStyle(Theme.primary)
                        Text(subtitle).font(Theme.num(10, .medium)).foregroundStyle(Theme.tertiary)
                    }
                }
                .buttonStyle(.plain)
                Button { shift(1) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 30)
                        .opacity(isToday ? 0.25 : 1)
                }
                .buttonStyle(.plain)
                .disabled(isToday)
                Spacer(minLength: 8)
                if !isToday {
                    TodayPill {
                        withAnimation(Theme.spring) { ui.day = Calendar.current.startOfDay(for: Date()) }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
                Button { ui.showSettings = true } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Theme.surface))
                }
                .buttonStyle(PressScale())
            }
            .foregroundStyle(Theme.primary)
            PillTabs(selection: $ui.tab, tabs: SheetTab.allCases) { $0.title }
            if model.live.isTracking && isToday && ui.tab == .timeline {
                LiveStrip(live: model.live)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
        .animation(Theme.spring, value: isToday)
        .sensoryFeedback(.selection, trigger: ui.day)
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
