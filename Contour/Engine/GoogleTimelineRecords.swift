import Foundation

/// Decodes one record at a time from each verified Google export shape.
struct GoogleTimelineRecordReader {
    private typealias Object = [String: Any]
    private typealias Visit = GoogleTimelineData.Visit
    private typealias Activity = GoogleTimelineData.Activity
    private typealias PathPoint = GoogleTimelineData.PathPoint

    private var output = GoogleTimelineData()
    private var hasRecognition = false
    private var recognitionDistances: [Double] = []
    private var profileLabels: [String: String] = [:]

    private struct Guess {
        var type: String
        var probability: Double?
    }

    mutating func consume(_ section: GoogleJSONScanner.Section, _ value: Any?) {
        guard let record = value as? Object else {
            output.warningCount += 1
            return
        }
        let valid: Bool
        switch section {
        case .semanticSegments, .ios:
            valid = deviceSegment(record)
        case .rawSignals:
            valid = rawSignal(record)
        case .userLocationProfile:
            for place in record["frequentPlaces"] as? [Object] ?? [] {
                if let id = placeID(place), let label = place["label"] as? String {
                    profileLabels[id] = label
                }
            }
            valid = true
        case .locations:
            if let fix = fix(record, point: point(record), guess: recordGuess(record)) {
                output.rawFixes.append(fix)
                valid = true
            } else {
                valid = false
            }
        case .timelineObjects:
            valid = takeoutSegment(record)
        }
        if !valid { output.warningCount += 1 }
    }

    mutating func finish() -> GoogleTimelineData {
        for i in output.visits.indices {
            let visit = output.visits[i]
            if visit.semanticType == nil || visit.semanticType?.uppercased() == "UNKNOWN",
               let id = visit.placeID, let label = profileLabels[id] {
                output.visits[i].semanticType = label
            }
        }
        return output
    }

    /// A second pass joins unordered motion readings to fixes without keeping all readings in memory.
    mutating func prepareRecognition() -> Bool {
        guard hasRecognition, !output.rawFixes.isEmpty else { return false }
        output.rawFixes.sort { $0.timestamp < $1.timestamp }
        recognitionDistances = output.rawFixes.map { $0.motion == .unknown ? .infinity : -1 }
        return true
    }

    mutating func consumeRecognition(_ value: Any?) {
        guard let record = value as? Object,
              let activity = (record["activityRecord"] ?? record["activityRecognition"]) as? Object,
              let time = timestamp(activity) ?? timestamp(record),
              let guess = strongest(guesses(activity["probableActivities"] ?? activity["activities"]
                                            ?? activity["activity"], confidenceIsPercent: false)
                                    + guesses(activity["topCandidate"] ?? activity, confidenceIsPercent: false))
        else { return }

        let earliest = time.addingTimeInterval(-30)
        var low = 0
        var high = output.rawFixes.count
        while low < high {
            let mid = low + (high - low) / 2
            if output.rawFixes[mid].timestamp < earliest { low = mid + 1 } else { high = mid }
        }
        let hint = motion(guess.type)
        let confidence = guess.probability ?? 0
        let latest = time.addingTimeInterval(30)
        for i in low..<output.rawFixes.count {
            let fixTime = output.rawFixes[i].timestamp
            if fixTime > latest { break }
            let distance = abs(fixTime.timeIntervalSince(time))
            if distance < recognitionDistances[i] ||
                (distance == recognitionDistances[i] && confidence > output.rawFixes[i].motionConfidence) {
                recognitionDistances[i] = distance
                output.rawFixes[i].motion = hint
                output.rawFixes[i].motionConfidence = confidence
            }
        }
    }

    private mutating func deviceSegment(_ record: Object) -> Bool {
        if record["timelineMemory"] is Object { return true }
        guard let start = date(record["startTime"]), let end = date(record["endTime"]), start <= end else {
            return false
        }
        if let visit = record["visit"] as? Object {
            guard let candidate = visit["topCandidate"] as? Object,
                  let center = point(candidate["placeLocation"]) else { return false }
            let location = candidate["placeLocation"] as? Object ?? [:]
            output.visits.append(Visit(
                start: start, end: end, center: center,
                probability: probability(visit["probability"]) ?? probability(candidate["probability"]),
                placeID: placeID(candidate) ?? placeID(location),
                name: candidate["name"] as? String ?? location["name"] as? String,
                address: candidate["address"] as? String ?? location["address"] as? String,
                semanticType: candidate["semanticType"] as? String ?? location["semanticType"] as? String
            ))
            return true
        }
        if let activity = record["activity"] as? Object {
            let candidate = activity["topCandidate"] as? Object ?? [:]
            let type = candidate["type"] as? String
            let path = pathPoints(record["timelinePath"] ?? activity["timelinePath"], start: start)
            let transit = activity["transitPath"] as? Object ?? [:]
            output.activities.append(Activity(
                start: start, end: end,
                startPoint: point(activity["start"]) ?? path.first?.point,
                endPoint: point(activity["end"]) ?? path.last?.point,
                distance: nonnegative(activity["distanceMeters"]),
                mode: type.flatMap { GoogleTimelineParser.mode(forGoogleType: $0) },
                rawType: type, probability: probability(candidate["probability"]), path: path,
                transitLineName: transit["name"] as? String,
                transitLineColor: transit["hexRgbColor"] as? String
            ))
            return true
        }
        if let path = record["timelinePath"] {
            let points = pathPoints(path, start: start)
            guard !points.isEmpty else { return false }
            output.paths.append(.init(start: start, end: end, points: points))
            return true
        }
        return false
    }

