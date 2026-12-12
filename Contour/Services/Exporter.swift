import Foundation
import SwiftData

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
        let items = context.items(from: start, to: end)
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
        let places = context.allPlaces().filter { placeIDs.contains($0.id) }.map {
            ExportPlace(id: $0.id, name: $0.name, latitude: $0.latitude, longitude: $0.longitude, radius: $0.radius,
                        visitCount: $0.visitCount, isUserNamed: $0.isUserNamed)
        }
        return ExportDocument(generator: "Contour \(Bundle.main.shortVersion)", exportedAt: Date(), rangeStart: start,
                              rangeEnd: end, items: exportItems, places: places)
    }

    /// Writes `<base>.json` and `<base>.gpx` into a folder and returns their URLs.
    func write(from start: Date, to end: Date, into folder: URL, baseName: String) throws -> [URL] {
        let doc = document(from: start, to: end)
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

    static func baseName(_ start: Date, _ end: Date) -> String {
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

    /// Exports everything since the last export into the chosen folder (or the app's Documents) when it is due.
    @discardableResult
    func runScheduledExportIfDue(now: Date = Date(), force: Bool = false) -> [URL] {
        guard let interval = frequency.interval ?? (force ? 86_400 : nil) else { return [] }
        let last = lastExport ?? Calendar.current.startOfDay(for: now).addingTimeInterval(-interval)
        guard force || now.timeIntervalSince(last) >= interval else { return [] }
        let start = last, end = now
        var urls: [URL] = []
        if let folder = resolveFolder() {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            urls = (try? write(from: start, to: end, into: folder, baseName: Self.baseName(start, end))) ?? []
        } else if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            urls = (try? write(from: start, to: end, into: documents.appendingPathComponent("Exports"),
                               baseName: Self.baseName(start, end))) ?? []
        }
        if !urls.isEmpty { lastExport = now }
        return urls
    }
}

extension Bundle {
    var shortVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
}
