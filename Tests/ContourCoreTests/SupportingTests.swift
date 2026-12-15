import XCTest
@testable import ContourCore

final class FogGridTests: XCTestCase {
    func testTileRoundTrip() {
        let p = GeoPoint(35.6595, 139.7005)
        let t = FogGrid.tile(for: p)
        let b = FogGrid.bounds(x: t.x, y: t.y, zoom: FogGrid.zoom)
        XCTAssertTrue(b.contains(p))
        let k = FogGrid.key(x: t.x, y: t.y)
        XCTAssertEqual(FogGrid.coordinates(of: k).x, t.x)
        XCTAssertEqual(FogGrid.coordinates(of: k).y, t.y)
        // About 62 m across in Tokyo.
        XCTAssertEqual(b.widthMeters, 62, accuracy: 3)
    }

    func testRectanglesMergeRowsAndColumns() {
        var keys = Set<UInt64>()
        for x in 100...104 { for y in 200...202 { keys.insert(FogGrid.key(x: x, y: y)) } }
        keys.insert(FogGrid.key(x: 110, y: 200))
        let rects = FogGrid.rectangles(for: keys, zoom: 10)
        XCTAssertEqual(rects.count, 2)
    }

    func testRevealAlongWalk() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = (0..<100).map { i -> GeoSample in
            let p = Geo.destination(from: GeoPoint(35.6716, 139.6949), distance: Double(i) * 10, bearing: 90)
            return GeoSample(timestamp: t0.addingTimeInterval(Double(i) * 7), latitude: p.latitude,
                             longitude: p.longitude, horizontalAccuracy: 8)
        }
        let cells = FogGrid.reveal(along: samples)
        // ~1 km walked through ~62 m cells, with a ~35 m reveal radius: a band 2-3 cells wide.
        XCTAssertGreaterThan(cells.count, 25)
        XCTAssertLessThan(cells.count, 80)
        let area = FogGrid.exploredArea(cells)
        XCTAssertGreaterThan(area, 100_000)
    }

    func testFlightsRevealNothingBetweenFixes() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = GeoSample(timestamp: t0, latitude: 35.55, longitude: 139.78, horizontalAccuracy: 10)
        let b = GeoSample(timestamp: t0.addingTimeInterval(60), latitude: 35.60, longitude: 139.90, horizontalAccuracy: 10)
        XCTAssertLessThanOrEqual(FogGrid.reveal(along: [a, b]).count, 18)
    }

    func testAreaCatalogNormalizes() {
        XCTAssertEqual(RegionAreaCatalog.normalize("Shibuya City"), "shibuya")
        XCTAssertEqual(RegionAreaCatalog.normalize("渋谷区"), "shibuya")
        XCTAssertEqual(RegionAreaCatalog.area(for: "Shinjuku-ku") ?? 0, 18.22e6, accuracy: 1)
        XCTAssertNil(RegionAreaCatalog.area(for: "Atlantis"))
    }

    func testRenderZoom() {
        XCTAssertEqual(FogGrid.renderZoom(forLongitudeSpan: 0.02), 19)
        XCTAssertLessThan(FogGrid.renderZoom(forLongitudeSpan: 1), 15)
    }
}

final class ExportTests: XCTestCase {
    func sampleItems() -> [ExportItem] {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = (0..<5).map { ExportSample(t: t0.addingTimeInterval(Double($0)), lat: 35.66, lon: 139.70 + Double($0) * 0.0001,
                                                 alt: 40, spd: 1.3, acc: 5) }
        return [
            ExportItem(id: UUID(), kind: "visit", mode: nil, start: t0, end: t0, title: "Café & <Bar>",
                       placeName: nil, latitude: 35.66, longitude: 139.70, radius: 30, stats: ItemStats(),
                       health: nil, photoCount: 0, samples: []),
            ExportItem(id: UUID(), kind: "trip", mode: "walking", start: t0, end: t0.addingTimeInterval(5), title: nil,
                       placeName: nil, latitude: 35.66, longitude: 139.70, radius: nil, stats: ItemStats(),
                       health: ExportHealth(steps: 12), photoCount: 0, samples: samples),
        ]
    }

    func testGPXStructureAndEscaping() {
        let gpx = GPXWriter.gpx(for: sampleItems())
        XCTAssertTrue(gpx.hasPrefix("<?xml"))
        XCTAssertEqual(gpx.components(separatedBy: "<trkpt").count - 1, 5)
        XCTAssertEqual(gpx.components(separatedBy: "<wpt").count - 1, 1)
        XCTAssertTrue(gpx.contains("Café &amp; &lt;Bar&gt;"))
        XCTAssertTrue(gpx.contains("<type>walking</type>"))
    }

