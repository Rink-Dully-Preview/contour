import CoreLocation
import Foundation
import MapKit
import Observation

/// Every place you have ever been, as cleared cells on the fog grid, plus "% explored" per ward or city.
///
/// Cells are a derived index (they can be rebuilt from the samples), kept in a small binary file. Districts are found
/// by reverse-geocoding one point per ~500 m tile, slowly and only for tiles you have visited.
@MainActor
@Observable
final class FogStore {
    static let localityZoom = ExploreStats.localityZoom

    private(set) var cells = Set<UInt64>()
    /// Bumped whenever cells change, so the map redraws the fog.
    private(set) var version = 0
    private(set) var firstSeen: [UInt64: Date] = [:]
    private(set) var heatmap = HeatmapIndex()
    var selectedHeatmapCell: HeatmapCell?
    private(set) var localities: [UInt64: String] = [:]
    /// Estimated areas (m²) by district key (`DistrictKey`), for districts the offline catalog lacks.
    private(set) var areaEstimates: [String: Double] = [:]
    private(set) var regions: [UInt64: ExploreRegion] = [:]
    private let directory: URL?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var savePending = false
    @ObservationIgnored private var resolving = false

    init(persistent: Bool) {
        if persistent, let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            directory = support.appendingPathComponent("Contour", isDirectory: true)
        } else {
            directory = nil
        }
        load()
    }

    var exploredArea: Double { FogGrid.exploredArea(cells) }

    func reveal(_ samples: [GeoSample]) {
        reveal(firstSeen: FogGrid.firstSeen(along: samples))
    }

    func reveal(firstSeen incoming: [UInt64: Date]) {
        // Worked on copies and assigned once: each change to an observed property notifies the views (and can
        // copy the whole set), and a day of fixes clears thousands of cells.
        var newCells = cells, newDates = firstSeen
        var changed = false
        for (key, date) in incoming {
            if newCells.insert(key).inserted {
                newDates[key] = date
                changed = true
            } else if let first = newDates[key], date < first {
                newDates[key] = date
                changed = true
            }
        }
        guard changed else { return }
        cells = newCells
        firstSeen = newDates
        version += 1
        dirty = true
        if !savePending && directory != nil {
            savePending = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(120))
                self?.savePending = false
                self?.save()
            }
        }
    }

    func reset() {
        cells = []
        firstSeen = [:]
        localities = [:]
        areaEstimates = [:]
        regions = [:]
        heatmap = HeatmapIndex()
        selectedHeatmapCell = nil
        version += 1
        dirty = true
        save()
    }

    func setHeatmap(_ index: HeatmapIndex) {
        heatmap = index
    }

    func heatmapCells(in region: MKCoordinateRegion?) -> [HeatmapCell] {
        guard let region else { return [] }
        let latitudeRadius = region.span.latitudeDelta / 2
        let longitudeRadius = region.span.longitudeDelta / 2
        return heatmap.visible(in: GeoBounds(minLatitude: region.center.latitude - latitudeRadius,
                                             maxLatitude: region.center.latitude + latitudeRadius,
                                             minLongitude: region.center.longitude - longitudeRadius,
                                             maxLongitude: region.center.longitude + longitudeRadius))
    }

    func selectHeatmapCell(at point: GeoPoint, in region: MKCoordinateRegion?) -> Bool {
        let cells = heatmapCells(in: region)
        guard let zoom = cells.first?.zoom else { return false }
        let key = FogGrid.key(for: point, zoom: zoom)
        guard let cell = cells.first(where: { $0.key == key }) else { return false }
        selectedHeatmapCell = cell
        return true
    }

    // MARK: Districts

    func setLocality(_ name: String, forTileOf point: GeoPoint) {
        localities[FogGrid.key(for: point, zoom: Self.localityZoom)] = name
        version += 1
        dirty = true
    }

    /// Reverse-geocodes a few unknown tiles (Apple's geocoder is rate limited, so this goes slowly over time).
    func resolveLocalities(limit: Int = 12) async {
        guard !resolving else { return }
        resolving = true
        defer { resolving = false }
        let shift = FogGrid.zoom - Self.localityZoom
        var parents = Set<UInt64>()
        for k in cells {
            let c = FogGrid.coordinates(of: k)
            parents.insert(FogGrid.key(x: c.x >> shift, y: c.y >> shift))
        }
        // Unnamed tiles first, then tiles named before their prefecture was kept (EF-6): geocoding them again
        // tells Chiba's Chuo from Tokyo's.
        let unnamed = parents.filter { localities[$0] == nil }
        let unscoped = parents.filter { localities[$0] != nil && regions[$0] == nil }
        let unknown = Array((unnamed.sorted() + unscoped.sorted()).prefix(limit))
        guard !unknown.isEmpty else { return }
        let geocoder = CLGeocoder()
        for parent in unknown {
            let c = FogGrid.coordinates(of: parent)
            let center = FogGrid.bounds(x: c.x, y: c.y, zoom: Self.localityZoom).center
            let location = CLLocation(latitude: center.latitude, longitude: center.longitude)
            guard let mark = try? await geocoder.reverseGeocodeLocation(location).first else { continue }
            if let name = mark.locality ?? mark.subAdministrativeArea ?? mark.administrativeArea {
                let region = ExploreRegion(administrativeArea: mark.administrativeArea, countryCode: mark.isoCountryCode)
                localities[parent] = name
                regions[parent] = region
                dirty = true
                let key = DistrictKey.make(name: name, region: region)
                if DistrictKey.catalogArea(key) == nil && areaEstimates[key] == nil {
                    areaEstimates[key] = await estimateArea(of: name, region: mark.administrativeArea)
                }
            }
            try? await Task.sleep(nanoseconds: 1_300_000_000)
        }
        version += 1
        save()
    }

    /// Rough area from the search result's bounding region (an inscribed ellipse), shown with "≈".
    private func estimateArea(of name: String, region: String?) async -> Double? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = [name, region].compactMap { $0 }.joined(separator: ", ")
        request.resultTypes = .address
        guard let response = try? await MKLocalSearch(request: request).start() else { return nil }
        let r = response.boundingRegion
        let height = r.span.latitudeDelta * Geo.metersPerDegreeLatitude
        let width = r.span.longitudeDelta * Geo.metersPerDegreeLongitude(at: r.center.latitude)
        let area = Double.pi / 4 * width * height
        return area > 1_000_000 ? area : nil
    }

    // MARK: Persistence

    private var cellsURL: URL? { directory?.appendingPathComponent("fog.bin") }
    private var localitiesURL: URL? { directory?.appendingPathComponent("localities.json") }

    private struct LocalityFile: Codable {
        var tiles: [String: String]
        /// Version 2 keys areas by district key; version 1 (no version) by the name as geocoded.
        var areas: [String: Double]
        var regions: [UInt64: ExploreRegion]?
        var version: Int?
    }


    func load() {
        guard let url = cellsURL, let data = try? Data(contentsOf: url) else { return }
        guard let file = FogCellFile.decode(data) else { return }
        cells = file.cells
        firstSeen = file.firstSeen
        if let lurl = localitiesURL, let ldata = try? Data(contentsOf: lurl),
           let file = try? JSONDecoder().decode(LocalityFile.self, from: ldata) {
            localities = Dictionary(uniqueKeysWithValues: file.tiles.compactMap { k, v in UInt64(k).map { ($0, v) } })
            regions = file.regions ?? [:]
            if (file.version ?? 1) >= 2 {
                areaEstimates = file.areas
            } else {
                areaEstimates = DistrictKey.migrateEstimates(file.areas, localities: localities, regions: regions)
                dirty = true
            }
        }
        version += 1
    }

    func save() {
        guard dirty, let dir = directory, let url = cellsURL, let lurl = localitiesURL else { return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = LocalityFile(tiles: Dictionary(uniqueKeysWithValues: localities.map { (String($0.key), $0.value) }),
                                    areas: areaEstimates, regions: regions, version: 2)
            try JSONEncoder().encode(file).write(to: lurl, options: .atomic)
            let data = FogCellFile.encode(cells: cells, firstSeen: firstSeen)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            dirty = false
        } catch {
            // Keep dirty so the next lifecycle save retries.
        }
    }
}
