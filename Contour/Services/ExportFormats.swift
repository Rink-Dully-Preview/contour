import Foundation

// Export file formats. Pure Foundation, so they are tested on Linux.

struct ExportSample: Codable, Equatable, Sendable {
    var t: Date
    var lat: Double
    var lon: Double
    var alt: Double
    var spd: Double
    var acc: Double
}

struct ExportHealth: Codable, Equatable, Sendable {
    var steps: Int?
    var heartRateAverage: Double?
    var heartRateMax: Double?
    var activeEnergyKcal: Double?
    var flightsClimbed: Int?
}

struct ExportItem: Codable, Equatable, Sendable {
    var id: UUID
    var kind: String
    var mode: String?
    var start: Date
    var end: Date
    var title: String?
    var placeName: String?
    var latitude: Double
    var longitude: Double
    var radius: Double?
    var stats: ItemStats
    var health: ExportHealth?
    var photoCount: Int
    var samples: [ExportSample]
}

struct ExportPlace: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var latitude: Double
    var longitude: Double
    var radius: Double
    var visitCount: Int
    var isUserNamed: Bool
}

struct ExportDocument: Codable, Equatable, Sendable {
    var format = "contour-timeline"
    var version = 1
    var generator: String
    var exportedAt: Date
    var rangeStart: Date
    var rangeEnd: Date
    var items: [ExportItem]
    var places: [ExportPlace]
}

enum JSONExport {
    static func encode(_ doc: ExportDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(doc)
    }

    static func decode(_ data: Data) throws -> ExportDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ExportDocument.self, from: data)
    }
}

/// GPX 1.1: visits become waypoints, trips become tracks (one segment each) with time and elevation.
enum GPXWriter {
    static func gpx(for items: [ExportItem], creator: String = "Contour") -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="\(escape(creator))" xmlns="http://www.topografix.com/GPX/1/1" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" \
        xsi:schemaLocation="http://www.topografix.com/GPX/1/1 http://www.topografix.com/GPX/1/1/gpx.xsd">

        """
        for item in items where item.kind == "visit" {
            out += "  <wpt lat=\"\(coord(item.latitude))\" lon=\"\(coord(item.longitude))\">\n"
            out += "    <time>\(iso.string(from: item.start))</time>\n"
            out += "    <name>\(escape(item.title ?? item.placeName ?? "Visit"))</name>\n"
            out += "    <type>visit</type>\n"
            out += "  </wpt>\n"
        }
        for item in items where item.kind == "trip" && !item.samples.isEmpty {
            out += "  <trk>\n"
            out += "    <name>\(escape(item.title ?? (item.mode ?? "trip")))</name>\n"
            out += "    <type>\(escape(item.mode ?? "unknown"))</type>\n"
            out += "    <trkseg>\n"
            for s in item.samples {
                out += "      <trkpt lat=\"\(coord(s.lat))\" lon=\"\(coord(s.lon))\">"
                out += "<ele>\(String(format: "%.1f", s.alt))</ele><time>\(iso.string(from: s.t))</time></trkpt>\n"
            }
            out += "    </trkseg>\n"
            out += "  </trk>\n"
        }
        out += "</gpx>\n"
        return out
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out.append(ch)
            }
        }
        return out
    }

    private static func coord(_ v: Double) -> String { String(format: "%.7f", v) }
}
