import CoreLocation
import CoreMotion
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Recording, permissions, place naming (with the optional Google key), export and demo data.
struct SettingsView: View {
    @Bindable var ui: TimelineUIState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var googleKey = ""
    @State private var confirmRebuild = false
    @State private var rebuildMessage: String?
    @State private var keyError: String?
    @State private var hasGoogleKey = KeychainStore.googlePlacesKey != nil
    @State private var shareURLs: [URL] = []
    @State private var showShare = false
    @State private var pickFolder = false
    @State private var frequency: Exporter.Frequency = .off
    @State private var folderName: String?
    @State private var message: String?
    @AppStorage("ContourExportError") private var exportError = ""
    @State private var pickImport = false

    var body: some View {
        NavigationStack {
            Form {
                recording
                permissions
                naming
                importing
                export
                timeline
                LearnedRoutesSection()
                DebugSection(ui: ui)
                demo
                about
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showShare) { ActivityView(items: shareURLs) }
            .fileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { result in
                if case let .success(url) = result {
                    do {
                        try model.exporter.setFolder(url)
                        folderName = model.exporter.folderName
                    } catch {
                        message = "Could not keep access to that folder."
                    }
                }
            }
            .onAppear {
                frequency = model.exporter.frequency
                folderName = model.exporter.folderName
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }

    // MARK: Sections

    private var recording: some View {
        Section {
            Toggle("Record timeline", isOn: Binding(get: { model.trackingEnabled }, set: { model.setTracking($0) }))
                .disabled(model.isDemo)
            row("Power engine", model.live.isTracking ? model.live.powerState.title : "Off")
        } header: {
            label("Recording")
        } footer: {
            Text("GPS works hard only while you move. When you stay put, Contour sleeps and lets iOS wake it with visit and significant-change events.")
        }
    }

    private var permissions: some View {
        Section {
            HStack {
                Text("Location")
                Spacer()
                Text(locationText).font(Theme.num(12)).foregroundStyle(Theme.secondary)
                if model.authorization != .authorizedAlways {
                    Button(model.authorization == .denied ? "Settings" : "Allow") {
                        if model.authorization == .denied || model.authorization == .restricted {
                            openSystemSettings()
                        } else {
                            model.requestLocationAccess()
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
            if model.reducedAccuracy && model.location.isAuthorized {
                Button("Recording paused · Enable Precise Location") { openSystemSettings() }
            }
            if model.authorization == .authorizedWhenInUse {
                Button("Allow Always in Settings to resume after iOS closes Contour") { openSystemSettings() }
            }
            row("Motion & fitness", motionText)
            HStack {
                Text("Photos")
                Spacer()
                if model.photosAuthorized {
                    Text("Connected").font(Theme.num(12)).foregroundStyle(Theme.secondary)
                } else {
                    Button("Connect") { Task { await model.requestPhotos() } }.buttonStyle(.bordered)
                }
            }
            HStack {
                Text("Health")
                Spacer()
                if model.healthConnected {
                    Text("Connected").font(Theme.num(12)).foregroundStyle(Theme.secondary)
                } else {
                    Button("Connect") { Task { await model.requestHealth() } }
                        .buttonStyle(.bordered)
                        .disabled(!HealthService.isAvailable)
                }
            }
        } header: {
            label("Data sources")
        } footer: {
            Text("Your timeline is stored on this iPhone. Apple Maps and Apple’s geocoder receive coordinates to name places. Exports go wherever you send them.")
        }
    }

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

    private var naming: some View {
        Section {
            if hasGoogleKey {
                HStack {
                    Text("Google Places key")
                    Spacer()
                    Text("Saved on this iPhone").font(Theme.num(11)).foregroundStyle(Theme.secondary)
                }
                Button("Remove key", role: .destructive) {
                    updateKey(nil)
                }
            } else {
                SecureField("Google Places API key (optional)", text: $googleKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(Theme.num(13))
                Button("Save key") {
                    let trimmed = googleKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    updateKey(trimmed)
                }
                .disabled(googleKey.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let keyError { Text(keyError).foregroundStyle(.red) }
        } header: {
            label("Place names")
        } footer: {
            Text("Adding a key sends stop coordinates to Google Places for naming. Your key is stored in the Keychain.")
        }
    }

    private var export: some View {
        Section {
            Button("Export this day (JSON + GPX)") { share(from: ui.day, days: 1) }
            Button("Export last 30 days") {
                share(from: Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: Date())) ?? Date(), days: 30)
            }
            Picker("Automatic export", selection: $frequency) {
                ForEach(Exporter.Frequency.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: frequency) { _, f in model.exporter.frequency = f }
            Button(folderName.map { "Folder: \($0)" } ?? "Choose folder (iCloud Drive…)") { pickFolder = true }
            if folderName != nil {
                Button("Use app Documents instead", role: .destructive) {
                    model.exporter.clearFolder()
                    folderName = nil
                }
            }
            Button("Export now") {
                Task {
                    let urls = await model.exporter.runScheduledExportIfDue(force: true)
                    message = urls.isEmpty ? "Nothing was written." : "Wrote \(urls.map(\.lastPathComponent).joined(separator: ", "))"
                }
            }
            .disabled(model.isDemo)
            if !exportError.isEmpty { Text(exportError).foregroundStyle(.red) }
            if let last = model.exporter.lastExport {
                row("Last export", last.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
            }
            if let message {
                Text(message).font(Theme.num(11)).foregroundStyle(Theme.secondary)
            }
        } header: {
            label("Export")
        } footer: {
            Text("Scheduled exports run when Contour wakes in the background. Pick a folder in iCloud Drive to keep a copy there.")
        }
    }

    private func rebuildDay() {
        do {
            let rebuilt = try model.editor.rebuild(day: ui.day, context: model.classifierContext())
            rebuildMessage = rebuilt.isEmpty ? "No complete recordings to rebuild." : "Rebuilt \(rebuilt.count) items."
            Task { await model.enrich(rebuilt) }
        } catch {
            rebuildMessage = "Could not rebuild the day. \(error.localizedDescription)"
        }
    }

    private var timeline: some View {
        Section {
            Button("Rebuild this day") { confirmRebuild = true }
                .disabled(model.isDemo || model.importer.isRunning)
                .confirmationDialog("Replace this day’s unedited recordings from their fixes?",
                                    isPresented: $confirmRebuild, titleVisibility: .visible) {
                    Button("Rebuild this day", role: .destructive) { rebuildDay() }
                }
            if let rebuildMessage { Text(rebuildMessage).font(Theme.num(11)).foregroundStyle(Theme.secondary) }
        } header: {
            label("Timeline")
        } footer: {
            Text("Re-runs visit and trip detection for the selected day from its recorded fixes. Items you edited are kept.")
        }
    }

    private var importing: some View {
        Section {
            Button {
                pickImport = true
            } label: {
                Label("Import Google Timeline", systemImage: "square.and.arrow.down")
            }
            .disabled(model.isDemo || model.importer.isRunning)
            // Its own view: two file importers on one view would cancel each other out.
            .fileImporter(isPresented: $pickImport, allowedContentTypes: [.json, .folder],
                          allowsMultipleSelection: true) { result in
                if case let .success(urls) = result { model.importer.start(urls, model: model) }
            }
            importStatus
        } header: {
            label("Import")
        } footer: {
            Text(model.isDemo
                 ? "Turn off demo data to import into your own timeline."
                 : "In Google Maps on your phone, open Settings and choose Export Timeline data (under Personal content on iPhone, Location & privacy on Android), then pick the file here. Google Takeout's Records.json or its Semantic Location History folder work too. Anything that overlaps your own recordings is skipped.")
        }
    }

    @ViewBuilder private var importStatus: some View {
        switch model.importer.phase {
        case .idle:
            EmptyView()
        case let .reading(fraction):
            ProgressView(value: fraction) { Text("Reading the export").font(Theme.sans(13)) }
        case .sorting:
            ProgressView { Text("Working out visits and trips").font(Theme.sans(13)) }
        case let .saving(fraction):
            ProgressView(value: fraction) { Text("Adding to your timeline").font(Theme.sans(13)) }
        case let .done(summary):
            Text(Self.describe(summary)).font(Theme.sans(13)).foregroundStyle(Theme.secondary)
        case let .failed(reason):
            Text(reason).font(Theme.sans(13)).foregroundStyle(Color(hex: 0xF87171))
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

    private var demo: some View {
        Section {
            Toggle("Demo data", isOn: Binding(get: { model.isDemo }, set: { on in
                dismiss()
                model.setDemo(on)
            }))
            .disabled(model.importer.isRunning)
        } header: {
            label("Demo")
        } footer: {
            Text("Shows synthetic days around Shibuya, Shinjuku, Yoyogi Park, Roppongi and a ski day at Happo-one, in a separate in-memory store. Recording pauses until you turn off demo data or relaunch Contour.")
        }
    }

    private var about: some View {
        Section {
            row("Version", Bundle.main.shortVersion)
            row("Store", model.storageError != nil ? "Unavailable" : model.isDemo ? "Demo (memory)" : "On device")
        } header: {
            label("About")
        }
    }

    // MARK: Helpers

    private func label(_ text: String) -> some View {
        Text(text).font(Theme.sans(13, .semibold)).textCase(nil)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).font(Theme.num(12)).foregroundStyle(Theme.secondary)
        }
    }

    private var locationText: String {
        switch model.authorization {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "While using"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        default: return "Not asked"
        }
    }

    private var motionText: String {
        guard MotionEngine.isActivityAvailable else { return "Unavailable" }
        switch MotionEngine.authorization {
        case .authorized: return "Allowed"
        case .denied: return "Denied"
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
            message = "Export failed: \(error.localizedDescription)"
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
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
