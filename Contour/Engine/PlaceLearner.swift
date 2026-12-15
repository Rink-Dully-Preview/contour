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
        let places = context.places(near: visit.center)
        guard let match = PlaceClusterer.match(center: visit.center, radius: visit.radius, in: places.map(\.known)),
              let place = places.first(where: { $0.id == match.id }) else { return nil }
        link(visit, to: place)
        return place
    }

    func link(_ visit: TimelineItem, to place: Place) {
        Self.link(visit, to: place)
    }

    /// Both rows belong to the caller's context, including the import worker's private context.
    nonisolated static func link(_ visit: TimelineItem, to place: Place) {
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

    /// Makes a place for a visit from an automatic name, or links the visit to the place nearby that already
    /// has that name (any casing): one place, one spelling. Unnamed visits around it join it too, so the
    /// cluster is named at once instead of one lookup per visit.
    @discardableResult
    func createPlace(for visit: TimelineItem, name: String, category: String?, source: String,
                     locality: String?) -> Place {
        let clean = PlaceNames.clean(name)
        if let same = context.places(near: visit.center).first(where: {
            PlaceNames.same($0.name, clean) && Geo.distance($0.center, visit.center) <= 150
        }) {
            link(visit, to: same)
            return same
        }
        let place = Place(name: clean, center: visit.center, radius: max(35, visit.radius), source: source,
                          category: category)
        place.locality = locality
        context.insert(place)
        link(visit, to: place)
        if source != "user" { claimUnnamedVisits(near: place) }
        return place
    }

    /// Links the unnamed visits that fall in a place's cluster to it.
    func claimUnnamedVisits(near place: Place) {
        for other in visits(near: place.center, within: max(place.radius, 45) + 30) where other.place == nil {
            link(other, to: place)
            other.namingFailure = nil
        }
    }

    /// The person renamed a visit: name its place (making one if needed) and teach the whole cluster.
    /// A visit that only reached a named place through its generous reach (well outside its radius) gets a place
    /// of its own instead, so naming the café next door never renames "House".
    func rename(_ visit: TimelineItem, to name: String) {
        let trimmed = PlaceNames.clean(name)
        guard !trimmed.isEmpty, visit.isVisit else { return }
        var affected = Set([visit.place].compactMap { $0 })
        let place: Place
        if let existing = visit.place, PlaceNames.same(existing.name, trimmed) {
            existing.name = trimmed
            place = existing
        } else if let existing = visit.place,
                  (existing.isUserNamed && Geo.distance(existing.center, visit.center) <= existing.radius + 30)
                    || existing.visitCount <= 1 {
            let old = PlaceNames.clean(existing.name)
            if !old.isEmpty, !existing.isUserNamed, !existing.aliases.contains(where: { PlaceNames.same($0, old) }) {
                existing.aliases.append(old)
            }
            existing.name = trimmed
            place = existing
        } else {
            // A place shared with other visits keeps its name; this visit's cluster gets its own place.
            if let old = visit.place { old.visitCount = max(0, old.visitCount - 1) }
            visit.place = nil
            place = createPlace(for: visit, name: trimmed, category: nil, source: "user", locality: nil)
        }
        place.isUserNamed = true
        place.sourceRaw = "user"
        visit.customTitle = nil
        visit.namingFailure = nil
        visit.isUserEdited = true
        visit.isClosed = true

        let reach = max(place.radius, 45) + 30
        for other in visits(near: place.center, within: reach) where other.id != visit.id {
            if let current = other.place {
                if current.id == place.id || current.isUserNamed { continue }
                affected.insert(current)
            }
            other.place = place
        }
        affected.insert(place)
        for changed in affected { refreshTotals(changed) }
        try? context.save()
    }

    /// Relinking a visit may move either endpoint as well as the count.
    func refreshTotals(_ place: Place) {
        let visits = place.visits.filter { !$0.isDeleted && $0.isVisit && $0.place === place }
        place.visitCount = visits.count
        place.totalDuration = visits.reduce(0) { $0 + $1.duration }
        place.firstVisit = visits.map(\.startDate).min()
        place.lastVisit = visits.map(\.endDate).max()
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
        let places = context.places(near: point)
        guard let m = PlaceClusterer.match(center: point, radius: 40, in: places.map(\.known)) else { return nil }
        return m.name
    }
}
