import CoreLocation
import Foundation
import SwiftData

/// A place the app has learned. Visits link to it; renaming it renames every visit in its cluster.
@Model
final class Place {
    @Attribute(.unique) var id: UUID = UUID()
    var name: String = ""
    var latitude: Double = 0
    var longitude: Double = 0
    var radius: Double = 50
    var category: String?
    /// mapkit, google, geocoder, user or demo.
    var sourceRaw: String = "mapkit"
    var isUserNamed: Bool = false
    var visitCount: Int = 0
    var totalDuration: Double = 0
    var firstVisit: Date?
    var lastVisit: Date?
    var locality: String?
    /// The person's own note: what this place is to them.
    var note: String?
    /// Photo library local identifiers taken here across all visits (never the images), newest first, and when
    /// they were last gathered, so the place screen does not re-query the library on every open.
    var photoIDs: [String] = []
    var photosFetchedAt: Date?
    /// Other names this place has had (an automatic name replaced by the person's own).
    var aliases: [String] = []
    @Relationship(deleteRule: .nullify, inverse: \TimelineItem.place)
    var visits: [TimelineItem] = []

    init(name: String, center: GeoPoint, radius: Double, source: String, category: String? = nil) {
        id = UUID()
        self.name = name
        latitude = center.latitude
        longitude = center.longitude
        self.radius = radius
        sourceRaw = source
        self.category = category
    }

    var center: GeoPoint { GeoPoint(latitude, longitude) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    var known: KnownPlace {
        KnownPlace(id: id, center: center, radius: radius, name: name, isUserNamed: isUserNamed, visitCount: visitCount)
    }

    /// SF Symbol for the place's category.
    var symbol: String {
        switch category ?? "" {
        case let c where c.contains("Park") || c == "park": return "tree"
        case let c where c.contains("Restaurant") || c.contains("Cafe") || c.contains("Bakery"): return "fork.knife"
        case let c where c.contains("Transport") || c == "station": return "tram"
        case let c where c.contains("Store") || c.contains("Market"): return "bag"
        case let c where c.contains("Museum") || c == "landmark": return "building.columns"
        case let c where c.contains("School") || c.contains("University"): return "graduationcap"
        case let c where c.contains("Fitness") || c.contains("Stadium"): return "figure.strengthtraining.traditional"
        case let c where c.contains("Skiing") || c == "skiing": return "mountain.2"
        default: return "mappin"
        }
    }
}
