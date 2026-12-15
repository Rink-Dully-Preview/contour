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
        var warnings = 0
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
        guard !isRunning, !model.isDemo, model.storageError == nil else { return }
        let destination = model.container
        phase = .reading(0)
        Task { await run(urls, model: model, destination: destination) }
    }

    private func run(_ urls: [URL], model: AppModel, destination: ModelContainer) async {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        let files = await Task.detached { Self.jsonFiles(in: urls) }.value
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

        var summary = Summary(otherFiles: otherFiles, warnings: data.warningCount)
        var unnamed: [UUID] = []
        phase = .saving(0)
        do {
            try destination.mainContext.save()
            // Drafts are chronological. Each private context sees preceding committed batches.
            for offset in stride(from: 0, to: drafts.count, by: 300) {
                let end = min(offset + 300, drafts.count)
                let batch = drafts[offset..<end]
                let committed = try await Task.detached(priority: .utility) {
                    try Self.commit(batch, into: destination)
                }.value
                summary.visits += committed.summary.visits
                summary.trips += committed.summary.trips
                summary.skipped += committed.summary.skipped
                summary.warnings += committed.summary.warnings
                summary.first = summary.first ?? committed.summary.first
                summary.last = committed.summary.last ?? summary.last
                unnamed.append(contentsOf: committed.unnamed)
                model.fog.reveal(firstSeen: committed.cells)
                phase = .saving(Double(end) / Double(drafts.count))
            }
            model.fog.save()
            let ids = Array(unnamed.suffix(300))
            let descriptor = FetchDescriptor<TimelineItem>(predicate: #Predicate { ids.contains($0.id) },
                                                            sortBy: [SortDescriptor(\.startDate, order: .reverse)])
            let visits = ids.isEmpty ? [] : try destination.mainContext.fetch(descriptor)
            phase = .done(summary)
            if !visits.isEmpty { Task { await model.nameVisits(visits, limit: 300) } }
        } catch {
            model.fog.save()
            phase = .failed("Import stopped after saving \(summary.visits) visits and \(summary.trips) trips. \(error.localizedDescription)")
        }
    }

    private struct Batch {
        var summary = Summary()
        var unnamed: [UUID] = []
        var cells: [UInt64: Date] = [:]
    }

    /// A synchronous worker owns every model it touches. Only values leave after a successful save.
    nonisolated private static func commit(_ batch: ArraySlice<ImportedDraft>, into store: ModelContainer) throws -> Batch {
        var result = Batch()
        guard let first = batch.first, let last = batch.last else { return result }
        let context = ModelContext(store)
        context.autosaveEnabled = false
        let start = first.draft.start, end = last.draft.end
        let descriptor = FetchDescriptor<TimelineItem>(predicate: #Predicate {
            $0.endDate >= start && $0.startDate <= end
        })
        let busy = ImportCoverage(try context.fetch(descriptor).map { ($0.startDate, $0.endDate) })
        var places = try context.fetch(FetchDescriptor<Place>(sortBy: [SortDescriptor(\.visitCount, order: .reverse)]))
        var acceptedEnd = Date.distantPast
        for imported in batch {
            let d = imported.draft
            guard d.stats.distance.isFinite, (0...40_100_000).contains(d.stats.distance),
                  (0...400).contains(d.stats.averageSpeed), (0...400).contains(d.stats.maxSpeed) else {
                result.summary.warnings += 1
                continue
            }
            guard d.start >= acceptedEnd, !busy.overlaps(d.start, d.end) else {
                result.summary.skipped += 1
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
                if let match = PlaceClusterer.match(center: item.center, radius: item.radius, in: places.map(\.known)),
                   let place = places.first(where: { $0.id == match.id }) {
                    PlaceLearner.link(item, to: place)
                } else if let name = imported.name ?? label(for: imported.semanticType) {
                    let place = Place(name: PlaceNames.clean(name), center: item.center, radius: max(35, item.radius),
                                      source: "google")
                    context.insert(place)
                    places.append(place)
                    PlaceLearner.link(item, to: place)
                } else {
                    result.unnamed.append(item.id)
                }
                result.summary.visits += 1
            } else {
                result.summary.trips += 1
            }
            // Keep separate routes separate. Joining arrays would clear fog across gaps.
            for (key, date) in FogGrid.firstSeen(along: d.samples) {
                result.cells[key] = min(result.cells[key] ?? date, date)
            }
            result.summary.first = result.summary.first ?? d.start
            result.summary.last = d.end
            acceptedEnd = ImportCoverage.upper(d.start, d.end)
        }
        try context.save()
        return result
    }

    nonisolated static func label(for semanticType: String?) -> String? {
        guard let type = semanticType?.uppercased() else { return nil }
        if type.contains("HOME") { return "Home" }
        if type.contains("WORK") { return "Work" }
        return nil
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
