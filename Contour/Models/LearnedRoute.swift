import Foundation
import SwiftData

/// A route whose transport mode the person corrected once, so the same leg (either direction) is classified the
/// same way next time. On the device only; listed and cleared in Settings → Learned routes.
/// The matching maths is `RouteMemory` (pure, unit-tested); this is its stored form.
@Model
final class LearnedRoute {
    @Attribute(.unique) var id: UUID = UUID()
    var modeRaw: String = TransportMode.unknown.rawValue
    /// Quantised (~100 m grid) start and end cells, for a quick look-up and for the Settings list.
    var startCell: String = ""
    var endCell: String = ""
    /// The leg's path resampled to at most `RouteMemory.signaturePoints` points.
    var pathLatitudes: [Double] = []
    var pathLongitudes: [Double] = []
    var distance: Double = 0
    var typicalDuration: Double = 0
    var typicalSpeed: Double = 0
    var hitCount: Int = 1
    var createdAt: Date = Date()
    var lastUsed: Date = Date()
    /// "Shibuya → Shinjuku": the place names at the ends when they were known.
    var label: String?

    init(entry: RouteMemoryEntry) {
        id = entry.id
        update(from: entry)
        createdAt = entry.createdAt
    }

    var mode: TransportMode { TransportMode(rawValue: modeRaw) ?? .unknown }

    var entry: RouteMemoryEntry {
        RouteMemoryEntry(id: id, mode: mode,
                         path: zip(pathLatitudes, pathLongitudes).map { GeoPoint($0, $1) },
                         distance: distance, typicalDuration: typicalDuration, typicalSpeed: typicalSpeed,
                         hitCount: hitCount, createdAt: createdAt, lastUsed: lastUsed, label: label)
    }

    func update(from e: RouteMemoryEntry) {
        modeRaw = e.mode.rawValue
        pathLatitudes = e.path.map(\.latitude)
        pathLongitudes = e.path.map(\.longitude)
        startCell = e.path.first.map(RouteMemory.cell) ?? ""
        endCell = e.path.last.map(RouteMemory.cell) ?? ""
        distance = e.distance
        typicalDuration = e.typicalDuration
        typicalSpeed = e.typicalSpeed
        hitCount = e.hitCount
        lastUsed = e.lastUsed
        label = e.label
    }
}
