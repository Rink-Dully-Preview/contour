import Foundation
import SwiftData

/// Self-learning places: visits snap to known places by coordinate cluster, and a rename teaches the cluster,
/// so the next visit there is named automatically. The matching maths is `PlaceClusterer` (unit-tested).
@MainActor
final class PlaceLearner {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    /// Links a visit to the known place it falls in, if any.
    @discardableResult
    func attach(_ visit: TimelineItem) -> Place? {
        guard visit.isVisit else { return nil }
        if let place = visit.place { return place }
        let places = context.allPlaces()
        guard let match = PlaceClusterer.match(center: visit.center, radius: visit.radius, in: places.map(\.known)),
              let place = places.first(where: { $0.id == match.id }) else { return nil }
        link(visit, to: place)
        return place
    }

    func link(_ visit: TimelineItem, to place: Place) {
        let learned = PlaceClusterer.learn(place.known, visitCenter: visit.center, visitRadius: visit.radius)
        place.latitude = learned.center.latitude
        place.longitude = learned.center.longitude
        place.radius = learned.radius
        place.visitCount = learned.visitCount
        place.totalDuration += visit.duration
        place.firstVisit = min(place.firstVisit ?? visit.startDate, visit.startDate)
        place.lastVisit = max(place.lastVisit ?? visit.endDate, visit.endDate)
        visit.place = place
    }

    @discardableResult
    func createPlace(for visit: TimelineItem, name: String, category: String?, source: String,
                     locality: String?) -> Place {
        let place = Place(name: name, center: visit.center, radius: max(35, visit.radius), source: source,
                          category: category)
        place.locality = locality
        context.insert(place)
        link(visit, to: place)
        return place
    }

    /// The person renamed a visit: name its place (making one if needed) and teach the whole cluster.
    func rename(_ visit: TimelineItem, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, visit.isVisit else { return }
        let place: Place
        if let existing = visit.place, existing.isUserNamed || existing.visitCount <= 1 {
            existing.name = trimmed
            place = existing
        } else {
            // An auto-named place shared with other visits keeps its name; this cluster gets its own place.
            if let old = visit.place { old.visitCount = max(0, old.visitCount - 1) }
            visit.place = nil
            place = createPlace(for: visit, name: trimmed, category: nil, source: "user", locality: nil)
        }
        place.isUserNamed = true
        place.sourceRaw = "user"
        visit.customTitle = nil
        visit.isUserEdited = true
        visit.isClosed = true

        let reach = max(place.radius, 45) + 30
        for other in visits(near: place.center, within: reach) where other.id != visit.id {
            if let current = other.place {
                if current.id == place.id || current.isUserNamed { continue }
                current.visitCount = max(0, current.visitCount - 1)
            }
            other.place = place
            place.visitCount += 1
        }
        try? context.save()
    }

    func visits(near center: GeoPoint, within meters: Double) -> [TimelineItem] {
        let dLat = meters / Geo.metersPerDegreeLatitude
        let dLon = meters / max(1, Geo.metersPerDegreeLongitude(at: center.latitude))
        let minLat = center.latitude - dLat, maxLat = center.latitude + dLat
        let minLon = center.longitude - dLon, maxLon = center.longitude + dLon
        let visitRaw = SegmentDraft.Kind.visit.rawValue
        let descriptor = FetchDescriptor<TimelineItem>(predicate: #Predicate {
            $0.kindRaw == visitRaw && $0.latitude > minLat && $0.latitude < maxLat
                && $0.longitude > minLon && $0.longitude < maxLon
        })
        let found = (try? context.fetch(descriptor)) ?? []
        return found.filter { Geo.distance($0.center, center) <= meters }
    }

    /// The name of a known place near a point, for live status before a visit is closed.
    func nearestName(to point: GeoPoint) -> String? {
        let places = context.allPlaces()
        guard let m = PlaceClusterer.match(center: point, radius: 40, in: places.map(\.known)) else { return nil }
        return m.name
    }
}