    private mutating func takeoutSegment(_ record: Object) -> Bool {
        guard let segment = (record["placeVisit"] ?? record["activitySegment"]) as? Object,
              let duration = segment["duration"] as? Object,
              let start = date(duration["startTimestamp"]) ?? milliseconds(duration["startTimestampMs"]),
              let end = date(duration["endTimestamp"]) ?? milliseconds(duration["endTimestampMs"]),
              start <= end else { return false }

        if record["placeVisit"] != nil {
            let primary = segment["location"] as? Object
            let candidates = segment["otherCandidateLocations"] as? [Object] ?? []
            guard let location = ([primary].compactMap { $0 } + candidates).first(where: { point($0) != nil }),
                  let center = point(location) else { return false }
            output.visits.append(Visit(
                start: start, end: end, center: center,
                probability: percent(segment["visitConfidence"]) ?? percent(segment["locationConfidence"])
                    ?? percent(location["calibratedProbability"]) ?? percent(location["locationConfidence"]),
                placeID: placeID(location), name: location["name"] as? String,
                address: location["address"] as? String,
                semanticType: location["semanticType"] as? String
            ))
            return true
        }

        let transit = segment["transitPath"] as? Object ?? [:]
        let simplified = segment["simplifiedRawPath"] as? Object
        let waypoint = segment["waypointPath"] as? Object
        var path = pathPoints(simplified?["points"], start: start)
        if path.isEmpty { path = pathPoints(waypoint?["waypoints"], start: start) }
        if path.isEmpty { path = pathPoints(transit["transitStops"], start: start) }

        let guesses = (segment["activities"] as? [Any] ?? []).compactMap { value -> Guess? in
            guard let candidate = value as? Object, let type = candidate["activityType"] as? String else { return nil }
            return Guess(type: type, probability: percent(candidate["probability"]))
        }
        let type = segment["activityType"] as? String ?? strongest(guesses)?.type
        let candidate = type.flatMap { type in
            strongest(guesses.filter {
                GoogleTimelineParser.normalizedType($0.type) == GoogleTimelineParser.normalizedType(type)
            })
        }
        output.activities.append(Activity(
            start: start, end: end,
            startPoint: point(segment["startLocation"]) ?? path.first?.point,
            endPoint: point(segment["endLocation"]) ?? path.last?.point,
            distance: nonnegative(segment["distance"]) ?? nonnegative(simplified?["distanceMeters"])
                ?? nonnegative(waypoint?["distanceMeters"]) ?? nonnegative(transit["distanceMeters"]),
            mode: type.flatMap { GoogleTimelineParser.mode(forGoogleType: $0) },
            rawType: type, probability: candidate?.probability, path: path,
            transitLineName: transit["name"] as? String,
            transitLineColor: transit["hexRgbColor"] as? String
        ))
        return true
    }

    private mutating func pathPoints(_ value: Any?, start: Date) -> [PathPoint] {
        guard let value else { return [] }
        guard let points = value as? [Any] else {
            output.warningCount += 1
            return []
        }
        return points.compactMap { value in
            guard let entry = value as? Object, let coordinate = point(entry["point"]) ?? point(entry) else {
                output.warningCount += 1
                return nil
            }
            let offset = number(entry["durationMinutesOffsetFromStartTime"]).flatMap { minutes -> Date? in
                guard minutes >= 0 else { return nil }
                return boundedDate(start.timeIntervalSince1970 + minutes * 60)
            }
            let time = date(entry["time"]) ?? timestamp(entry) ?? offset
            return PathPoint(point: coordinate, time: time, accuracy: accuracy(entry["accuracyMeters"]))
        }
    }

    private mutating func rawSignal(_ record: Object) -> Bool {
        if let position = record["position"] as? Object {
            guard let fix = fix(position, point: point(position), guess: recordGuess(position)) else { return false }
            output.rawFixes.append(fix)
            return true
        }
        if (record["activityRecord"] ?? record["activityRecognition"]) is Object {
            hasRecognition = true
            return true
        }
        return record["wifiScan"] != nil
    }

    private func accuracy(_ value: Any?) -> Double? {
        nonnegative(value).flatMap { $0 <= 100_000 ? $0 : nil }
    }

