import Foundation

enum GoogleTimelineFormat: Equatable, Sendable {
    case androidDevice, iosDevice, takeoutRecords, takeoutSemantic
}

struct GoogleTimelineData: Sendable {
    struct Visit: Hashable, Sendable {
        var start: Date
        var end: Date
        var center: GeoPoint
        var radius = 50.0
        var probability: Double? = nil
        var placeID: String? = nil
        var name: String? = nil
        var address: String? = nil
        var semanticType: String? = nil
    }

    struct PathPoint: Hashable, Sendable {
        var point: GeoPoint
        var time: Date? = nil
        var accuracy: Double? = nil
    }

    struct Path: Hashable, Sendable {
        var start: Date
        var end: Date
        var points: [PathPoint]
    }

    struct Activity: Hashable, Sendable {
        var start: Date
        var end: Date
        var startPoint: GeoPoint? = nil
        var endPoint: GeoPoint? = nil
        var distance: Double? = nil
        var mode: TransportMode? = nil
        var rawType: String? = nil
        var probability: Double? = nil
        var path: [PathPoint] = []
        var transitLineName: String? = nil
        var transitLineColor: String? = nil
    }

    var visits: [Visit] = []
    var activities: [Activity] = []
    // Device exports often put a day's breadcrumbs beside its visits and trips.
    var paths: [Path] = []
    var rawFixes: [GeoSample] = []
    var warningCount = 0
}

enum GoogleTimelineParser {
    enum ParseError: Error, Equatable {
        case unrecognizedFormat
        case malformedJSON
    }

    static func detect(_ data: Data) -> GoogleTimelineFormat? {
        data.withUnsafeBytes { bytes in
            var scanner = GoogleJSONScanner(bytes)
            return try? scanner.detect()
        }
    }

    static func parse(_ data: Data, progress: ((Double) -> Void)? = nil) throws -> GoogleTimelineData {
        progress?(0)
        var reader = GoogleTimelineRecordReader()
        try data.withUnsafeBytes { bytes in
            var scanner = GoogleJSONScanner(bytes)
            guard let format = try scanner.detect() else { throw ParseError.unrecognizedFormat }
            scanner = GoogleJSONScanner(bytes)
            var lastReport = 0.0
            try scanner.read(format: format) { section, range in
                let value = try? JSONSerialization.jsonObject(
                    with: Data(bytes[range]), options: .fragmentsAllowed
                )
                reader.consume(section, value)
                if let progress {
                    let fraction = Double(range.upperBound) / Double(bytes.count)
                    if fraction - lastReport >= 0.005 && fraction < 1 {
                        progress(fraction * 0.95)
                        lastReport = fraction
                    }
                }
            }
            lastReport *= 0.95
            if reader.prepareRecognition() {
                scanner = GoogleJSONScanner(bytes)
                try scanner.read(format: format, only: .rawSignals) { _, range in
                    let value = try? JSONSerialization.jsonObject(with: Data(bytes[range]), options: .fragmentsAllowed)
                    reader.consumeRecognition(value)
                    if let progress {
                        let fraction = 0.95 + 0.05 * Double(range.upperBound) / Double(bytes.count)
                        if fraction < 1 && fraction - lastReport > 0.005 {
                            progress(fraction)
                            lastReport = fraction
                        }
                    }
                }
            }
        }
        let output = reader.finish()
        progress?(1)
        return output
    }

