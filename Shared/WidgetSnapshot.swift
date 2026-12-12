import Foundation

/// What the widget shows. The app writes it to the shared App Group; the widget only reads it.
struct WidgetSnapshot: Codable, Equatable {
    var placeName: String?
    /// Nil while at a place.
    var modeRaw: String?
    var since: Date
    var todayDistance: Double
    var todayVisits: Int
    var isTracking: Bool
    var updated: Date

    var mode: TransportMode? { modeRaw.flatMap(TransportMode.init(rawValue:)) }

    var headline: String {
        if let m = mode { return m.liveTitle }
        return placeName ?? "Somewhere new"
    }

    /// Same content, ignoring when it was written.
    func sameContent(as other: WidgetSnapshot) -> Bool {
        var a = self, b = other
        a.updated = .distantPast
        b.updated = .distantPast
        return a == b
    }

    static let placeholder = WidgetSnapshot(placeName: "Yoyogi Park", modeRaw: nil,
                                            since: Date().addingTimeInterval(-3_900), todayDistance: 6_400,
                                            todayVisits: 3, isTracking: true, updated: Date())
}

enum WidgetStore {
    static let key = "contour.widget.snapshot"
    static let widgetKind = "ContourNowWidget"

    static var appGroup: String? {
        Bundle.main.object(forInfoDictionaryKey: "ContourAppGroup") as? String
    }

    static var defaults: UserDefaults? {
        guard let group = appGroup, !group.isEmpty, !group.contains("$(") else { return nil }
        return UserDefaults(suiteName: group)
    }

    static func load() -> WidgetSnapshot? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    static func save(_ snapshot: WidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: key)
    }
}