    private func fix(_ record: Object, point: GeoPoint?, guess: Guess?) -> GeoSample? {
        guard let point, let time = timestamp(record) else { return nil }
        let course = nonnegative(record["heading"] ?? record["bearingDegrees"])
        return GeoSample(
            timestamp: time, latitude: point.latitude, longitude: point.longitude,
            altitude: number(record["altitude"] ?? record["altitudeMeters"]).flatMap { (-12_000...25_000).contains($0) ? $0 : nil } ?? 0,
            horizontalAccuracy: accuracy(record["accuracy"] ?? record["accuracyMeters"]) ?? 50,
            verticalAccuracy: accuracy(record["verticalAccuracy"] ?? record["verticalAccuracyMeters"]) ?? 10,
            speed: nonnegative(record["velocity"] ?? record["speedMetersPerSecond"]).flatMap { $0 <= 400 ? $0 : nil } ?? -1,
            course: course.flatMap { $0 < 360 ? $0 : nil } ?? -1,
            motion: guess.map { motion($0.type) } ?? .unknown, motionConfidence: guess?.probability ?? 0
        )
    }

    private func recordGuess(_ record: Object) -> Guess? {
        guard let values = record["activity"] ?? record["activities"] else { return nil }
        let entries = values as? [Any] ?? [values]
        let candidates = entries.compactMap { entry -> (Date?, Guess)? in
            guard let entry = entry as? Object,
                  let guess = strongest(guesses(entry["activity"] ?? entry["activities"] ?? entry)) else { return nil }
            return (timestamp(entry), guess)
        }
        guard let time = timestamp(record) else { return strongest(candidates.map { $0.1 }) }
        return candidates.min {
            let a = $0.0.map { abs($0.timeIntervalSince(time)) } ?? .infinity
            let b = $1.0.map { abs($0.timeIntervalSince(time)) } ?? .infinity
            if a == b { return ($0.1.probability ?? 0) > ($1.1.probability ?? 0) }
            return a < b
        }?.1
    }

    private func guesses(_ value: Any?, confidenceIsPercent: Bool = true) -> [Guess] {
        guard let value else { return [] }
        let entries = value as? [Any] ?? [value]
        return entries.compactMap { entry in
            guard let entry = entry as? Object,
                  let type = (entry["type"] ?? entry["activityType"]) as? String else { return nil }
            let confidence = confidenceIsPercent ? percent(entry["confidence"]) : probability(entry["confidence"])
            return Guess(type: type, probability: confidence ?? probability(entry["probability"]))
        }
    }

    private func strongest(_ guesses: [Guess]) -> Guess? {
        guesses.max { ($0.probability ?? 0) < ($1.probability ?? 0) }
    }

    private func motion(_ type: String) -> MotionHint {
        if GoogleTimelineParser.normalizedType(type) == "STILL" { return .stationary }
        switch GoogleTimelineParser.mode(forGoogleType: type) {
        case .walking: return .walking
        case .running: return .running
        case .cycling: return .cycling
        case .driving, .bus, .train, .subway: return .automotive
        default: return .unknown
        }
    }

    private func placeID(_ object: Object) -> String? {
        (object["placeId"] ?? object["placeID"]) as? String
    }

    private func point(_ value: Any?) -> GeoPoint? {
        if let object = value as? Object {
            if let coordinate = (object["latLng"] ?? object["LatLng"]) as? String { return point(coordinate) }
            guard let latitude = number(object["latitudeE7"] ?? object["latE7"]),
                  let longitude = number(object["longitudeE7"] ?? object["lngE7"]) else { return nil }
            return validPoint(unwrappedE7(latitude), unwrappedE7(longitude))
        }
        guard let coordinate = value as? String else { return nil }
        var text = coordinate.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("geo:") { text.removeFirst(4) }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              let latitude = number(parts[0].replacingOccurrences(of: "°", with: "")),
              let longitude = number(parts[1].replacingOccurrences(of: "°", with: "")) else { return nil }
        return validPoint(latitude, longitude)
    }

    private func unwrappedE7(_ value: Double) -> Double {
        (value > 1_800_000_000 ? value - 4_294_967_296 : value) / 10_000_000
    }

    private func validPoint(_ latitude: Double, _ longitude: Double) -> GeoPoint? {
        guard abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        return GeoPoint(latitude, longitude)
    }

    private func timestamp(_ object: Object) -> Date? {
        date(object["timestamp"]) ?? milliseconds(object["timestampMs"])
    }

    private func date(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains("."))
        return try? style.parse(text)
    }

    private func milliseconds(_ value: Any?) -> Date? {
        number(value).flatMap { boundedDate($0 / 1_000) }
    }

    private func boundedDate(_ seconds: Double) -> Date? {
        guard (-62_135_596_800...253_402_300_799).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    private func number(_ value: Any?) -> Double? {
        let result: Double?
        if let string = value as? String {
            result = Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let n = value as? NSNumber, n !== NSNumber(value: true), n !== NSNumber(value: false) {
            result = n.doubleValue
        } else {
            return nil
        }
        return result.flatMap { $0.isFinite ? $0 : nil }
    }

    private func nonnegative(_ value: Any?) -> Double? {
        number(value).flatMap { $0 >= 0 ? $0 : nil }
    }

    private func probability(_ value: Any?) -> Double? {
        nonnegative(value).map { min(1, $0 > 1 ? $0 / 100 : $0) }
    }

    private func percent(_ value: Any?) -> Double? {
        nonnegative(value).map { min(1, $0 / 100) }
    }
}
