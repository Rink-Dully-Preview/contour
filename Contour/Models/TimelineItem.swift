import CoreLocation
import Foundation
import SwiftData

/// One stretch of the day: a stationary Visit or a moving Trip.
@Model
final class TimelineItem {
    #Index<TimelineItem>([\.startDate], [\.endDate])

    @Attribute(.unique) var id: UUID = UUID()
    var kindRaw: String = SegmentDraft.Kind.trip.rawValue
    var modeRaw: String = TransportMode.unknown.rawValue
    var startDate: Date = Date()
    var endDate: Date = Date()
    /// A name the person typed for this one item (renaming a visit names its place instead).
    var customTitle: String?
    /// "Gondola" or "Chairlift" for lift rides.
    var detail: String?
    /// "google" for items imported from Google Timeline; nil for Contour's own recordings.
    var importSource: String?
    var latitude: Double = 0
    var longitude: Double = 0
    var radius: Double = 0
    var leadInLatitude: Double?
    var leadInLongitude: Double?
    var leadOutLatitude: Double?
    var leadOutLongitude: Double?
    var distance: Double = 0
    var elevationGain: Double = 0
    var elevationLoss: Double = 0
    var maxSpeed: Double = 0
    var averageSpeed: Double = 0
    var minAltitude: Double = 0
    var maxAltitude: Double = 0
    var confidence: Double = 0
    /// Closed items are final: the recorder no longer re-segments them.
    var isClosed: Bool = false
    /// Edited by hand (renamed, merged, split, mode fixed). Never rebuilt automatically.
    var isUserEdited: Bool = false
    var steps: Int?
    var heartRateAverage: Double?
    var heartRateMax: Double?
    var activeEnergy: Double?
    var flightsClimbed: Int?
    var healthFetchedAt: Date?
    var photoIDs: [String] = []
    var photosFetchedAt: Date?
    /// Part of the line crosses a silence with no fixes (drawn dashed). `estimatedDistance` is the share of
    /// `distance` that crosses those silences, so charts can leave it out of measured numbers.
    var hasEstimatedSegments: Bool = false
    var estimatedDistance: Double = 0
    /// The line or route taken ("Odakyu Line"), when the bundled transit index matched it confidently.
    var routeName: String?
    var routeConfidence: Double = 0
    /// The decoder's other likely modes for this trip, best first (raw values), for the one-tap mode strip.
    var modeCandidatesRaw: [String] = []
    /// Why this visit has no name yet ("No Google key", "Google: HTTP 403", "No results nearby"), for Settings
    /// and the item detail. Cleared when a name is found.
    var namingFailure: String?
    var namingAttempts: Int = 0
    var namingAttemptedAt: Date?
    var place: Place?
    @Relationship(deleteRule: .nullify, inverse: \LocationSample.item)
    var samples: [LocationSample] = []

    init(kind: SegmentDraft.Kind, mode: TransportMode, start: Date, end: Date, center: GeoPoint, radius: Double = 0) {
        id = UUID()
        kindRaw = kind.rawValue
        modeRaw = mode.rawValue
        startDate = start
        endDate = end
        latitude = center.latitude
        longitude = center.longitude
        self.radius = radius
    }

    var kind: SegmentDraft.Kind {
        get { SegmentDraft.Kind(rawValue: kindRaw) ?? .trip }
        set { kindRaw = newValue.rawValue }
    }

    var mode: TransportMode {
        get { TransportMode(rawValue: modeRaw) ?? .unknown }
        set { modeRaw = newValue.rawValue }
    }

    var isVisit: Bool { kindRaw == SegmentDraft.Kind.visit.rawValue }
    var isTrip: Bool { !isVisit }
    var duration: TimeInterval { max(0, endDate.timeIntervalSince(startDate)) }
    var center: GeoPoint { GeoPoint(latitude, longitude) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    var leadIn: GeoPoint? {
        guard let a = leadInLatitude, let b = leadInLongitude else { return nil }
        return GeoPoint(a, b)
    }

    var leadOut: GeoPoint? {
        guard let a = leadOutLatitude, let b = leadOutLongitude else { return nil }
        return GeoPoint(a, b)
    }

    var title: String {
        if let t = customTitle, !t.isEmpty { return t }
        if isVisit { return place?.name ?? "Unknown place" }
        if mode == .lift, let d = detail { return d }
        if let line = routeName, !line.isEmpty, mode.isTransit { return "\(mode.title) · \(line)" }
        return mode.title
    }

    /// The decoder's ranked alternatives, best first.
    var modeCandidates: [TransportMode] { modeCandidatesRaw.compactMap(TransportMode.init(rawValue:)) }

    /// Up to six modes for the one-tap strip: the current mode, the decoder's alternatives, then common ones.
    /// `.unknown` is always offered last (shown as "?").
    var quickModes: [TransportMode] {
        TransportMode.quickPicks(current: mode, candidates: modeCandidates)
    }

    var sortedSamples: [LocationSample] { samples.sorted { $0.timestamp < $1.timestamp } }

    var stats: ItemStats {
        get {
            ItemStats(distance: distance, duration: duration, elevationGain: elevationGain,
                      elevationLoss: elevationLoss, maxSpeed: maxSpeed, averageSpeed: averageSpeed,
                      minAltitude: minAltitude, maxAltitude: maxAltitude)
        }
        set {
            distance = newValue.distance
            elevationGain = newValue.elevationGain
            elevationLoss = newValue.elevationLoss
            maxSpeed = newValue.maxSpeed
            averageSpeed = newValue.averageSpeed
            minAltitude = newValue.minAltitude
            maxAltitude = newValue.maxAltitude
        }
    }

    /// Takes everything but the samples from a segmenter draft.
    func apply(_ d: SegmentDraft) {
        kind = d.kind
        mode = d.mode
        startDate = d.start
        endDate = d.end
        latitude = d.center.latitude
        longitude = d.center.longitude
        radius = d.radius
        confidence = d.confidence
        detail = d.detail
        hasEstimatedSegments = d.hasEstimatedSegments
        estimatedDistance = d.estimatedDistance
        routeName = d.routeName
        routeConfidence = d.routeConfidence
        modeCandidatesRaw = d.modeCandidates.map(\.rawValue)
        leadInLatitude = d.leadIn?.latitude
        leadInLongitude = d.leadIn?.longitude
        leadOutLatitude = d.leadOut?.latitude
        leadOutLongitude = d.leadOut?.longitude
        stats = d.stats
    }

    /// Recomputes centre, radius and numbers from the samples it owns (after an edit).
    func recomputeStats(leadIn: GeoPoint?) {
        let geo = sortedSamples.map(\.geoSample)
        if isVisit {
            if !geo.isEmpty {
                let c = Geo.weightedCentroid(geo)
                latitude = c.latitude
                longitude = c.longitude
                radius = Stats.clamp(Geo.radius(of: geo.map(\.point), around: c), 15, 250)
            }
            stats = ItemStats.compute(samples: geo, start: startDate, end: endDate, isVisit: true)
        } else {
            stats = ItemStats.compute(samples: geo, start: startDate, end: endDate, leadIn: leadIn, leadOut: self.leadOut)
            var pts = geo.map(\.point)
            if let l = leadIn { pts.insert(l, at: 0) }
            if let mid = Geo.point(along: pts, at: 0.5) {
                latitude = mid.latitude
                longitude = mid.longitude
            }
            leadInLatitude = leadIn?.latitude
            leadInLongitude = leadIn?.longitude
        }
    }
}
