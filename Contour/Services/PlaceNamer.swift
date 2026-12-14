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

/// What naming a place came to: a name, or why there is none (shown in the item detail and Settings → Debug,
/// so an "Unknown place" can be diagnosed).
struct NamingResult: Equatable {
    var candidate: PlaceCandidate?
    var failure: String?
}

/// Names stops. Free by default: Apple's MapKit points of interest, then a reverse geocode for an address-style
/// name. If the person adds their own Google Places API key in Settings, Google's nearby search is tried first.
/// Successes are cached by ~100 m cell; failures are never cached, so the next visit, the next foreground or
/// the background retry asks again.
@MainActor
final class PlaceNamer {
    struct LogEntry: Identifiable, Equatable {
        let id = UUID()
        let date: Date
        let message: String
    }

    private var cache: [String: PlaceCandidate] = [:]
    /// The latest naming problems, newest first (at most 40), for Settings → Debug.
    private(set) var log: [LogEntry] = []

    func name(for center: GeoPoint, radius: Double) async -> NamingResult {
        let key = RouteMemory.cell(center)
        if let hit = cache[key] { return NamingResult(candidate: hit) }
        let coordinate = CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)
        var reasons: [String] = []
        var result: PlaceCandidate?
        if let apiKey = KeychainStore.googlePlacesKey, !apiKey.isEmpty {
            // The cluster's own size plus a margin: a large building's centre can be well away from its entrance.
            let reach = Stats.clamp(radius + 60, 50, 300)
            switch await GooglePlacesClient(apiKey: apiKey).nearest(to: coordinate, radius: reach) {
            case .success(let found?): result = found
            case .success(nil): reasons.append("Google: no places within \(Int(reach)) m")
            case .failure(let error): reasons.append("Google: \(error.summary)")
            }
        } else {
            reasons.append("no Google key")
        }
        if result == nil {
            result = await pointOfInterest(near: coordinate, radius: radius)
            if result == nil { reasons.append("Apple Maps: no point of interest") }
        }
        if result == nil {
            result = await reverseGeocode(coordinate)
            if result == nil { reasons.append("no address") }
        }
        if var found = result {
            found.name = PlaceNames.clean(found.name)
            guard !found.name.isEmpty else { return fail("empty name") }
            cache[key] = found
            return NamingResult(candidate: found)
        }
        return fail(reasons.joined(separator: " · "))
    }

    private func fail(_ reason: String) -> NamingResult {
        log.insert(LogEntry(date: Date(), message: reason), at: 0)
        if log.count > 40 { log.removeLast(log.count - 40) }
        return NamingResult(candidate: nil, failure: reason)
    }

    private func pointOfInterest(near c: CLLocationCoordinate2D, radius: Double) async -> PlaceCandidate? {
        let request = MKLocalPointsOfInterestRequest(center: c, radius: Stats.clamp(radius * 1.5, 50, 200))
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
        let base = mark.areasOfInterest?.first ?? (street.isEmpty ? nil : street) ?? mark.subLocality ?? mark.name
        guard let n = base, !n.isEmpty else { return nil }
        // "Street, district" rather than a bare street, so two addresses in different places read apart.
        let district = mark.subLocality ?? mark.locality
        let name = mark.areasOfInterest?.first != nil || district == nil || n == district ? n : "\(n), \(district!)"
        return PlaceCandidate(name: name, category: nil, coordinate: c, source: "geocoder",
                              locality: mark.locality ?? mark.subAdministrativeArea)
    }
}

/// Why a Google Places request gave no name.
enum GooglePlacesError: Error, Equatable {
    case http(Int, String?)
    case network(String)
    case unreadable

    var summary: String {
        switch self {
        case .http(429, _): return "quota exceeded (HTTP 429)"
        case .http(403, let status): return "key refused (HTTP 403\(status.map { ", \($0)" } ?? "")); is Places API (New) enabled?"
        case .http(let code, let status): return "HTTP \(code)\(status.map { " \($0)" } ?? "")"
        case .network(let message): return "network: \(message)"
        case .unreadable: return "unexpected response"
        }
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

    private struct ErrorResponse: Decodable {
        struct Body: Decodable { let status: String? }
        let error: Body?
    }

    /// The nearest named place within `radius` metres (Google ranks by distance), or nil when there is none.
    func nearest(to c: CLLocationCoordinate2D, radius: Double) async -> Result<PlaceCandidate?, GooglePlacesError> {
        guard let url = URL(string: "https://places.googleapis.com/v1/places:searchNearby") else { return .failure(.unreadable) }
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
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let reason = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error?.status
            return .failure(.http(status, reason))
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return .failure(.unreadable) }
        // The first result with a name: Google's own display name and casing.
        guard let first = decoded.places?.first(where: { !($0.displayName?.text ?? "").isEmpty }),
              let name = first.displayName?.text else { return .success(nil) }
        let coordinate = first.location.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) } ?? c
        return .success(PlaceCandidate(name: name, category: first.primaryType, coordinate: coordinate, source: "google",
                                       locality: nil))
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
