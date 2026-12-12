import Foundation
import OSLog
import SwiftData

/// Adds Google Timeline exports to the timeline: the file Google Maps exports on a phone (Android or iPhone), or
/// Google Takeout's Records.json and Semantic Location History folder. Several files or a whole folder can be
/// picked at once. Parsing and trip detection run off the main thread (`GoogleTimelineParser`,
/// `GoogleTimelineConverter`); saving runs here in batches.
///
/// Contour's own recordings win: an imported item that overlaps anything already stored is skipped, so importing
/// the same export twice adds nothing.
@MainActor @Observable
final class TimelineImporter {
    enum Phase: Equatable {
        case idle
        case reading(Double)
        case sorting
        case saving(Double)
        case done(Summary)
        case failed(String)
    }

    struct Summary: Equatable {
        var visits = 0
        var trips = 0
        /// Items that overlapped something already in the timeline.
        var skipped = 0
        /// JSON files that were not Timeline data (Takeout also holds settings files).
        var otherFiles = 0
        var first: Date?
        var last: Date?
    }

    private(set) var phase: Phase = .idle
    @ObservationIgnored private let log = Logger(subsystem: "app.contour", category: "import")

    var isRunning: Bool {
        switch phase {
        case .reading, .sorting, .saving: return true
        default: return false
        }
    }

    func start(_ urls: [URL], model: AppModel) {
        guard !isRunning else { return }
        phase = .reading(0)
        Task { await run(urls, model: model) }
    }

    private func run(_ urls: [URL], model: AppModel) async {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        let files = Self.jsonFiles(in: urls)
        guard !files.isEmpty else {
            phase = .failed("No JSON files there. Pick Timeline.json, location-history.json, Records.json or the Semantic Location History folder.")
            return
        }

        let report: @Sendable (Double) -> Void = { fraction in
            Task { @MainActor [weak self] in
                guard let self, case .reading = self.phase else { return }
                self.phase = .reading(fraction)
            }
        }
        let (data, otherFiles) = await Task.detached(priority: .userInitiated) { () -> (GoogleTimelineData, Int) in
            var parts: [GoogleTimelineData] = []
            var other = 0
            for (i, url) in files.enumerated() {
                let share = 1 / Double(files.count)
                guard let bytes = try? Data(contentsOf: url, options: .alwaysMapped),
                      let part = try? GoogleTimelineParser.parse(bytes, progress: { report((Double(i) + $0) * share) })
                else { other += 1; continue }
                parts.append(part)
            }
            return (GoogleTimelineParser.merge(parts), other)
        }.value
        guard otherFiles < files.count else {
            phase = .failed("That isn't Google Timeline data. Export it again from Google Maps, or pick Records.json from Takeout.")
            return
        }

        phase = .sorting
        let timeZone = TimeZone.current
        let drafts = await Task.detached(priority: .userInitiated) {
            GoogleTimelineConverter.drafts(from: data, timeZone: timeZone)
        }.value
        log.info("import: \(files.count) files, \(drafts.count) items, \(data.warningCount) bad records")

        var summary = Summary(otherFiles: otherFiles)
        let added = await save(drafts, model: model, summary: &summary)
        phase = .done(summary)
        // Name the new visits in the background, newest first; known places were linked while saving.
        let unnamed = added.filter { $0.isVisit && $0.place == nil }.sorted { $0.startDate > $1.startDate }
        if !unnamed.isEmpty {
            Task { await model.nameVisits(unnamed, limit: 300) }
        }
    }

    /// Inserts the drafts that don't overlap stored items, saving every few hundred so memory stays flat.
    private func save(_ drafts: [ImportedDraft], model: AppModel, summary: inout Summary) async -> [TimelineItem] {
        let context = model.context
        let stored = (try? context.fetch(FetchDescriptor<TimelineItem>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let busy = stored.map { ($0.startDate, $0.endDate) }
        var places = context.allPlaces()
        var added: [TimelineItem] = []
        phase = .saving(0)
        for (n, imported) in drafts.enumerated() {
            let d = imported.draft
            if Self.overlaps(d.start, d.end, busy) {
                summary.skipped += 1
                continue
            }
            let item = TimelineItem(kind: d.kind, mode: d.mode, start: d.start, end: d.end, center: d.center,
                                    radius: d.radius)
            item.apply(d)
            item.isClosed = true
            item.importSource = "google"
            context.insert(item)
            let samples = d.samples.map(LocationSample.init)
            samples.forEach { context.insert($0) }
            item.samples = samples
            if item.isVisit {
                placeVisit(item, imported, learner: model.learner, places: &places)
                summary.visits += 1
            } else {
                summary.trips += 1
            }
            model.fog.reveal(d.samples)
            summary.first = min(summary.first ?? d.start, d.start)
            summary.last = max(summary.last ?? d.end, d.end)
            added.append(item)
            if n % 300 == 299 {
                try? context.save()
                phase = .saving(Double(n + 1) / Double(drafts.count))
                await Task.yield()
            }
        }
        try? context.save()
        model.fog.save()
        return added
    }

    /// Joins the known place the visit falls in; otherwise names a new place from Google's own name, or Home and
    /// Work from Google's labels. Other visits are named later by `AppModel.nameVisits`.
    private func placeVisit(_ item: TimelineItem, _ imported: ImportedDraft, learner: PlaceLearner,
                            places: inout [Place]) {
        if let match = PlaceClusterer.match(center: item.center, radius: item.radius, in: places.map(\.known)),
           let place = places.first(where: { $0.id == match.id }) {
            learner.link(item, to: place)
            return
        }
        guard let name = imported.name ?? Self.label(for: imported.semanticType) else { return }
        let place = learner.createPlace(for: item, name: name, category: nil, source: "google",
                                        locality: nil)
        places.append(place)
    }

    nonisolated static func label(for semanticType: String?) -> String? {
        guard let type = semanticType?.uppercased() else { return nil }
        if type.contains("HOME") { return "Home" }
        if type.contains("WORK") { return "Work" }
        return nil
    }

    /// True when [start, end) meets any of the sorted, mostly non-overlapping intervals.
    nonisolated static func overlaps(_ start: Date, _ end: Date, _ busy: [(Date, Date)]) -> Bool {
        var lo = 0, hi = busy.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if busy[mid].0 < end { lo = mid + 1 } else { hi = mid }
        }
        // busy[0..<lo] start before `end`; any of the last few may still run past `start`.
        var i = lo - 1
        while i >= 0 && i >= lo - 8 {
            if busy[i].1 > start { return true }
            i -= 1
        }
        return false
    }

    /// Picked JSON files, and every JSON file inside picked folders.
    nonisolated static func jsonFiles(in urls: [URL]) -> [URL] {
        var files: [URL] = []
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue {
                let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
                while let next = walk?.nextObject() as? URL {
                    if next.pathExtension.lowercased() == "json" { files.append(next) }
                }
            } else if url.pathExtension.lowercased() == "json" {
                files.append(url)
            }
        }
        return files.sorted { $0.path < $1.path }
    }
}
