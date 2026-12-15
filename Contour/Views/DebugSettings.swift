import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// The result of replaying fixes through the current engine, next to what the app had stored for them.
struct ReplayReport: Identifiable {
    let id = UUID()
    let title: String
    let replayed: [SegmentDraft]
    let findings: [TraceReplay.Finding]
    let stored: [RawTrace.Item]
    let timeZone: TimeZone

    var text: String { TraceReplay.describe(replayed, timeZone: timeZone) }
}

/// Settings → Developer: export the raw fixes of a day as JSON (the owner sends these to reproduce a bug), replay a
/// day or a trace file through the engine the way the live recorder runs, and see why places went unnamed.
/// Everything stays on the phone unless shared.
struct DeveloperSettingsView: View {
    @Bindable var ui: TimelineUIState
    @Environment(AppModel.self) private var model
    @State private var shareURL: URL?
    @State private var pickTrace = false
    @State private var report: ReplayReport?
    @State private var working = false
    @State private var problem: String?

    /// "Sunday 13 December": the day the timeline shows.
    private var dayLabel: String { ui.day.formatted(.dateTime.weekday(.wide).day().month(.wide)) }

    var body: some View {
        SettingsScroll {
            rawSamples
            replay
            naming
        }
        .settingsPage("Developer", back: "Settings")
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let url = shareURL { ActivityView(items: [url]) }
        }
        .sheet(item: $report) { report in
            TraceReplaySheet(report: report)
                .presentationDetents([.large])
                .presentationBackground(Theme.sheet)
        }
    }

    private var rawSamples: some View {
        CardSection(title: "Raw samples",
                    footer: "Every stored fix with its exact coordinates, accuracy and speed, as one JSON file for replaying a bug through the engine (swift test --filter TraceReplay). Share it only with someone you trust.") {
            CardButtonRow(title: "Export \(dayLabel)", detail: "Raw samples of that day, JSON",
                          symbol: "square.and.arrow.up") { export(days: 1) }
            CardDivider(inset: 52)
            CardButtonRow(title: "Export 7 days to \(dayLabel)", detail: "Raw samples of the week ending that day, JSON",
                          symbol: "square.and.arrow.up.on.square") { export(days: 7) }
        }
    }

    private var replay: some View {
        CardSection(title: "Engine replay",
                    footer: "A replay re-runs visit and trip detection the way the live recorder does and lists ghost trips, split visits and long slow trips. It changes nothing.") {
            CardButtonRow(title: "Replay \(dayLabel)", detail: "From this phone's stored fixes",
                          symbol: "play") { replayDay() }
                .disabled(working)
            CardDivider(inset: 52)
            CardButtonRow(title: "Replay a trace file", detail: "A raw samples JSON from this or another phone",
                          symbol: "doc") { pickTrace = true }
                .disabled(working)
                .fileImporter(isPresented: $pickTrace, allowedContentTypes: [.json]) { result in
                    if case let .success(url) = result { replayFile(url) }
                }
            if working {
                CardDivider()
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.secondary)
                    Text("Replaying…").font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            if let problem { CardMessage(text: problem, isError: true) }
        }
    }

    private var naming: some View {
        CardSection(title: "Place naming") {
            NavigationLink(value: SettingsPage.namingLog) {
                CardRowLabel(title: "Naming log", detail: "Why visits went unnamed, newest first",
                             symbol: "text.magnifyingglass", chevron: true, value: "\(model.namer.log.count)")
            }
            .buttonStyle(CardRowStyle())
        }
    }

    private func range(days: Int) -> (Date, Date) {
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: ui.day)) ?? ui.day
        let start = calendar.date(byAdding: .day, value: -days, to: end) ?? end
        return (start, end)
    }

    private func export(days: Int) {
        let (start, end) = range(days: days)
        let trace = model.rawTrace(from: start, to: end)
        guard !trace.samples.isEmpty else {
            problem = "No recorded fixes in that range."
            return
        }
        do {
            let day = start.formatted(.iso8601.year().month().day())
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("contour-raw-\(day)-\(days)d.json")
            try RawTrace.encode(trace).write(to: url, options: .atomic)
            problem = nil
            shareURL = url
        } catch {
            problem = "Export failed: \(error.localizedDescription)"
        }
    }

    private func replayDay() {
        let (start, end) = range(days: 1)
        let trace = model.rawTrace(from: start, to: end)
        guard !trace.samples.isEmpty else {
            problem = "No recorded fixes on this day."
            return
        }
        run(trace, title: start.formatted(date: .abbreviated, time: .omitted))
    }

    private func replayFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let trace = try RawTrace.decode(Data(contentsOf: url))
            run(trace, title: url.lastPathComponent)
        } catch {
            problem = "Not a Contour trace: \(error.localizedDescription)"
        }
    }

    private func run(_ trace: RawTrace, title: String) {
        let context = model.classifierContext()
        let zone = trace.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        working = true
        problem = nil
        Task {
            let replayed = await Task.detached(priority: .userInitiated) {
                TraceReplay.simulateRecorder(trace.samples, context: context, every: 120)
            }.value
            working = false
            report = ReplayReport(title: title, replayed: replayed, findings: TraceReplay.diagnose(replayed),
                                  stored: trace.items, timeZone: zone)
        }
    }
}

