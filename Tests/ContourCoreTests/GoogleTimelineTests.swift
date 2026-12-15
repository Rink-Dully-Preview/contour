import Foundation
import XCTest
@testable import ContourCore

final class GoogleTimelineTests: XCTestCase {
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let shibuya = GeoPoint(35.6581, 139.7017)
    private let shinjuku = GeoPoint(35.6909, 139.7003)
    private let base = Date(timeIntervalSince1970: 1_735_689_600)

    func testOneFixKeepsSemanticRoute() throws {
        let activity = GoogleTimelineData.Activity(start: base, end: base.addingTimeInterval(600),
                                                  startPoint: shibuya, endPoint: shinjuku)
        let input = GoogleTimelineData(activities: [activity], rawFixes: [sample(300, shinjuku)])
        let trip = try XCTUnwrap(GoogleTimelineConverter.drafts(from: input, timeZone: tokyo).first?.draft)
        XCTAssertEqual(trip.samples.map(\.point), [shibuya, shinjuku])
        XCTAssertGreaterThan(trip.stats.distance, 3_000)
        XCTAssertTrue(trip.hasEstimatedSegments)
    }

    func testImpossibleReportedDistancesAreDiscarded() throws {
        for value in [Double.infinity, .nan, 1e300, -1, 400_001] {
            let activity = GoogleTimelineData.Activity(start: base, end: base.addingTimeInterval(600),
                                                       startPoint: shibuya, distance: value)
            let data = GoogleTimelineData(activities: [activity])
            let trip = try XCTUnwrap(GoogleTimelineConverter.drafts(from: data, timeZone: tokyo).first)
            XCTAssertEqual(trip.draft.stats.distance, 0)
        }
    }

    func testGeometrylessActivityCountsAsSkippedWithValidVisit() {
        let end = base.addingTimeInterval(600)
        let data = GoogleTimelineData(visits: [.init(start: base, end: end, center: shibuya)],
                                      activities: [.init(start: end, end: end.addingTimeInterval(100))])
        let result = GoogleTimelineConverter.conversion(from: data)
        XCTAssertEqual(result.drafts.count, 1)
        XCTAssertEqual(result.skippedActivities, 1)
    }

    func testAndroidDevice() throws {
        let json = data("""
        {"semanticSegments":[
          {"startTime":"2025-01-01T09:00:00+09:00","endTime":"2025-01-01T09:10:00+09:00",
           "visit":{"hierarchyLevel":0,"probability":0.91,"topCandidate":{
             "placeId":"shibuya-station","probability":0.83,"semanticType":"UNKNOWN","placeLocation":{"latLng":"35.6581°, 139.7017°"}}}},
          {"startTime":"2025-01-01T09:10:00+09:00","endTime":"2025-01-01T09:30:00+09:00",
           "activity":{"start":{"latLng":"35.6581°, 139.7017°"},"end":{"latLng":"35.6909°, 139.7003°"},
                       "distanceMeters":4200,"topCandidate":{"type":"IN_BUS","probability":0.82}}},
          {"startTime":"2025-01-01T09:10:00+09:00","endTime":"2025-01-01T09:30:00+09:00",
           "timelinePath":[{"point":"35.674°, 139.7000°","time":"2025-01-01T09:20:00+09:00"}]}
        ],"rawSignals":[
          {"position":{"LatLng":"35.6581°, 139.7017°","timestamp":"2025-01-01T09:11:00+09:00",
                       "accuracyMeters":12,"altitudeMeters":25,"speedMetersPerSecond":3.1}},
          {"position":{"LatLng":"35.6909°, 139.7003°","timestamp":"2025-01-01T09:29:00+09:00"}},
          {"activityRecord":{"timestamp":"2025-01-01T09:29:05+09:00",
                             "probableActivities":[{"type":"IN_VEHICLE","confidence":0.96}]}},
          {"wifiScan":{"deliveryTime":"2025-01-01T09:29:05+09:00","devicesRecords":[]}}
        ],"userLocationProfile":{"frequentPlaces":[{"placeId":"shibuya-station","label":"HOME",
                                                    "placeLocation":"35.6581°, 139.7017°"}]}}
        """)
        XCTAssertEqual(GoogleTimelineParser.detect(json), .androidDevice)
        let parsed = try GoogleTimelineParser.parse(json)
        XCTAssertEqual(parsed.warningCount, 0)
        XCTAssertEqual(parsed.visits.first?.start, base)
        XCTAssertEqual(parsed.visits.first?.center, shibuya)
        XCTAssertEqual(parsed.visits.first?.probability, 0.91)
        XCTAssertEqual(parsed.visits.first?.semanticType, "HOME")
        XCTAssertEqual(parsed.activities.first?.distance, 4200)
        XCTAssertEqual(parsed.paths.first?.points.first?.time, base.addingTimeInterval(1200))
        XCTAssertEqual(parsed.rawFixes.first?.horizontalAccuracy, 12)
        XCTAssertEqual(parsed.rawFixes.first?.altitude, 25)
        XCTAssertEqual(parsed.rawFixes.first?.speed, 3.1)
        XCTAssertEqual(parsed.rawFixes.last?.speed, -1)
        XCTAssertEqual(parsed.rawFixes.last?.course, -1)
        XCTAssertEqual(parsed.rawFixes.last?.motion, .automotive)
        XCTAssertEqual(parsed.rawFixes.last?.motionConfidence, 0.96)
        let drafts = GoogleTimelineConverter.drafts(from: parsed, timeZone: tokyo)
        XCTAssertEqual(drafts.map(\.draft.kind), [.visit, .trip])
        XCTAssertEqual(drafts.last?.draft.samples, parsed.rawFixes)
        XCTAssertEqual(drafts.last?.draft.mode, .bus)
    }

