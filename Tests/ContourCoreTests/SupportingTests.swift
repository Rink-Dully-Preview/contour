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

final class PlaceClustererTests: XCTestCase {
    func testMatchesNearbyPlaceAndPrefersNamed() {
        let center = GeoPoint(35.6585, 139.7022)
        let named = KnownPlace(id: UUID(), center: Geo.destination(from: center, distance: 40, bearing: 0), radius: 50,
                               name: "Studio", isUserNamed: true, visitCount: 2)
        let other = KnownPlace(id: UUID(), center: Geo.destination(from: center, distance: 30, bearing: 180), radius: 50,
                               name: "Shop", isUserNamed: false, visitCount: 1)
        XCTAssertEqual(PlaceClusterer.match(center: center, radius: 30, in: [named, other])?.name, "Studio")
        let far = Geo.destination(from: center, distance: 500, bearing: 90)
        XCTAssertNil(PlaceClusterer.match(center: far, radius: 30, in: [named, other]))
    }

    func testLearningMovesCentreAndCountsVisits() {
        let p = KnownPlace(id: UUID(), center: GeoPoint(35.0, 139.0), radius: 40, name: "X", isUserNamed: true, visitCount: 1)
        let visit = Geo.destination(from: p.center, distance: 20, bearing: 90)
        let learned = PlaceClusterer.learn(p, visitCenter: visit, visitRadius: 30)
        XCTAssertEqual(learned.visitCount, 2)
        XCTAssertEqual(Geo.distance(learned.center, p.center), 10, accuracy: 0.5)
    }
}

final class PowerPolicyTests: XCTestCase {
    func testSleepsWhenStillAndWakesWhenMoving() {
        var policy = PowerPolicy()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let home = GeoPoint(35.6716, 139.6949)
        var states: [PowerState] = []
        for i in 0..<40 {
            let s = GeoSample(timestamp: t0.addingTimeInterval(Double(i) * 15), latitude: home.latitude,
                              longitude: home.longitude, horizontalAccuracy: 10, speed: 0, motion: .stationary,
                              motionConfidence: 0.9)
            if let st = policy.observe(s) { states.append(st) }
        }
        XCTAssertEqual(states, [.idle, .sleeping])
        let away = Geo.destination(from: home, distance: 150, bearing: 90)
        let moved = GeoSample(timestamp: t0.addingTimeInterval(700), latitude: away.latitude, longitude: away.longitude,
                              horizontalAccuracy: 10, speed: 1.4, motion: .walking, motionConfidence: 0.9)
        XCTAssertEqual(policy.observe(moved), .active)
    }

    func testPrecisionWhenFast() {
        var policy = PowerPolicy()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var last: PowerState?
        for i in 0..<40 {
            let p = Geo.destination(from: GeoPoint(35.0, 139.0), distance: Double(i) * 15, bearing: 0)
            last = policy.observe(GeoSample(timestamp: t0.addingTimeInterval(Double(i)), latitude: p.latitude,
                                            longitude: p.longitude, horizontalAccuracy: 5, speed: 15,
                                            motion: .automotive, motionConfidence: 0.9)) ?? last
        }
        XCTAssertEqual(policy.state, .precision)
        XCTAssertEqual(PowerPolicy.config(for: .sleeping, lowPower: false).standardUpdates, false)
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
    }
}
