import CoreLocation
import CoreMotion
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The pages Settings pushes.
enum SettingsPage: Hashable {
    case developer, learnedRoutes, namingLog
}

/// Recording, permissions, place naming (with the optional Google key), import, export and demo data, as the app's
/// own dark cards. Anything that stops recording is listed first with the one action that fixes it; the developer
/// tools sit on their own page at the bottom.
struct SettingsView: View {
    @Bindable var ui: TimelineUIState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SettingsPage] = []
    @State private var googleKey = ""
    @State private var confirmRebuild = false
    @State private var rebuildMessage: String?
    @State private var rebuildFailed = false
    @State private var keyError: String?
    @State private var hasGoogleKey = KeychainStore.googlePlacesKey != nil
    @State private var shareURLs: [URL] = []
    @State private var showShare = false
    @State private var pickFolder = false
    @State private var frequency: Exporter.Frequency = .off
    @State private var folderName: String?
    @State private var message: String?
    @State private var messageIsError = false
    @AppStorage("ContourExportError") private var exportError = ""
    @State private var pickImport = false
    @Query private var routes: [LearnedRoute]

    var body: some View {
        NavigationStack(path: $path) {
            SettingsScroll {
                attention
                recording
                dataSources
                naming
                importing
                export
                timeline
                more
                demo
                Group {
                    about
                    developer
                }
            }
            .settingsPage("Settings")
            // The "settingsend" screenshot shows the export, timeline and developer rows.
            .defaultScrollAnchor(model.launchScreen == "settingsend" ? .bottom : .top)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: {
                        Text("Done").font(Theme.sans(16, .semibold)).foregroundStyle(Theme.accent)
                    }
                }
            }
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .developer: DeveloperSettingsView(ui: ui)
                case .learnedRoutes: LearnedRoutesView()
                case .namingLog: NamingLogView()
                }
            }
            .sheet(isPresented: $showShare) { ActivityView(items: shareURLs) }
            .fileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { result in
                if case let .success(url) = result { setFolder(url) }
            }
            .onAppear(perform: setUp)
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }

    private func setUp() {
        frequency = model.exporter.frequency
        folderName = model.exporter.folderName
        // The "developer" screenshot opens that page.
        if model.launchScreen == "developer" && path.isEmpty { path = [.developer] }
    }

    // MARK: Needs attention

    private var needsAttention: Bool {
        model.storageError != nil || model.authorization != .authorizedAlways
            || (model.reducedAccuracy && model.location.isAuthorized)
    }

    /// What stops or limits recording, each with the one action that fixes it.
    @ViewBuilder private var attention: some View {
        if needsAttention {
            CardSection(title: "Needs attention") {
                if model.storageError != nil {
                    CardStatusRow(symbol: "externaldrive.badge.exclamationmark", title: "Timeline storage unavailable",
                                  detail: "Recording and changes are paused until the store opens again.",
                                  actionTitle: "Retry") { model.retryStorage() }
                }
                locationStatus
                if model.reducedAccuracy && model.location.isAuthorized {
                    CardStatusRow(symbol: "location.slash", title: "Recording paused · Precise Location is off",
                                  detail: "Contour needs exact positions to draw routes and recognise places.",
                                  actionTitle: "Open iOS Settings", action: openSystemSettings)
                }
            }
        }
    }

    @ViewBuilder private var locationStatus: some View {
        switch model.authorization {
        case .denied, .restricted:
            CardStatusRow(symbol: "location.slash", title: "Location access is off",
                          detail: "Contour can't record where you go until location is allowed.",
                          actionTitle: "Open iOS Settings", action: openSystemSettings)
        case .notDetermined:
            CardStatusRow(symbol: "location", title: "Location not allowed yet",
                          detail: "Contour records your visits and trips with your location.",
                          actionTitle: "Allow location") { model.requestLocationAccess() }
        case .authorizedWhenInUse:
            CardStatusRow(symbol: "location", title: "Allow Always",
                          detail: "With location only while using the app, recording stops when iOS closes Contour.",
                          actionTitle: "Open iOS Settings", action: openSystemSettings)
        default:
            EmptyView()
        }
    }

    // MARK: Recording and sources

    private var recording: some View {
        CardSection(title: "Recording",
                    footer: "GPS works hard only while you move. When you stay put, Contour sleeps and lets iOS wake it with visit and significant-change events.") {
            CardToggleRow(title: "Record timeline",
                          detail: model.isDemo ? "Paused while demo data is on" : nil,
                          isOn: Binding(get: { model.trackingEnabled }, set: { model.setTracking($0) }))
                .disabled(model.isDemo)
            CardDivider()
            CardValueRow(title: "Recording now", value: model.live.isTracking ? model.live.powerState.title : "Off")
        }
    }

    private var dataSources: some View {
        CardSection(title: "Data sources",
                    footer: "Your timeline is stored on this iPhone. Apple Maps and Apple’s geocoder receive coordinates to name places. Exports go wherever you send them.") {
            CardValueRow(title: "Location", value: locationText, symbol: "location")
            CardDivider(inset: 52)
            CardValueRow(title: "Motion & fitness", value: motionText, symbol: "figure.walk")
            CardDivider(inset: 52)
            photosRow
            CardDivider(inset: 52)
            healthRow
        }
    }

    @ViewBuilder private var photosRow: some View {
        if model.photosAuthorized {
            CardValueRow(title: "Photos", value: "Connected", symbol: "photo.on.rectangle")
        } else {
            CardButtonRow(title: "Connect Photos", detail: "Shows the photos you took on each visit and trip",
                          symbol: "photo.on.rectangle") { Task { await model.requestPhotos() } }
        }
    }

    @ViewBuilder private var healthRow: some View {
        if model.healthConnected {
            CardValueRow(title: "Health", value: "Connected", symbol: "heart")
        } else {
            CardButtonRow(title: "Connect Health",
                          detail: HealthService.isAvailable ? "Adds steps, heart rate and energy to visits and trips"
                                                            : "Health isn't available on this device",
                          symbol: "heart") { Task { await model.requestHealth() } }
                .disabled(!HealthService.isAvailable)
        }
    }

    // MARK: Place names

    private func updateKey(_ key: String?) {
        do {
            try KeychainStore.setGooglePlacesKey(key)
            hasGoogleKey = key != nil
            keyError = nil
            googleKey = ""
        } catch {
            keyError = "Keychain update failed. \(error.localizedDescription)"
        }
    }

    private var trimmedKey: String { googleKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var naming: some View {
        CardSection(title: "Place names",
                    footer: "Adding a key sends stop coordinates to Google Places for naming. Your key is stored in the Keychain.") {
            if hasGoogleKey {
                CardValueRow(title: "Google Places key", value: "Saved on this iPhone")
                CardDivider()
                CardButtonRow(title: "Remove key", role: .destructive) { updateKey(nil) }
            } else {
                SecureField("", text: $googleKey,
                            prompt: Text("Google Places API key (optional)").foregroundStyle(Theme.tertiary))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(Theme.num(15))
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 50)
                CardDivider()
                CardButtonRow(title: "Save key") { updateKey(trimmedKey) }
                    .disabled(trimmedKey.isEmpty)
            }
            if let keyError { CardMessage(text: keyError, isError: true) }
        }
    }

    // MARK: Import

    private var importing: some View {
        CardSection(title: "Import", footer: importFooter) {
            CardButtonRow(title: "Import Google Timeline", detail: "Location history exported from Google Maps",
                          symbol: "square.and.arrow.down") { pickImport = true }
                .disabled(model.isDemo || model.importer.isRunning)
                // Its own view: two file importers on one view would cancel each other out.
                .fileImporter(isPresented: $pickImport, allowedContentTypes: [.json, .folder],
                              allowsMultipleSelection: true) { result in
                    if case let .success(urls) = result { model.importer.start(urls, model: model) }
                }
            importStatus
        }
    }

    private var importFooter: String {
        model.isDemo
            ? "Turn off demo data to import into your own timeline."
            : "In Google Maps on your phone, open Settings and choose Export Timeline data (under Personal content on iPhone, Location & privacy on Android), then pick the file here. Google Takeout's Records.json or its Semantic Location History folder work too. Anything that overlaps your own recordings is skipped."
    }

    @ViewBuilder private var importStatus: some View {
        switch model.importer.phase {
        case .idle:
            EmptyView()
        case let .reading(fraction):
            ImportProgressRow(title: "Reading the export", fraction: fraction)
        case .sorting:
            ImportProgressRow(title: "Working out visits and trips", fraction: nil)
        case let .saving(fraction):
            ImportProgressRow(title: "Adding to your timeline", fraction: fraction)
        case let .done(summary):
            CardDivider()
            CardMessage(text: Self.describe(summary))
        case let .failed(reason):
            CardDivider()
            CardMessage(text: reason, isError: true)
        }
    }

    static func describe(_ s: TimelineImporter.Summary) -> String {
        var text = s.visits + s.trips == 0
            ? "No new visits or trips"
            : "Added \(s.visits.formatted()) visits and \(s.trips.formatted()) trips"
        if let first = s.first, let last = s.last {
            text += ", \(first.formatted(date: .abbreviated, time: .omitted)) to \(last.formatted(date: .abbreviated, time: .omitted))"
        }
        text += "."
        if s.skipped > 0 { text += " Skipped \(s.skipped.formatted()) that overlap your own recordings." }
        if s.otherFiles > 0 { text += " Skipped \(s.otherFiles) unreadable or unrelated files." }
        if s.warnings > 0 { text += " Skipped \(s.warnings) invalid records or fields." }
        return text
    }

    // MARK: Export

    /// "Sunday 13 December": the day the timeline shows, which is what the day actions use.
    private var dayLabel: String { ui.day.formatted(.dateTime.weekday(.wide).day().month(.wide)) }

    private var monthStart: Date {
        Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: Date())) ?? Date()
    }

    private var export: some View {
        CardSection(title: "Export",
                    footer: "Shared files open the share sheet: save them to Files, AirDrop them or send them. Automatic exports run when Contour wakes in the background and write the same two files into the folder you pick.") {
            CardButtonRow(title: "Share \(dayLabel)", detail: "That day's visits, trips and routes as JSON and GPX",
                          symbol: "square.and.arrow.up") { share(from: ui.day, days: 1) }
            CardDivider(inset: 52)
            CardButtonRow(title: "Share the last 30 days", detail: "Since \(monthStart.formatted(.dateTime.day().month(.wide))), as JSON and GPX",
                          symbol: "square.and.arrow.up.on.square") { share(from: monthStart, days: 30) }
            CardDivider(inset: 52)
            frequencyMenu
            CardDivider(inset: 52)
            folderRows
            CardButtonRow(title: "Export now",
                          detail: model.isDemo ? "Turn off demo data to export your own timeline"
                                               : "Writes everything since the last export into the folder",
                          symbol: "arrow.down.doc") { exportNow() }
                .disabled(model.isDemo)
            exportMessages
        }
    }

    private var frequencyMenu: some View {
        Menu {
            Picker("Automatic export", selection: $frequency) {
                ForEach(Exporter.Frequency.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            CardRowLabel(title: "Automatic export", symbol: "clock.arrow.circlepath", value: frequency.title)
        }
        .buttonStyle(CardRowStyle())
        .onChange(of: frequency) { _, f in model.exporter.frequency = f }
    }

    @ViewBuilder private var folderRows: some View {
        CardButtonRow(title: folderName.map { "Folder: \($0)" } ?? "Choose a folder",
                      detail: folderName == nil ? "Automatic exports go to Contour's own folder in Files" : nil,
                      symbol: "folder") { pickFolder = true }
        CardDivider(inset: 52)
        if folderName != nil {
            CardButtonRow(title: "Use Contour's own folder", symbol: "folder.badge.minus") {
                model.exporter.clearFolder()
                folderName = nil
            }
            CardDivider(inset: 52)
        }
    }

    @ViewBuilder private var exportMessages: some View {
        if let last = model.exporter.lastExport {
            CardDivider()
            CardValueRow(title: "Last export", value: last.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
        }
        if !exportError.isEmpty { CardMessage(text: exportError, isError: true) }
        if let message { CardMessage(text: message, isError: messageIsError) }
    }

    private func setFolder(_ url: URL) {
        do {
            try model.exporter.setFolder(url)
            folderName = model.exporter.folderName
        } catch {
            show("Could not keep access to that folder.", error: true)
        }
    }

    private func exportNow() {
        Task {
            let urls = await model.exporter.runScheduledExportIfDue(force: true)
            show(urls.isEmpty ? "Nothing was written." : "Wrote \(urls.map(\.lastPathComponent).joined(separator: ", "))",
                 error: urls.isEmpty)
        }
    }

    private func show(_ text: String, error: Bool) {
        message = text
        messageIsError = error
    }

    // MARK: Timeline

    private func rebuildDay() {
        do {
            let rebuilt = try model.editor.rebuild(day: ui.day, context: model.classifierContext())
            rebuildMessage = rebuilt.isEmpty ? "No complete recordings to rebuild." : "Rebuilt \(rebuilt.count) items."
            rebuildFailed = false
            Task { await model.enrich(rebuilt) }
        } catch {
            rebuildMessage = "Could not rebuild the day. \(error.localizedDescription)"
            rebuildFailed = true
        }
    }

    private var timeline: some View {
        CardSection(title: "Timeline") {
            CardButtonRow(title: "Rebuild \(dayLabel)",
                          detail: model.isDemo ? "Turn off demo data to rebuild your own days"
                                               : "Works out the day's visits and trips again from the recorded points. Your edits are kept.",
                          symbol: "arrow.clockwise") { confirmRebuild = true }
                .disabled(model.isDemo || model.importer.isRunning)
                .confirmationDialog("Rebuild \(dayLabel)?", isPresented: $confirmRebuild, titleVisibility: .visible) {
                    Button("Rebuild", role: .destructive) { rebuildDay() }
                } message: {
                    Text("Unedited visits and trips are replaced by a fresh detection from their recorded points.")
                }
            if let rebuildMessage { CardMessage(text: rebuildMessage, isError: rebuildFailed) }
        }
    }

    private var more: some View {
        CardSection {
            NavigationLink(value: SettingsPage.learnedRoutes) {
                CardRowLabel(title: "Learned routes", detail: "Trips whose mode you corrected",
                             symbol: "point.topleft.down.to.point.bottomright.curvepath", chevron: true,
                             value: routes.isEmpty ? nil : "\(routes.count)")
            }
            .buttonStyle(CardRowStyle())
        }
    }

    // MARK: Demo, about, developer

    private var demo: some View {
        CardSection(title: "Demo",
                    footer: "Shows synthetic days around Shibuya, Shinjuku, Yoyogi Park, Roppongi and a ski day at Happo-one, in a separate in-memory store. Recording pauses until you turn off demo data or relaunch Contour.") {
            CardToggleRow(title: "Demo data", isOn: Binding(get: { model.isDemo }, set: { on in
                dismiss()
                model.setDemo(on)
            }))
            .disabled(model.importer.isRunning)
        }
    }

    private var about: some View {
        CardSection(title: "About") {
            CardValueRow(title: "Version", value: Bundle.main.shortVersion)
            CardDivider()
            CardValueRow(title: "Store",
                         value: model.storageError != nil ? "Unavailable" : model.isDemo ? "Demo, in memory" : "On this iPhone")
        }
    }

    private var developer: some View {
        CardSection {
            NavigationLink(value: SettingsPage.developer) {
                CardRowLabel(title: "Developer", detail: "Raw samples, engine replay and the naming log",
                             symbol: "wrench.and.screwdriver", chevron: true)
            }
            .buttonStyle(CardRowStyle())
        }
    }

    // MARK: Helpers

    private var locationText: String {
        switch model.authorization {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "While using"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        default: return "Not asked"
        }
    }

    private var motionText: String {
        guard MotionEngine.isActivityAvailable else { return "Unavailable" }
        switch MotionEngine.authorization {
        case .authorized: return "Allowed"
        case .denied: return "Off"
        case .restricted: return "Restricted"
        default: return "Asked when recording starts"
        }
    }

    private func share(from start: Date, days: Int) {
        let begin = Calendar.current.startOfDay(for: start)
        let end = Calendar.current.date(byAdding: .day, value: days, to: begin) ?? begin.addingTimeInterval(Double(days) * 86_400)
        do {
            shareURLs = try model.exporter.shareableFiles(from: begin, to: end)
            showShare = true
        } catch {
            show("Export failed. \(error.localizedDescription)", error: true)
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// A settings page's scrolling column of cards on the sheet colour.
struct SettingsScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) { content() }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(Theme.sheet)
    }
}

/// An import step with its progress bar, on the import card.
private struct ImportProgressRow: View {
    let title: String
    let fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            if let fraction {
                ProgressView(value: fraction).tint(Theme.accent)
            } else {
                ProgressView().tint(Theme.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

extension View {
    /// The navigation bar of a settings page: the sheet colour and the title in Red Hat Display. A pushed page gets
    /// its own "‹ Settings" back button in Red Hat (the system one would set its title in SF Pro).
    func settingsPage(_ title: String, back: String? = nil) -> some View {
        modifier(SettingsPageBar(title: title, back: back))
    }
}

private struct SettingsPageBar: ViewModifier {
    let title: String
    let back: String?
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(back != nil)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title).font(Theme.display(17, .semibold)).foregroundStyle(Theme.primary)
                }
                if let back {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold))
                                Text(back).font(Theme.sans(16, .medium))
                            }
                            .foregroundStyle(Theme.accent)
                        }
                        .accessibilityLabel("Back to \(back)")
                    }
                }
            }
            .toolbarBackground(Theme.sheet, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

/// The system share sheet (save to Files / iCloud Drive, AirDrop, …).
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