    func testIOSDevice() throws {
        let json = data("""
        [
          {"endTime":"2025-01-01T00:10:00.000Z","startTime":"2025-01-01T00:00:00.000Z",
           "visit":{"hierarchyLevel":"0","probability":"0.875","topCandidate":{
             "placeID":"shibuya-station","placeLocation":"geo:35.6581,139.7017","probability":"0.8","semanticType":"Unknown"}}},
          {"endTime":"2025-01-01T00:30:00.000Z","startTime":"2025-01-01T00:10:00.000Z",
           "activity":{"start":"geo:35.6581,139.7017","end":"geo:35.6909,139.7003",
                       "distanceMeters":"4100.000","topCandidate":{"type":"in passenger vehicle","probability":"0.95"}}},
          {"endTime":"2025-01-01T00:30:00.000Z","startTime":"2025-01-01T00:10:00.000Z",
           "timelinePath":[
             {"point":"geo:35.6581,139.7017","durationMinutesOffsetFromStartTime":"0"},
             {"point":"geo:35.6736,139.6949","durationMinutesOffsetFromStartTime":"8"},
             {"point":"geo:35.6909,139.7003","durationMinutesOffsetFromStartTime":"20"}]},
          {"startTime":"2025-01-01T00:00:00Z","endTime":"2025-01-02T00:00:00Z","timelineMemory":{"destinations":[]}}
        ]
        """)
        XCTAssertEqual(GoogleTimelineParser.detect(json), .iosDevice)
        let parsed = try GoogleTimelineParser.parse(json)
        XCTAssertEqual(parsed.warningCount, 0)
        XCTAssertEqual(parsed.visits.first?.placeID, "shibuya-station")
        XCTAssertEqual(parsed.visits.first?.center, shibuya)
        XCTAssertEqual(parsed.visits.first?.probability, 0.875)
        XCTAssertEqual(parsed.activities.first?.mode, .driving)
        XCTAssertEqual(parsed.activities.first?.rawType, "in passenger vehicle")
        XCTAssertEqual(parsed.activities.first?.endPoint, shinjuku)
        let drafts = GoogleTimelineConverter.drafts(from: parsed, timeZone: tokyo)
        XCTAssertEqual(drafts.count, 2)
        XCTAssertEqual(drafts.last?.draft.samples.count, 3)
        XCTAssertEqual(drafts.last?.draft.samples.dropFirst().first?.timestamp, base.addingTimeInterval(1080))
    }

