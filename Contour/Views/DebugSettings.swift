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

/// Settings → Debug: export the raw fixes of a day as JSON, replay a day or a trace file through the engine the
/// way the live recorder runs, and see why places went unnamed. Everything stays on the phone unless shared.
struct DebugSection: View {
    @Bindable var ui: TimelineUIState
    @Environment(AppModel.self) private var model
    @State private var shareURL: URL?
    @State private var pickTrace = false
    @State private var report: ReplayReport?
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        Section {
            Button("Export Raw Samples (JSON), this day") { export(days: 1) }
            Button("Export Raw Samples (JSON), last 7 days") { export(days: 7) }
            Button("Replay this day through the engine") { replayDay() }
                .disabled(working)
            Button("Replay a trace file…") { pickTrace = true }
                .disabled(working)
                .fileImporter(isPresented: $pickTrace, allowedContentTypes: [.json]) { result in
                    if case let .success(url) = result { replayFile(url) }
                }
            NavigationLink {
                NamingLogView()
            } label: {
                HStack {
                    Text("Naming log")
                    Spacer()
                    Text("\(model.namer.log.count)").font(Theme.num(12)).foregroundStyle(Theme.secondary)
                }
            }
            if working {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Replaying…").font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                }
            }
            if let problem {
                Text(problem).font(Theme.sans(13)).foregroundStyle(Color(hex: 0xF87171))
            }
        } header: {
            Text("Debug").font(Theme.sans(13, .semibold)).textCase(nil)
        } footer: {
            Text("Raw samples are the stored fixes with their exact coordinates, for replaying a bug through the engine (swift test --filter TraceReplay). Share them only with someone you trust. A replay re-runs visit and trip detection the way the live recorder does and lists ghost trips, split visits and long slow trips; it changes nothing.")
        }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let url = shareURL { ActivityView(items: [url]) }
        }
        .sheet(item: $report) { report in
            TraceReplaySheet(report: report)
                .presentationDetents([.large])
                .presentationBackground(Theme.sheet)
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
            .navigationTitle(report.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy") {
                        let findings = report.findings.map(\.description).joined(separator: "\n")
                        UIPasteboard.general.string = findings + (findings.isEmpty ? "" : "\n\n") + report.text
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
        List {
            if model.namer.log.isEmpty {
                Text("No naming problems since the app started.")
                    .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            }
            ForEach(model.namer.log) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.message).font(Theme.sans(13))
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                        .font(Theme.num(11)).foregroundStyle(Theme.tertiary)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .navigationTitle("Naming log")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings → Learned routes: the corrections route memory keeps, and a way to forget a wrong one.
struct LearnedRoutesSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false
    @Query(sort: \LearnedRoute.lastUsed, order: .reverse) private var routes: [LearnedRoute]

    var body: some View {
        Section {
            if routes.isEmpty {
                Text("Nothing learned yet.").font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            }
            ForEach(routes) { route in
                HStack(spacing: 12) {
                    Image(systemName: route.mode.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(route.mode.color)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(route.label ?? "\(route.mode.title), \(Format.distance(route.distance))")
                            .font(Theme.sans(14, .semibold))
                            .lineLimit(1)
                        Text("\(route.mode.title) · \(route.hitCount)× · \(route.lastUsed.formatted(date: .abbreviated, time: .omitted))")
                            .font(Theme.num(11))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
            }
            .onDelete { offsets in
                for i in offsets { model.routes.forget(routes[i]) }
            }
            if !routes.isEmpty {
                Button("Forget all learned routes", role: .destructive) { confirmForget = true }
                    .confirmationDialog("Forget all learned routes?", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("Forget all routes", role: .destructive) { model.routes.forgetAll() }
                    }
            }
        } header: {
            Text("Learned routes").font(Theme.sans(13, .semibold)).textCase(nil)
        } footer: {
            Text("When you fix a trip's mode, Contour remembers that route in both directions, on this phone only, and classifies it the same way next time. Swipe to forget one it learned wrongly; old ones fade on their own.")
        }
    }
}
