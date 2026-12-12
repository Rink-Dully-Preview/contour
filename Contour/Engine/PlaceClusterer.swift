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
    /// The known place a visit belongs to, if any. Places the person named win ties; busy places win small ties.
    static func match(center: GeoPoint, radius: Double, in places: [KnownPlace]) -> KnownPlace? {
        var best: KnownPlace?
        var bestScore = Double.infinity
        for p in places {
            let d = Geo.distance(center, p.center)
            let reach = max(p.radius, 45) + min(radius, 80) * 0.5 + 20
            guard d <= reach else { continue }
            var score = d / reach
            if p.isUserNamed { score -= 0.25 }
            score -= min(0.2, log(Double(p.visitCount + 1)) * 0.05)
            if score < bestScore {
                bestScore = score
                best = p
            }
        }
        return best
    }

    /// Running mean of the centre, radius kept between 35 and 250 m.
    static func learn(_ place: KnownPlace, visitCenter: GeoPoint, visitRadius: Double) -> KnownPlace {
        var p = place
        let w = 1 / Double(max(1, place.visitCount) + 1)
        p.center = Geo.interpolate(place.center, visitCenter, w)
        let spread = Geo.distance(p.center, visitCenter)
        p.radius = Stats.clamp(max(place.radius * (1 - w) + visitRadius * w, spread * 0.8), 35, 250)
        p.visitCount += 1
        return p
    }
}
