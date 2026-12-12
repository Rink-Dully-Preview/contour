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
    struct LocalityStat: Identifiable, Equatable {
        var name: String
        var exploredArea: Double
        var totalArea: Double?
        var isApproximate: Bool
        var id: String { name }
        var fraction: Double? { totalArea.map { $0 > 0 ? min(1, exploredArea / $0) : 0 } }
    }

    static let localityZoom = 16

    private(set) var cells = Set<UInt64>()
    /// Bumped whenever cells change, so the map redraws the fog.
    private(set) var version = 0
    private(set) var localities: [UInt64: String] = [:]
    private(set) var areaEstimates: [String: Double] = [:]
    private let directory: URL?
    @ObservationIgnored private var dirty = false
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
        let before = cells.count
        cells.formUnion(FogGrid.reveal(along: samples))
        if cells.count != before {
            version += 1
            dirty = true
        }
    }

    func reset() {
        cells = []
        localities = [:]
        version += 1
        dirty = true
        save()
    }

    /// Cleared rectangles inside a region, merged at a zoom that suits the region's size.
    func clearedRectangles(in bounds: GeoBounds) -> [GeoBounds] {
        let span = bounds.maxLongitude - bounds.minLongitude
        let zoom = FogGrid.renderZoom(forLongitudeSpan: span)
        let nw = FogGrid.tile(for: GeoPoint(bounds.maxLatitude, bounds.minLongitude))
        let se = FogGrid.tile(for: GeoPoint(bounds.minLatitude, bounds.maxLongitude))
        let visible = cells.filter { k in
            let c = FogGrid.coordinates(of: k)
            return c.x >= nw.x && c.x <= se.x && c.y >= nw.y && c.y <= se.y
        }
        return FogGrid.rectangles(for: FogGrid.aggregate(visible, toZoom: zoom), zoom: zoom)
    }

    // MARK: Districts

    func setLocality(_ name: String, forTileOf point: GeoPoint) {
        localities[FogGrid.key(for: point, zoom: Self.localityZoom)] = name
        dirty = true
    }

    func localityStats() -> [LocalityStat] {
        var explored: [String: Double] = [:]
        let shift = FogGrid.zoom - Self.localityZoom
        for k in cells {
            let c = FogGrid.coordinates(of: k)
            let parent = FogGrid.key(x: c.x >> shift, y: c.y >> shift)
            guard let name = localities[parent] else { continue }
            explored[name, default: 0] += FogGrid.area(x: c.x, y: c.y)
        }
        return explored.map { name, area in
            if let known = RegionAreaCatalog.area(for: name) {
                return LocalityStat(name: name, exploredArea: area, totalArea: known, isApproximate: false)
            }
            return LocalityStat(name: name, exploredArea: area, totalArea: areaEstimates[name], isApproximate: true)
        }
        .sorted { ($0.fraction ?? 0, $0.exploredArea) > ($1.fraction ?? 0, $1.exploredArea) }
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
        let unknown = parents.filter { localities[$0] == nil }.prefix(limit)
        let geocoder = CLGeocoder()
        for parent in unknown {
            let c = FogGrid.coordinates(of: parent)
            let center = FogGrid.bounds(x: c.x, y: c.y, zoom: Self.localityZoom).center
            let location = CLLocation(latitude: center.latitude, longitude: center.longitude)
            guard let mark = try? await geocoder.reverseGeocodeLocation(location).first else { continue }
            if let name = mark.locality ?? mark.subAdministrativeArea ?? mark.administrativeArea {
                localities[parent] = name
                dirty = true
                if RegionAreaCatalog.area(for: name) == nil && areaEstimates[name] == nil {
                    areaEstimates[name] = await estimateArea(of: name, region: mark.administrativeArea)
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
        var areas: [String: Double]
    }

    func load() {
        guard let url = cellsURL, let data = try? Data(contentsOf: url) else { return }
        var set = Set<UInt64>()
        set.reserveCapacity(data.count / 8)
        data.withUnsafeBytes { raw in
            let n = raw.count / 8
            for i in 0..<n { set.insert(raw.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)) }
        }
        cells = set
        if let lurl = localitiesURL, let ldata = try? Data(contentsOf: lurl),
           let file = try? JSONDecoder().decode(LocalityFile.self, from: ldata) {
            localities = Dictionary(uniqueKeysWithValues: file.tiles.compactMap { k, v in UInt64(k).map { ($0, v) } })
            areaEstimates = file.areas
        }
        version += 1
    }

    func save() {
        guard dirty, let dir = directory, let url = cellsURL, let lurl = localitiesURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var data = Data(capacity: cells.count * 8)
        for k in cells {
            var v = k
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let file = LocalityFile(tiles: Dictionary(uniqueKeysWithValues: localities.map { (String($0.key), $0.value) }),
                                areas: areaEstimates)
        if let encoded = try? JSONEncoder().encode(file) { try? encoded.write(to: lurl, options: .atomic) }
        dirty = false
    }
}