/// What a replay produced, its findings, and what the app had stored.
struct TraceReplaySheet: View {
    let report: ReplayReport
    @Environment(\.dismiss) private var dismiss

    private func count(_ kind: SegmentDraft.Kind, _ drafts: [SegmentDraft]) -> Int {
        drafts.filter { $0.kind == kind }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        figure("Visits", count(.visit, report.replayed), stored: report.stored.filter { $0.kind == .visit }.count)
                        figure("Trips", count(.trip, report.replayed), stored: report.stored.filter { $0.kind == .trip }.count)
                        figure("Findings", report.findings.count, stored: nil)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Findings").font(Theme.sans(15, .semibold))
                        if report.findings.isEmpty {
                            Text("No ghost trips, split visits or long slow trips.")
                                .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                        } else {
                            ForEach(Array(report.findings.enumerated()), id: \.offset) { _, f in
                                Text(f.description).font(Theme.num(12)).foregroundStyle(Theme.primary)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Replayed timeline").font(Theme.sans(15, .semibold))
                        Text(report.text)
                            .font(Theme.num(11))
                            .foregroundStyle(Theme.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard()
                }
                .padding(18)
            }
            .background(Theme.sheet)
            .settingsPage(report.title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done").font(Theme.sans(16, .semibold)) }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        let findings = report.findings.map(\.description).joined(separator: "\n")
                        UIPasteboard.general.string = findings + (findings.isEmpty ? "" : "\n\n") + report.text
                    } label: {
                        Text("Copy").font(Theme.sans(16, .medium))
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func figure(_ label: String, _ value: Int, stored: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(value)").font(Theme.num(22, .semibold)).foregroundStyle(Theme.primary)
            Text(stored.map { "\(label) · stored \($0)" } ?? label)
                .font(Theme.sans(11, .medium)).foregroundStyle(Theme.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(cornerRadius: 14)
    }
}

/// Why visits went unnamed, newest first.
struct NamingLogView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingsScroll {
            CardSection {
                if model.namer.log.isEmpty {
                    CardMessage(text: "No naming problems since the app started.")
                }
                ForEach(Array(model.namer.log.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { CardDivider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.message).font(Theme.sans(14)).foregroundStyle(Theme.primary)
                        Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            .font(Theme.num(12)).foregroundStyle(Theme.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
        .settingsPage("Naming log", back: "Developer")
    }
}

/// Settings → Learned routes: the corrections route memory keeps, and a way to forget a wrong one.
struct LearnedRoutesView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false
    @Query(sort: \LearnedRoute.lastUsed, order: .reverse) private var routes: [LearnedRoute]

    var body: some View {
        SettingsScroll {
            CardSection(footer: "When you fix a trip's mode, Contour remembers that route in both directions, on this phone only, and classifies it the same way next time. Old ones fade on their own.") {
                if routes.isEmpty {
                    CardMessage(text: "Nothing learned yet.")
                }
                ForEach(Array(routes.enumerated()), id: \.element.id) { index, route in
                    if index > 0 { CardDivider(inset: 52) }
                    LearnedRouteRow(route: route) { model.routes.forget(route) }
                }
            }
            if !routes.isEmpty {
                CardSection {
                    CardButtonRow(title: "Forget all learned routes", symbol: "trash", role: .destructive) {
                        confirmForget = true
                    }
                }
                .confirmationDialog("Forget all learned routes?", isPresented: $confirmForget, titleVisibility: .visible) {
                    Button("Forget all", role: .destructive) { model.routes.forgetAll() }
                } message: {
                    Text("Trips on these routes go back to being classified from scratch.")
                }
            }
        }
        .settingsPage("Learned routes", back: "Settings")
    }
}

/// One learned route: its mode, what it is, how often it was used, and a menu to forget it.
private struct LearnedRouteRow: View {
    let route: LearnedRoute
    let onForget: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: route.mode.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(route.mode.color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(route.label ?? "\(route.mode.title), \(Format.distance(route.distance))")
                    .font(Theme.sans(15, .medium))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
                Text("\(route.mode.title) · used \(route.hitCount)× · \(route.lastUsed.formatted(date: .abbreviated, time: .omitted))")
                    .font(Theme.num(12))
                    .foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 8)
            Menu {
                Button("Forget this route", systemImage: "trash", role: .destructive, action: onForget)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: Theme.minTap, height: Theme.minTap)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More for this route")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
    }
}
