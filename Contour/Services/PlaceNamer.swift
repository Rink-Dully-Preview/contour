import CoreLocation
import Foundation
import MapKit
import Security

struct PlaceCandidate: Equatable {
    var name: String
    var category: String?
    var coordinate: CLLocationCoordinate2D
    var source: String
    var locality: String?

    static func == (a: PlaceCandidate, b: PlaceCandidate) -> Bool {
        a.name == b.name && a.source == b.source && a.coordinate.latitude == b.coordinate.latitude
            && a.coordinate.longitude == b.coordinate.longitude
    }
}

/// Names stops. Free by default: Apple's MapKit points of interest, then a reverse geocode for an address-style
/// name. If the person adds their own Google Places API key in Settings, Google's nearby search is tried first.
@MainActor
final class PlaceNamer {
    private var cache: [String: PlaceCandidate] = [:]

    func name(for center: GeoPoint, radius: Double) async -> PlaceCandidate? {
        let key = String(format: "%.4f,%.4f", center.latitude, center.longitude)
        if let hit = cache[key] { return hit }
        let coordinate = CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)
        var result: PlaceCandidate?
        if let apiKey = KeychainStore.googlePlacesKey, !apiKey.isEmpty {
            result = try? await GooglePlacesClient(apiKey: apiKey).nearest(to: coordinate, radius: Stats.clamp(radius, 40, 150))
        }
        if result == nil { result = await pointOfInterest(near: coordinate, radius: radius) }
        if result == nil { result = await reverseGeocode(coordinate) }
        if let r = result { cache[key] = r }
        return result
    }

    private func pointOfInterest(near c: CLLocationCoordinate2D, radius: Double) async -> PlaceCandidate? {
        let request = MKLocalPointsOfInterestRequest(center: c, radius: Stats.clamp(radius * 1.5, 50, 160))
        request.pointOfInterestFilter = MKPointOfInterestFilter(excluding: [.parking, .atm, .evCharger, .restroom,
                                                                            .gasStation])
        guard let response = try? await MKLocalSearch(request: request).start() else { return nil }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let best = response.mapItems.min { a, b in
            let da = here.distance(from: CLLocation(latitude: a.placemark.coordinate.latitude,
                                                    longitude: a.placemark.coordinate.longitude))
            let db = here.distance(from: CLLocation(latitude: b.placemark.coordinate.latitude,
                                                    longitude: b.placemark.coordinate.longitude))
            return da < db
        }
        guard let item = best, let name = item.name, !name.isEmpty else { return nil }
        return PlaceCandidate(name: name, category: item.pointOfInterestCategory?.rawValue,
                              coordinate: item.placemark.coordinate, source: "mapkit", locality: item.placemark.locality)
    }

    private func reverseGeocode(_ c: CLLocationCoordinate2D) async -> PlaceCandidate? {
        guard let marks = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude,
                                                                                    longitude: c.longitude)),
              let mark = marks.first else { return nil }
        let street = [mark.subThoroughfare, mark.thoroughfare].compactMap { $0 }.joined(separator: " ")
        let name = mark.areasOfInterest?.first ?? (street.isEmpty ? nil : street) ?? mark.subLocality ?? mark.name
        guard let n = name, !n.isEmpty else { return nil }
        return PlaceCandidate(name: n, category: nil, coordinate: c, source: "geocoder",
                              locality: mark.locality ?? mark.subAdministrativeArea)
    }
}

/// Google Places API (New) nearby search, used only with a key the person typed in Settings.
struct GooglePlacesClient {
    let apiKey: String

    private struct Response: Decodable {
        struct PlaceResult: Decodable {
            struct DisplayName: Decodable { let text: String }
            struct Location: Decodable { let latitude: Double; let longitude: Double }
            let displayName: DisplayName?
            let location: Location?
            let primaryType: String?
        }
        let places: [PlaceResult]?
    }

    func nearest(to c: CLLocationCoordinate2D, radius: Double) async throws -> PlaceCandidate? {
        guard let url = URL(string: "https://places.googleapis.com/v1/places:searchNearby") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue("places.displayName,places.location,places.primaryType", forHTTPHeaderField: "X-Goog-FieldMask")
        let body: [String: Any] = [
            "maxResultCount": 5,
            "rankPreference": "DISTANCE",
            "locationRestriction": ["circle": ["center": ["latitude": c.latitude, "longitude": c.longitude],
                                               "radius": radius]],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let first = decoded.places?.first, let name = first.displayName?.text else { return nil }
        let coordinate = first.location.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } ?? c
        return PlaceCandidate(name: name, category: first.primaryType, coordinate: coordinate, source: "google",
                              locality: nil)
    }
}

/// The optional Google key lives in the Keychain on this device only. It is never in the code or the repo.
enum KeychainStore {
    private static let service = "app.contour.keys"
    private static let googleAccount = "google-places"

    static var googlePlacesKey: String? {
        get { read(googleAccount) }
        set { write(newValue, account: googleAccount) }
    }

    private static func read(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ value: String?, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
