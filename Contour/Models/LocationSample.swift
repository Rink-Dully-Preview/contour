import CoreLocation
import Foundation
import SwiftData

/// One filtered location fix, stored on the device.
@Model
final class LocationSample {
    #Index<LocationSample>([\.timestamp])

    var timestamp: Date = Date()
    var latitude: Double = 0
    var longitude: Double = 0
    var altitude: Double = 0
    var horizontalAccuracy: Double = 0
    var verticalAccuracy: Double = 0
    var speed: Double = -1
    var course: Double = -1
    var motionRaw: String = MotionHint.unknown.rawValue
    var motionConfidence: Double = 0
    var item: TimelineItem?

    init(_ s: GeoSample) {
        timestamp = s.timestamp
        latitude = s.latitude
        longitude = s.longitude
        altitude = s.altitude
        horizontalAccuracy = s.horizontalAccuracy
        verticalAccuracy = s.verticalAccuracy
        speed = s.speed
        course = s.course
        motionRaw = s.motion.rawValue
        motionConfidence = s.motionConfidence
    }

    var geoSample: GeoSample {
        GeoSample(timestamp: timestamp, latitude: latitude, longitude: longitude, altitude: altitude,
                  horizontalAccuracy: horizontalAccuracy, verticalAccuracy: verticalAccuracy, speed: speed,
                  course: course, motion: MotionHint(rawValue: motionRaw) ?? .unknown,
                  motionConfidence: motionConfidence)
    }

    var point: GeoPoint { GeoPoint(latitude, longitude) }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