    /// Combines parsed months and fixes and removes repeated records.
    static func merge<S: Sequence>(_ files: S) -> GoogleTimelineData where S.Element == GoogleTimelineData {
        var merged = GoogleTimelineData()
        var visits = Set<GoogleTimelineData.Visit>()
        var activities = Set<GoogleTimelineData.Activity>()
        var paths = Set<GoogleTimelineData.Path>()
        var fixIndices: [FixKey: Int] = [:]
        for file in files {
            merged.warningCount += file.warningCount
            for visit in file.visits where visits.insert(visit).inserted { merged.visits.append(visit) }
            for activity in file.activities where activities.insert(activity).inserted { merged.activities.append(activity) }
            for path in file.paths where paths.insert(path).inserted { merged.paths.append(path) }
            for fix in file.rawFixes {
                let key = FixKey(fix)
                if let index = fixIndices[key] {
                    var current = merged.rawFixes[index]
                    current.horizontalAccuracy = min(current.horizontalAccuracy, fix.horizontalAccuracy)
                    current.verticalAccuracy = min(current.verticalAccuracy, fix.verticalAccuracy)
                    if current.altitude == 0 { current.altitude = fix.altitude }
                    if current.speed < 0 { current.speed = fix.speed }
                    if current.course < 0 { current.course = fix.course }
                    if current.motion == .unknown || fix.motionConfidence > current.motionConfidence {
                        current.motion = fix.motion
                        current.motionConfidence = fix.motionConfidence
                    }
                    merged.rawFixes[index] = current
                } else {
                    fixIndices[key] = merged.rawFixes.count
                    merged.rawFixes.append(fix)
                }
            }
        }
        merged.visits.sort { $0.start < $1.start }
        merged.activities.sort { $0.start < $1.start }
        merged.paths.sort { $0.start < $1.start }
        merged.rawFixes.sort { $0.timestamp < $1.timestamp }
        return merged
    }

    static func mode(forGoogleType type: String) -> TransportMode? {
        switch normalizedType(type) {
        case "WALKING", "ON_FOOT", "HIKING", "WALKING_NORDIC", "SNOWSHOEING": return .walking
        case "RUNNING", "JOGGING": return .running
        case "CYCLING", "ON_BICYCLE", "BICYCLING", "BIKING", "E_BIKING": return .cycling
        case "IN_PASSENGER_VEHICLE", "IN_VEHICLE", "IN_ROAD_VEHICLE", "MOTORCYCLING", "IN_TAXI",
             "DRIVING", "IN_CAR", "IN_TRUCK", "IN_MOTORCYCLE", "SNOWMOBILE", "IN_SCOOTER": return .driving
        case "IN_BUS", "ON_BUS": return .bus
        case "IN_TRAIN", "IN_TRAM", "IN_RAIL_VEHICLE", "IN_LIGHT_RAIL", "IN_MONORAIL": return .train
        case "IN_SUBWAY", "IN_METRO": return .subway
        case "FLYING", "IN_AIRPLANE", "IN_PLANE": return .airplane
        case "SKIING", "SNOWBOARDING", "CROSS_COUNTRY_SKIING": return .skiing
        case "IN_CABLECAR", "IN_CABLE_CAR", "IN_GONDOLA_LIFT", "IN_FUNICULAR", "IN_CHAIRLIFT": return .lift
        case "STILL", "UNKNOWN", "UNKNOWN_ACTIVITY_TYPE", "TILTING", "IN_FERRY", "BOATING", "IN_BOAT",
             "CATCHING_POKEMON", "HORSEBACK_RIDING", "IN_WHEELCHAIR", "KAYAKING", "KITESURFING",
             "PARAGLIDING", "ROWING", "SAILING", "SKATEBOARDING", "SKATING", "SLEDDING", "SURFING",
             "SWIMMING": return .unknown
        default: return nil
        }
    }

    static func normalizedType(_ type: String) -> String {
        type.uppercased().split { $0.isWhitespace || $0 == "-" || $0 == "_" }.joined(separator: "_")
    }

    private struct FixKey: Hashable {
        let time: Date
        let point: GeoPoint

        init(_ fix: GeoSample) {
            time = fix.timestamp
            point = fix.point
        }
    }
}

struct GoogleJSONScanner {
    enum Section: String {
        case semanticSegments, rawSignals, userLocationProfile, locations, timelineObjects, ios
    }

    private let bytes: UnsafeRawBufferPointer
    private var cursor = 0
    private typealias ParseError = GoogleTimelineParser.ParseError

    init(_ bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
        if bytes.count >= 3 && bytes[0] == 239 && bytes[1] == 187 && bytes[2] == 191 { cursor = 3 }
    }