    func testTakeoutRecordsAndBadElements() throws {
        let data = data(#"""
        {"metadata":{"locations":[{"irrelevant":"escaped quote \" and bracket ]}"}]},
         "locations":[
          {"latitudeE7":"356581000","longitudeE7":1397017000,"timestampMs":"1735689600000",
           "accuracy":"12.5","altitude":35,"verticalAccuracy":6,"velocity":"2.7","heading":180,
           "activity":[{"timestampMs":"1735689600000","activity":[{"type":"ON_FOOT","confidence":25},
                                                               {"type":"RUNNING","confidence":85}]}]},
          {"latitudeE7":356909000,"longitudeE7":2897964296,"timestamp":"2025-01-01T00:01:00.000Z"},
          {"latitudeE7":null,"longitudeE7":1397017000,"timestampMs":1735689600000},
          {"malformed": tru},
          false,
          {"latitudeE7":356581000,"longitudeE7":1397017000,"timestamp":"2025-01-01T00:02:00Z"}
        ]}
        """#)
        XCTAssertEqual(GoogleTimelineParser.detect(data), .takeoutRecords)
        let parsed = try GoogleTimelineParser.parse(data)
        XCTAssertEqual(parsed.warningCount, 3)
        XCTAssertEqual(parsed.rawFixes.count, 3)
        let first = try XCTUnwrap(parsed.rawFixes.first)
        XCTAssertEqual(first.point, shibuya)
        XCTAssertEqual(first.timestamp, base)
        XCTAssertEqual(first.motion, .running)
        XCTAssertEqual(first.motionConfidence, 0.85)
        XCTAssertEqual(first.course, 180)
        XCTAssertEqual(first.horizontalAccuracy, 12.5)
        XCTAssertEqual(first.verticalAccuracy, 6)
        XCTAssertEqual(first.altitude, 35)
        XCTAssertEqual(first.speed, 2.7)
        // Mirrored Shinjuku longitude encoded as an unsigned 32-bit integer.
        XCTAssertEqual(parsed.rawFixes.dropFirst().first?.longitude, -shinjuku.longitude)
        XCTAssertEqual(parsed.rawFixes.last?.timestamp, base.addingTimeInterval(120))
    }

    func testTakeoutSemantic() throws {
        let json = data("""
        {"timelineObjects":[
          {"placeVisit":{"duration":{"startTimestampMs":"1735689600000","endTimestampMs":1735690200000},
             "location":{"latitudeE7":356581000,"longitudeE7":1397017000,"name":"Shibuya Station",
                         "address":"Shibuya, Tokyo","placeId":"shibuya-station","semanticType":"TYPE_WORK"},
             "placeConfidence":"HIGH","visitConfidence":84}},
          {"activitySegment":{"duration":{"startTimestamp":"2025-01-01T00:10:00Z","endTimestamp":"2025-01-01T00:30:00Z"},
             "startLocation":{"latitudeE7":356581000,"longitudeE7":1397017000},
             "endLocation":{"latitudeE7":356909000,"longitudeE7":1397003000},
             "activityType":"IN_BUS","distance":4300,"activities":[
               {"activityType":"IN_BUS","probability":"88.5"},{"activityType":"WALKING","probability":11.5}],
             "simplifiedRawPath":{"points":[
               {"latE7":356581000,"lngE7":1397017000,"timestamp":"2025-01-01T00:10:00Z","accuracyMeters":8},
               {"latE7":356736000,"lngE7":1396949000,"timestamp":"2025-01-01T00:18:00Z"},
               {"latE7":356909000,"lngE7":1397003000,"timestamp":"2025-01-01T00:30:00Z"}]},
             "transitPath":{"name":"Shibuya–Shinjuku","hexRgbColor":"009EE0"}}},
          {"activitySegment":{"duration":{"startTimestamp":"2025-01-01T00:30:00Z","endTimestamp":"2025-01-01T00:50:00Z"},
             "activityType":"WALKING","waypointPath":{"waypoints":[
               {"latE7":356909000,"lngE7":1397003000},{"latE7":356890000,"lngE7":1396999000},
               {"latE7":356736000,"lngE7":1396949000}]}}}
        ]}
        """)
        XCTAssertEqual(GoogleTimelineParser.detect(json), .takeoutSemantic)
        let parsed = try GoogleTimelineParser.parse(json)
        XCTAssertEqual(parsed.warningCount, 0)
        XCTAssertEqual(parsed.visits.first?.start, base)
        XCTAssertEqual(parsed.visits.first?.name, "Shibuya Station")
        XCTAssertEqual(parsed.visits.first?.address, "Shibuya, Tokyo")
        XCTAssertEqual(parsed.visits.first?.semanticType, "TYPE_WORK")
        XCTAssertEqual(parsed.visits.first?.probability, 0.84)
        XCTAssertEqual(parsed.activities.first?.probability, 0.885)
        XCTAssertEqual(parsed.activities.first?.transitLineName, "Shibuya–Shinjuku")
        XCTAssertEqual(parsed.activities.first?.transitLineColor, "009EE0")
        XCTAssertEqual(parsed.activities.first?.path.first?.accuracy, 8)
        XCTAssertNil(parsed.activities.last?.path.first?.time)
        let drafts = GoogleTimelineConverter.drafts(from: parsed, timeZone: tokyo)
        XCTAssertEqual(drafts.map(\.draft.mode), [.unknown, .bus, .walking])
        XCTAssertEqual(drafts.first?.draft.radius, 50)
        XCTAssertEqual(drafts.first?.draft.confidence, 0.84)
        XCTAssertEqual(drafts[1].draft.samples[1].timestamp, base.addingTimeInterval(1080))
        let walking = try XCTUnwrap(drafts.last?.draft)
        XCTAssertEqual(walking.samples.count, 3)
        let points = walking.samples.map(\.point)
        let fraction = Geo.distance(points[0], points[1]) / Geo.pathLength(points)
        XCTAssertEqual(walking.samples[1].timestamp.timeIntervalSince(walking.start), 1200 * fraction, accuracy: 0.001)
    }

    func testActivityMapping() {
        let modes: [TransportMode: [String]] = [
            .walking: ["WALKING", "ON_FOOT", "hiking", "WALKING_NORDIC"],
            .running: ["RUNNING"], .cycling: ["CYCLING", "ON_BICYCLE"],
            .driving: ["in passenger vehicle", "IN_VEHICLE", "IN_ROAD_VEHICLE", "MOTORCYCLING", "IN_TAXI"],
            .bus: ["in bus"], .train: ["IN_TRAIN", "IN_TRAM", "IN_RAIL_VEHICLE"], .subway: ["IN_SUBWAY"],
            .airplane: ["FLYING"], .skiing: ["SKIING"], .lift: ["IN_CABLECAR", "IN_GONDOLA_LIFT", "IN_FUNICULAR"],
            .unknown: ["IN_FERRY", "STILL", "UNKNOWN_ACTIVITY_TYPE", "TILTING", "PARAGLIDING"]
        ]
        for (mode, labels) in modes {
            for label in labels { XCTAssertEqual(GoogleTimelineParser.mode(forGoogleType: label), mode, label) }
        }
        XCTAssertNil(GoogleTimelineParser.mode(forGoogleType: "unrecognized label"))
    }

    func testModeSelection() {
        let sparse = [sample(0, shibuya), sample(1200, shinjuku)]
        XCTAssertEqual(GoogleTimelineConverter.tripMode(googleMode: .bus, probability: 0.9, samples: sparse).mode, .bus)
        XCTAssertNotEqual(GoogleTimelineConverter.tripMode(googleMode: .walking, probability: 0.99, samples: sparse,
                                                           distance: 40_000 / 3).mode, .walking)
        let short = [sample(0, shibuya), sample(30, GeoPoint(35.6736, 139.6949))]
        XCTAssertNotEqual(GoogleTimelineConverter.tripMode(googleMode: .airplane, probability: 1, samples: short).mode,
                          .airplane)

        let dense = (0..<20).map { index in
            var fix = sample(Double(index) * 4, GeoPoint(35.6581 + Double(index) * 0.000045, 139.7017))
            fix.speed = 1.25
            fix.motion = .walking
            fix.motionConfidence = 1
            return fix
        }
        XCTAssertEqual(GoogleTimelineConverter.tripMode(googleMode: .bus, probability: 0.9, samples: dense).mode, .walking)
    }

    func testUncoveredFixesAndMerging() {
        let a = sample(0, shibuya)
        let nearby = sample(2, GeoPoint(35.65811, 139.7017))
        let b = sample(20, GeoPoint(35.6585, 139.7017))
        let c = sample(100, GeoPoint(35.6736, 139.6949))
        let d = sample(3700, shinjuku)
        let visit = GoogleTimelineData.Visit(start: base.addingTimeInterval(30), end: base.addingTimeInterval(60),
                                             center: shibuya, name: "Shibuya Station")
        let month = GoogleTimelineData(visits: [visit], warningCount: 1)
        let fixes = GoogleTimelineData(rawFixes: [a, b, a, c, d, nearby])
        var richer = a
        richer.speed = 1
        let merged = GoogleTimelineParser.merge([month, fixes, month, GoogleTimelineData(rawFixes: [richer])])
        XCTAssertEqual(merged.visits.count, 1)
        XCTAssertEqual(merged.rawFixes.count, 5)
        XCTAssertEqual(merged.rawFixes.first?.speed, 1)
        XCTAssertEqual(merged.warningCount, 2)

        let drafts = GoogleTimelineConverter.drafts(from: merged, timeZone: tokyo)
        XCTAssertEqual(drafts.map(\.draft.kind), [.trip, .visit, .trip, .trip])
        XCTAssertEqual(drafts.map(\.draft.samples.count), [2, 0, 1, 1])
        XCTAssertEqual(drafts[1].name, "Shibuya Station")
        for (a, b) in zip(drafts, drafts.dropFirst()) { XCTAssertLessThanOrEqual(a.draft.end, b.draft.start) }
    }

    func testUnrecognizedAndTruncatedInput() {
        XCTAssertNil(GoogleTimelineParser.detect(data("{\"unrelated\":[]}")))
        XCTAssertNil(GoogleTimelineParser.detect(data("[1,{\"unrelated\":true}]")))
        XCTAssertThrowsError(try GoogleTimelineParser.parse(data("{\"locations\":[{\"latitudeE7\":1")))
        XCTAssertThrowsError(try GoogleTimelineParser.parse(data("{\"locations\":[]} garbage")))
    }

    func testStreaming200KRecords() throws {
        let count = 200_000
        var fixture = data("{\"locations\":[")
        for i in 0..<count {
            if i > 0 { fixture.append(44) }
            let timeField = i.isMultiple(of: 2)
                ? #""timestamp":"2025-01-01T00:00:00.500Z""#
                : #""timestampMs":"\#(1_735_689_600_000 + i * 1000)""#
            fixture.append(contentsOf: """
                {"latitudeE7":356581000,"longitudeE7":1397017000,"accuracy":12,\(timeField)}
                """.utf8)
        }
        fixture.append(contentsOf: "]}".utf8)
        var updates: [Double] = []
        let start = ProcessInfo.processInfo.systemUptime
        let parsed = try GoogleTimelineParser.parse(fixture) { updates.append($0) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print(String(format: "200,000 Records.json fixes parsed in %.3f s", elapsed))
        XCTAssertEqual(parsed.rawFixes.count, count)
        XCTAssertEqual(parsed.rawFixes.last?.timestamp, base.addingTimeInterval(Double(count - 1)))
        XCTAssertEqual(parsed.warningCount, 0)
        XCTAssertEqual(updates.first, 0)
        XCTAssertEqual(updates.last, 1)
        XCTAssertGreaterThan(updates.count, 2)
        XCTAssertTrue(zip(updates, updates.dropFirst()).allSatisfy { $0 < $1 })
    }

    private func data(_ json: String) -> Data { Data(json.utf8) }

    private func sample(_ seconds: TimeInterval, _ point: GeoPoint) -> GeoSample {
        GeoSample(timestamp: base.addingTimeInterval(seconds), latitude: point.latitude, longitude: point.longitude)
    }
}
