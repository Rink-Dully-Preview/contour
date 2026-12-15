import Foundation
import SwiftData
import UIKit

/// JSON and GPX export: on demand (share sheet or Files), and on a schedule into a folder the person picked
/// once (iCloud Drive or anywhere in Files), kept with a security-scoped bookmark. No server involved.
@MainActor
final class Exporter {
    enum Frequency: String, CaseIterable, Identifiable {
        case off, daily, weekly
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var interval: TimeInterval? {
            switch self {
            case .off: return nil
            case .daily: return 86_400
            case .weekly: return 7 * 86_400
            }
        }
    }

    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func document(from start: Date, to end: Date) -> ExportDocument {
        Self.document(items: context.items(from: start, to: end), places: context.allPlaces(), from: start, to: end)
    }

    nonisolated private static func document(items: [TimelineItem], places all: [Place],
                                             from start: Date, to end: Date) -> ExportDocument {
        let exportItems = items.map { item -> ExportItem in
            let samples = item.sortedSamples.map {
                ExportSample(t: $0.timestamp, lat: $0.latitude, lon: $0.longitude, alt: $0.altitude, spd: $0.speed,
                             acc: $0.horizontalAccuracy)
            }
            let hasHealth = item.steps != nil || item.heartRateAverage != nil || item.activeEnergy != nil
            return ExportItem(id: item.id, kind: item.kindRaw, mode: item.isTrip ? item.modeRaw : nil,
                              start: item.startDate, end: item.endDate, title: item.title,
                              placeName: item.place?.name, latitude: item.latitude, longitude: item.longitude,
                              radius: item.isVisit ? item.radius : nil, stats: item.stats,
                              health: hasHealth ? ExportHealth(steps: item.steps, heartRateAverage: item.heartRateAverage,
                                                               heartRateMax: item.heartRateMax,
                                                               activeEnergyKcal: item.activeEnergy,
                                                               flightsClimbed: item.flightsClimbed) : nil,
                              photoCount: item.photoIDs.count, samples: samples)
        }
        let placeIDs = Set(items.compactMap { $0.place?.id })
        let places = all.filter { placeIDs.contains($0.id) }.map {
            ExportPlace(id: $0.id, name: $0.name, latitude: $0.latitude, longitude: $0.longitude, radius: $0.radius,
                        visitCount: $0.visitCount, isUserNamed: $0.isUserNamed)
        }
        return ExportDocument(generator: "Contour \(Bundle.main.shortVersion)", exportedAt: Date(), rangeStart: start,
                              rangeEnd: end, items: exportItems, places: places)
    }

    /// Writes `<base>.json` and `<base>.gpx` into a folder and returns their URLs.
    func write(from start: Date, to end: Date, into folder: URL, baseName: String) throws -> [URL] {
        try Self.write(document(from: start, to: end), into: folder, baseName: baseName)
    }

    nonisolated private static func write(_ doc: ExportDocument, into folder: URL, baseName: String) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = folder.appendingPathComponent("\(baseName).json")
        let gpx = folder.appendingPathComponent("\(baseName).gpx")
        try JSONExport.encode(doc).write(to: json, options: .atomic)
        try Data(GPXWriter.gpx(for: doc.items).utf8).write(to: gpx, options: .atomic)
        return [json, gpx]
    }

    /// Files for the share sheet, in a temporary folder.
    func shareableFiles(from start: Date, to end: Date) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ContourExport", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        return try write(from: start, to: end, into: folder, baseName: Self.baseName(start, end))
    }

    nonisolated static func baseName(_ start: Date, _ end: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        let a = f.string(from: start), b = f.string(from: end.addingTimeInterval(-1))
        return a == b ? "Contour-\(a)" : "Contour-\(a)_to_\(b)"
    }

    // MARK: Scheduled export

    var frequency: Frequency {
        get { Frequency(rawValue: UserDefaults.standard.string(forKey: AppSettings.exportFrequency) ?? "") ?? .off }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: AppSettings.exportFrequency) }
    }

    var lastExport: Date? {
        get { UserDefaults.standard.object(forKey: AppSettings.lastExport) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: AppSettings.lastExport) }
    }

    func setFolder(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: AppSettings.exportBookmark)
    }

    func clearFolder() {
        UserDefaults.standard.removeObject(forKey: AppSettings.exportBookmark)
    }

    var folderName: String? { resolveFolder()?.lastPathComponent }

    private func resolveFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: AppSettings.exportBookmark) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        if stale { try? setFolder(url) }
        return url
    }

    private var exporting = false
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid

    private func endBackgroundTime() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    /// Use an independent context and only advance past completed rows after both files are durable.
    @discardableResult
    func runScheduledExportIfDue(now: Date = Date(), force: Bool = false) async -> [URL] {
        guard !exporting, let interval = frequency.interval ?? (force ? 86_400 : nil) else { return [] }
        let start = lastExport ?? Calendar.current.startOfDay(for: now).addingTimeInterval(-interval)
        guard force || now.timeIntervalSince(start) >= interval else { return [] }
        exporting = true
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Contour export") { [weak self] in
            Task { @MainActor in self?.endBackgroundTime() }
        }
        defer { endBackgroundTime(); exporting = false }
        let store = context.container
        do {
            try context.save()
            let folder: URL
            if UserDefaults.standard.data(forKey: AppSettings.exportBookmark) != nil {
                guard let selected = resolveFolder() else { throw CocoaError(.fileWriteNoPermission) }
                folder = selected
            } else {
                folder = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true).appendingPathComponent("Exports")
            }
            let (urls, through) = try await Task.detached(priority: .utility) { () throws -> ([URL], Date) in
                let worker = ModelContext(store)
                var open = FetchDescriptor<TimelineItem>(predicate: #Predicate { $0.isClosed == false },
                                                         sortBy: [SortDescriptor(\.startDate)])
                open.fetchLimit = 1
                let end = min(now, try worker.fetch(open).first?.startDate ?? now)
                guard end > start else { return ([], start) }
                let rows = try worker.fetch(FetchDescriptor<TimelineItem>(predicate: #Predicate {
                    $0.startDate >= start && $0.startDate < end && $0.isClosed == true
                }, sortBy: [SortDescriptor(\.startDate)]))
                let places = try worker.fetch(FetchDescriptor<Place>())
                let doc = Self.document(items: rows, places: places, from: start, to: end)
                let scoped = folder.startAccessingSecurityScopedResource()
                defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
                let name = Self.baseName(start, end) + "-\(Int(end.timeIntervalSince1970))"
                return (try Self.write(doc, into: folder, baseName: name), end)
            }.value
            if !urls.isEmpty { lastExport = through }
            UserDefaults.standard.removeObject(forKey: "ContourExportError")
            return urls
        } catch {
            UserDefaults.standard.set(error.localizedDescription, forKey: "ContourExportError")
            return []
        }
    }
}

extension Bundle {
    var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
}