    mutating func detect() throws -> GoogleTimelineFormat? {
        if take(91) {
            if take(93) { return .iosDevice }
            repeat {
                let range = try value()
                guard bytes[range.lowerBound] == 123 else { continue }
                let record = (try? JSONSerialization.jsonObject(with: Data(bytes[range]))) as? [String: Any]
                if let record, record.keys.contains(where: {
                    $0 == "visit" || $0 == "activity" || $0 == "timelinePath" || $0 == "timelineMemory" ||
                        $0 == "startTime" || $0 == "endTime"
                }) { return .iosDevice }
            } while take(44)
            return nil
        }
        guard take(123), !take(125) else { return nil }
        var hasProfile = false
        repeat {
            let section = try member()
            if section == .userLocationProfile, peek == 123 { hasProfile = true }
            if peek == 91 {
                switch section {
                case .semanticSegments, .rawSignals: return .androidDevice
                case .locations: return .takeoutRecords
                case .timelineObjects: return .takeoutSemantic
                default: break
                }
            }
            _ = try value()
        } while take(44)
        return hasProfile ? .androidDevice : nil
    }

    mutating func read(format: GoogleTimelineFormat, only: Section? = nil,
                       consume: (Section, Range<Int>) -> Void) throws {
        if format == .iosDevice {
            try array(.ios, consume: consume)
        } else {
            guard take(123) else { throw ParseError.malformedJSON }
            if !take(125) {
                repeat {
                    let section = try member()
                    if let only, section != only {
                        _ = try value()
                        continue
                    }
                    switch section {
                    case .semanticSegments, .rawSignals, .locations, .timelineObjects:
                        if let section, peek == 91 {
                            try array(section, consume: consume)
                        } else if let section {
                            consume(section, try value())
                        }
                    case .userLocationProfile:
                        consume(.userLocationProfile, try value())
                    default:
                        _ = try value()
                    }
                } while take(44)
                guard take(125) else { throw ParseError.malformedJSON }
            }
        }
        guard peek == nil else { throw ParseError.malformedJSON }
    }

    private mutating func array(_ section: Section, consume: (Section, Range<Int>) -> Void) throws {
        guard take(91) else { throw ParseError.malformedJSON }
        if take(93) { return }
        repeat {
            consume(section, try value())
        } while take(44)
        guard take(93) else { throw ParseError.malformedJSON }
    }

    private mutating func member() throws -> Section? {
        guard peek == 34 else { throw ParseError.malformedJSON }
        let key = try value()
        guard take(58) else { throw ParseError.malformedJSON }
        let decoded = (try? JSONSerialization.jsonObject(with: Data(bytes[key]), options: .fragmentsAllowed)) as? String
        return decoded.flatMap(Section.init(rawValue:))
    }

    /// Finds the byte range of one JSON value. Foundation validates and decodes each retained value.
    private mutating func value() throws -> Range<Int> {
        guard let first = peek else { throw ParseError.malformedJSON }
        let start = cursor
        if first == 34 {
            try string()
        } else if first == 123 || first == 91 {
            var depth = 0
            while cursor < bytes.count {
                switch bytes[cursor] {
                case 34:
                    try string()
                    continue
                case 123, 91: depth += 1
                case 125, 93: depth -= 1
                default: break
                }
                cursor += 1
                if depth == 0 { return start..<cursor }
            }
            throw ParseError.malformedJSON
        } else {
            while cursor < bytes.count {
                let byte = bytes[cursor]
                if byte == 44 || byte == 125 || byte == 93 || Self.isSpace(byte) { break }
                cursor += 1
            }
            guard cursor > start else { throw ParseError.malformedJSON }
        }
        return start..<cursor
    }

    private mutating func string() throws {
        cursor += 1
        while cursor < bytes.count {
            let byte = bytes[cursor]
            cursor += 1
            if byte == 34 { return }
            if byte == 92, cursor < bytes.count { cursor += 1 }
        }
        throw ParseError.malformedJSON
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard peek == byte else { return false }
        cursor += 1
        return true
    }

    private var peek: UInt8? {
        mutating get {
            while cursor < bytes.count && Self.isSpace(bytes[cursor]) { cursor += 1 }
            return cursor < bytes.count ? bytes[cursor] : nil
        }
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 10 || byte == 13 || byte == 9
    }
}