    func testJSONRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let doc = ExportDocument(generator: "Contour test", exportedAt: t0, rangeStart: t0, rangeEnd: t0,
                                 items: sampleItems(), places: [])
        let data = try JSONExport.encode(doc)
        let back = try JSONExport.decode(data)
        XCTAssertEqual(back, doc)
    }
}

final class InsightsTests: XCTestCase {
    func testMonthTotals() {
        let cal = TestSupport.tokyo
        let day = TestSupport.demoDay
        let items = [
            InsightItem(isVisit: true, mode: .unknown, start: day, end: day.addingTimeInterval(3_600), distance: 0,
                        placeKey: "a", placeName: "Yoyogi Park", placeFirstSeen: day),
            InsightItem(isVisit: false, mode: .train, start: day.addingTimeInterval(3_600),
                        end: day.addingTimeInterval(4_000), distance: 3_500, placeKey: nil, placeName: nil, placeFirstSeen: nil),
            InsightItem(isVisit: false, mode: .walking, start: day.addingTimeInterval(4_000),
                        end: day.addingTimeInterval(4_600), distance: 800, placeKey: nil, placeName: nil, placeFirstSeen: nil),
            InsightItem(isVisit: false, mode: .skiing, start: day.addingTimeInterval(9_000),
                        end: day.addingTimeInterval(9_200), distance: 1_400, placeKey: nil, placeName: nil,
                        placeFirstSeen: nil, verticalDrop: 275),
        ]
        let month = InsightsCalculator.month(containing: day, calendar: cal)
        let r = InsightsCalculator.compute(items, in: month, calendar: cal)
        XCTAssertEqual(r.totalDistance, 5_700, accuracy: 0.1)
        XCTAssertEqual(r.distanceByMode.first?.mode, .train)
        XCTAssertEqual(r.topPlaces.first?.name, "Yoyogi Park")
        XCTAssertEqual(r.newPlaces, 1)
        XCTAssertEqual(r.skiRuns, 1)
        XCTAssertEqual(r.skiVertical, 275)
        XCTAssertEqual(r.dailyDistance.count, 31)
        XCTAssertEqual(r.busiestDay?.distance ?? 0, 5_700, accuracy: 0.1)
    }

    func testFormat() {
        XCTAssertEqual(Format.distance(950), "950 m")
        XCTAssertEqual(Format.distance(12_345), "12.3 km")
        XCTAssertEqual(Format.duration(3_900), "1h 5m")
        XCTAssertEqual(Format.duration(300), "5 min")
        XCTAssertEqual(Format.duration(42), "42 s")
        XCTAssertEqual(Format.distance(250_400), "250.4 km")
        XCTAssertEqual(Format.distance(1_234_567), "1235 km")
        XCTAssertEqual(Format.count(87.4), "87")
        XCTAssertEqual(Format.count(.nan), Format.missing)
        XCTAssertEqual(Format.elevation(1_680.4), "1680 m")
        XCTAssertEqual(Format.speedKmh(10), "36.0 km/h")
    }

    /// Audit EF-1: a broken stored number (an imported 1e30 m, a NaN) shows as a dash and never traps.
    func testFormatSurvivesBrokenNumbers() {
        let broken: [Double] = [.nan, .infinity, -.infinity, 1e30, -1e30, .greatestFiniteMagnitude]
        for value in broken {
            XCTAssertFalse(Format.distance(value).isEmpty)
            XCTAssertFalse(Format.duration(value).isEmpty)
            XCTAssertFalse(Format.elevation(value).isEmpty)
            XCTAssertFalse(Format.speedKmh(value).isEmpty)
        }
        XCTAssertEqual(Format.distance(.nan), Format.missing)
        XCTAssertEqual(Format.distance(.infinity), Format.missing)
        XCTAssertEqual(Format.distance(1e30), Format.missing)
        XCTAssertEqual(Format.distance(-1e30), Format.missing)
        XCTAssertEqual(Format.duration(.nan), Format.missing)
        XCTAssertEqual(Format.duration(1e30), Format.missing)
        XCTAssertEqual(Format.duration(-.infinity), Format.missing)
        XCTAssertEqual(Format.elevation(.nan), Format.missing)
        XCTAssertEqual(Format.elevation(1e30), Format.missing)
        XCTAssertEqual(Format.speedKmh(.nan), Format.missing)
        XCTAssertEqual(Format.speedKmh(.infinity), Format.missing)
        // Large but real values still print, and negatives do not go below zero where that makes no sense.
        XCTAssertEqual(Format.distance(40_075_000), "40075 km")
        XCTAssertEqual(Format.duration(-5), "0 s")
        XCTAssertEqual(Format.speedKmh(-3), "0.0 km/h")
        XCTAssertEqual(Format.duration(1e9), "277777h 46m")
    }
}
