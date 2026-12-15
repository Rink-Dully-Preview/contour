import Foundation

/// A place the app already knows, reduced to what matching needs.
struct KnownPlace: Equatable, Sendable {
    var id: UUID
    var center: GeoPoint
    var radius: Double
    var name: String
    var isUserNamed: Bool
    var visitCount: Int
}

/// Matching new visits to known places, and moving a place a little towards each new visit.
/// The SwiftData side lives in `PlaceLearner`.
enum PlaceClusterer {
    /// How far a place the person named reaches, whatever its learned radius: at least 150 m, or its
    /// boundary plus 50 m, so a vague pin never starts a sibling of "House".
    static func namedReach(_ p: KnownPlace) -> Double { max(150, p.radius + 50) }

    /// The known place a visit belongs to, if any.
    ///
    /// A named place whose reach covers the visit wins outright (the nearest one when several do), unless the
    /// visit sits right on an established place of its own (within 40 m, three times closer, three visits or
    /// more): the café next door keeps its visits. Among unnamed places the closest relative to its size wins,
    /// busy places winning small ties.
    static func match(center: GeoPoint, radius: Double, in places: [KnownPlace]) -> KnownPlace? {
        let named = places.filter(\.isUserNamed)
            .map { ($0, Geo.distance(center, $0.center)) }
            .filter { $0.1 <= namedReach($0.0) }
        let unnamed = places.filter { !$0.isUserNamed }
        if let nearest = named.min(by: { $0.1 < $1.1 }) {
            if let own = unnamed.map({ ($0, Geo.distance(center, $0.center)) })
                .filter({ $0.0.visitCount >= 3 && $0.1 <= 40 && $0.1 * 3 < nearest.1 })
                .min(by: { $0.1 < $1.1 }) {
                return own.0
            }
            return nearest.0
        }
        var best: KnownPlace?
        var bestScore = Double.infinity
        for p in unnamed {
            let d = Geo.distance(center, p.center)
            let reach = max(p.radius, 45) + min(radius, 80) * 0.5 + 20
            guard d <= reach else { continue }
            let score = d / reach - min(0.2, log(Double(p.visitCount + 1)) * 0.05)
            if score < bestScore {
                bestScore = score
                best = p
            }
        }
        return best
    }

    /// Running mean of the centre, radius kept between 35 and 250 m (150 m for a named place, whose reach is
    /// already generous). Only the geometry and the count change: the name and `isUserNamed` never do.
    static func learn(_ place: KnownPlace, visitCenter: GeoPoint, visitRadius: Double) -> KnownPlace {
        var p = place
        let d = Geo.distance(place.center, visitCenter)
        // A visit far out in a named place's reach is drift; it barely moves the centre.
        let far = place.isUserNamed && d > place.radius
        let w = (far ? 0.3 : 1) / Double(max(1, place.visitCount) + 1)
        p.center = Geo.interpolate(place.center, visitCenter, w)
        let spread = far ? 0 : Geo.distance(p.center, visitCenter)
        // A wide merged footprint must survive a later visit at one end of the chain.
        if place.radius > (place.isUserNamed ? 150 : 250) {
            p.center = place.center
            p.visitCount += 1
            return p
        }
        p.radius = Stats.clamp(max(place.radius * (1 - w) + visitRadius * w, spread * 0.8), 35,
                               place.isUserNamed ? 150 : 250)
        p.visitCount += 1
        return p
    }
}
