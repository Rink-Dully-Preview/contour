import CoreLocation
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit
import os

/// Owns the store and wires the sensors to the timeline. One per app.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    private(set) var storageError: String?
    private var openedStore: ModelContainer?
    // The timeline hierarchy is mounted only after opening a store.
    var container: ModelContainer { openedStore! }
    private(set) var isDemo: Bool
    /// Changes when the store is swapped (demo on/off) so the UI rebuilds against the new store.
    private(set) var storeID = UUID()
    private(set) var fog: FogStore
    var live = LiveStatus()
    /// The newest filtered fix, for "distance from here" (nil until a fix arrives while recording).
    private(set) var lastFix: GeoPoint?
    var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var reducedAccuracy = false
    @ObservationIgnored private var requestedPrecision = false
    var photosAuthorized = PhotoMatcher.isAuthorized
    var healthConnected = UserDefaults.standard.bool(forKey: AppSettings.healthRequested)
    private(set) var trackingEnabled: Bool
    /// True while demo days are still being built and written (a few seconds; the UI shows a note meanwhile).
    private(set) var demoLoading = false
    @ObservationIgnored private var demoGeneration = 0
    /// Screenshot automation: which screen to open (see scripts/screenshots.sh).
    let launchScreen: String?

    let location = LocationEngine()
    let motion = MotionEngine()
    let namer = PlaceNamer()
    let importer = TimelineImporter()
    let photos = PhotoMatcher()
    let health = HealthService()
    let stations = TransitStationIndex()
    @ObservationIgnored private(set) var learner: PlaceLearner!
    @ObservationIgnored private(set) var recorder: TimelineRecorder!
    @ObservationIgnored private(set) var exporter: Exporter!
    @ObservationIgnored private(set) var routes: RouteMemoryStore!
    @ObservationIgnored private var filter = KalmanFilter2D()
    private let log = Logger(subsystem: "app.contour", category: "app")

    private init() {
        let defaults = UserDefaults.standard
        // Only screenshot automation may opt into demo on launch.
        let demo = ProcessInfo.processInfo.arguments.contains("-ContourDemo") && defaults.bool(forKey: AppSettings.demoMode)
        defaults.removeObject(forKey: AppSettings.demoMode)
        isDemo = demo
        launchScreen = defaults.string(forKey: AppSettings.screen)
        trackingEnabled = defaults.object(forKey: AppSettings.trackingEnabled) as? Bool ?? false
        fog = FogStore(persistent: !demo)
        openStore(demo: demo)
        wire()
    }

    private func openStore(demo: Bool) {
        do {
            let store = try ContourStore.makeContainer(inMemory: demo)
            openedStore = store
            storageError = nil
            isDemo = demo
            learner = PlaceLearner(context: store.mainContext)
            recorder = TimelineRecorder(context: store.mainContext, learner: learner)
            exporter = Exporter(context: store.mainContext)
            routes = RouteMemoryStore(context: store.mainContext)
            contextSnapshot = nil
            configureRecorder()
            storeID = UUID()
            if demo { loadDemo() }
        } catch {
            storageError = error.localizedDescription
            log.error("Could not open timeline store")
        }
    }

    func retryStorage() {
        openStore(demo: false)
        guard storageError == nil else { return }
        fog = FogStore(persistent: true)
        startTimeline()
        sceneBecameActive()
    }

    var context: ModelContext { container.mainContext }
    var editor: TimelineEditor { TimelineEditor(context: context, learner: learner, routes: routes) }

    private func wire() {
        location.onLocations = { [weak self] locations in self?.handle(locations) }
        location.onVisit = { [weak self] visit in self?.recorder.ingest(visit: visit) }
        location.onAuthorizationChange = { [weak self] _ in self?.updatePermission() }
        location.onPowerStateChange = { [weak self] state in self?.live.powerState = state }
        location.isNearTransit = { [weak self] point in self?.isNearStation(point) ?? false }
        motion.onActivityChange = { [weak self] hint in
            guard let self else { return }
            self.location.motionChanged(hint, confidence: self.motion.confidence)
        }
        authorization = location.authorization
    }

    private struct ContextSnapshot {
        let context: ClassifierContext
        let stations: Int
        let routes: Int
        let built: Date
        /// The recorder's own: its passes reuse what the last one decoded (EP-15).
        let decoderCache = ModeDecoder.Cache()
    }
    @ObservationIgnored private var contextSnapshot: ContextSnapshot?

    /// What the classifier knows besides the fixes: MapKit stations seen so far, the bundled rail network
    /// (corridors, stations, line names) and the routes the person corrected.
    ///
    /// Built once and kept until the stations or the remembered routes change, or for an hour at most: the
    /// routes' fade is measured from when it was built (their half-life is 180 days, so an hour is invisible).
    func classifierContext() -> ClassifierContext {
        snapshot().context
    }

    private func snapshot() -> ContextSnapshot {
        let now = Date()
        if let s = contextSnapshot, s.stations == stations.revision, s.routes == routes.revision,
           now.timeIntervalSince(s.built) < 3_600 {
            return s
        }
        var context = stations.classifierContext()
        context.transit = TransitNetwork.bundled
        context = context.with(memory: routes.memory(), now: now)
        let s = ContextSnapshot(context: context, stations: stations.revision, routes: routes.revision, built: now)
        contextSnapshot = s
        return s
    }

    /// The power policy's question on every fix (HY-23): only the stations, from MapKit or the bundled network.
    private func isNearStation(_ point: GeoPoint) -> Bool {
        let meters = [stations.distance(to: point), TransitNetwork.bundled.stationDistance(point)].compactMap { $0 }
        return meters.contains { $0 <= 250 }
    }

    private func configureRecorder() {
        recorder.classifierContext = { [weak self] in
            guard let self else { return ClassifierContext() }
            let s = self.snapshot()
            var context = s.context
            context.decoderCache = s.decoderCache
            return context
        }
        recorder.onLive = { [weak self] status in
            guard let self else { return }
            var next = status
            self.editor.applyOpenModes(to: &next)
            next.powerState = self.live.powerState
            next.isTracking = self.live.isTracking
            self.live = next
            self.publishWidget()
        }
        recorder.onItemsClosed = { [weak self] items in
            guard let self else { return }
            Task { await self.enrich(items) }
        }
        recorder.onExplored = { [weak self] samples in self?.fog.reveal(samples) }
    }

    // MARK: Lifecycle

    func bootstrap() {
        BackgroundRefresh.register { [weak self] in self?.backgroundRefresh() }
        // Decode the bundled rail network off the main thread before the first trip needs it.
        Task.detached(priority: .utility) { _ = TransitNetwork.bundled }
        startTimeline()
    }

    private func startTimeline() {
        guard storageError == nil else { return }
        if !isDemo && !UserDefaults.standard.bool(forKey: "ContourRepairedGhostsV2") {
            // Older builds could store 0 s / 0 m trips and split stays; fold them once, quietly.
            editor.repairGhosts(from: Date().addingTimeInterval(-60 * 86_400), to: Date())
            UserDefaults.standard.set(true, forKey: "ContourRepairedGhostsV2")
        }
        if trackingEnabled && !isDemo { startSensors() }
        BackgroundRefresh.schedule()
    }

    func setTracking(_ on: Bool) {
        trackingEnabled = on
        UserDefaults.standard.set(on, forKey: AppSettings.trackingEnabled)
        if on && !isDemo { startSensors() } else { stopSensors() }
    }

    private func startSensors() {
        guard storageError == nil else { return }
        location.start()
        updatePermission()
    }

    private func updatePermission() {
        authorization = location.authorization
        reducedAccuracy = location.reducedAccuracy
        guard storageError == nil, !isDemo else { return }
        if location.isRunning { motion.start() } else { motion.stop() }
        if live.isTracking != location.isRunning {
            live.isTracking = location.isRunning
            publishWidget()
        }
        guard trackingEnabled, location.isAuthorized, UIApplication.shared.applicationState == .active else { return }
        if reducedAccuracy {
            if !requestedPrecision {
                requestedPrecision = true
                location.requestPrecision()
            }
        } else if authorization == .authorizedWhenInUse && !UserDefaults.standard.bool(forKey: "ContourAskedAlways") {
            UserDefaults.standard.set(true, forKey: "ContourAskedAlways")
            location.requestAuthorization()
        }
    }

    private func stopSensors() {
        location.stop()
        motion.stop()
        live.isTracking = false
        recorder.flushExplored()
        recorder.processTail()
    }

    func requestLocationAccess() { location.requestAuthorization() }

    func requestPhotos() async {
        photosAuthorized = await photos.requestAccess()
        if photosAuthorized { attachPhotos(recentDays: 14) }
    }

    func requestHealth() async {
        healthConnected = await health.requestAccess()
    }

    func sceneBecameActive() {
        // A store that could not open (most often a launch before the first unlock) is retried, not left closed.
        guard storageError == nil else { return retryStorage() }
        authorization = location.authorization
        photosAuthorized = PhotoMatcher.isAuthorized
        if !isDemo {
            location.resume()
            updatePermission()
            recorder.processTail()
            Task { await fog.resolveLocalities() }
            Task { await retryNaming() }
            retryHealth()
        }
    }

    func sceneEnteredBackground() {
        guard storageError == nil else { return }
        guard !isDemo else { return }
        recorder.flushExplored()
        recorder.flush()
        fog.save()
        if let exporter { Task { await exporter.runScheduledExportIfDue() } }
        BackgroundRefresh.schedule()
    }

    func backgroundRefresh() {
        guard storageError == nil else { return retryStorage() }
        guard !isDemo else { return }
        location.resume()
        updatePermission()
        recorder.flushExplored()
        recorder.processTail()
        if let exporter { Task { await exporter.runScheduledExportIfDue() } }
        fog.save()
        publishWidget()
    }

    // MARK: Demo

    func setDemo(_ on: Bool) {
        guard storageError == nil, !importer.isRunning, on != isDemo else { return }
        if on {
            stopSensors()
            recorder.flush()
            fog.save()
        }
        demoGeneration += 1
        demoLoading = false
        stations.seeded = []
        filter = KalmanFilter2D()
        openStore(demo: on)
        guard storageError == nil else { return }
        fog = FogStore(persistent: !on)
        if !on && trackingEnabled { startSensors() }
    }

    private func loadDemo() {
        demoGeneration += 1
        let generation = demoGeneration
        demoLoading = true
        Task { @MainActor in
            await DemoLoader.load(into: self)
            if generation == self.demoGeneration { self.demoLoading = false }
        }
    }

    /// The day the timeline opens on: today, or in demo mode the demo's opening day (it may still be loading).
    func initialDay() -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard isDemo else { return today }
        return calendar.date(byAdding: .day, value: -DemoLoader.openingDayOffset(for: launchScreen), to: today) ?? today
    }

    // MARK: Pipeline

    private func handle(_ locations: [CLLocation]) {
        for loc in locations where loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 1_000 {
            guard Date().timeIntervalSince(loc.timestamp) < 900 else { continue }
            let raw = GeoSample(timestamp: loc.timestamp, latitude: loc.coordinate.latitude,
                                longitude: loc.coordinate.longitude,
                                altitude: motion.fusedAltitude(gpsAltitude: loc.altitude,
                                                               verticalAccuracy: loc.verticalAccuracy),
                                horizontalAccuracy: loc.horizontalAccuracy, verticalAccuracy: loc.verticalAccuracy,
                                speed: loc.speed, course: loc.course, motion: motion.current,
                                motionConfidence: motion.confidence)
            let q = KalmanFilter2D.accelerationVariance(for: raw.motion, speed: max(0, raw.speed))
            guard let smooth = filter.process(raw, accelerationVariance: q) else { continue }
            location.observe(filtered: smooth)
            recorder.ingest(smooth)
            lastFix = smooth.point
            live.speed = max(0, smooth.speed)
            live.altitude = smooth.altitude
        }
    }

    /// A lookup can outlive a store swap or an item deletion.
    private func current(_ item: TimelineItem) -> Bool {
        storageError == nil && !isDemo && item.modelContext === context && !item.isDeleted
    }

    func enrich(_ items: [TimelineItem]) async {
        guard storageError == nil, !isDemo else { return }
        let destination = context
        for item in items {
            guard destination === context else { return }
            guard current(item) else { continue }
            if item.isVisit && item.place == nil {
                await name(item)
            }
            guard current(item) else { continue }
            if item.isTrip && item.mode.isMotorised {
                if let a = item.leadIn { await stations.prefetch(around: a) }
                guard current(item) else { continue }
                if let b = item.sortedSamples.last?.point { await stations.prefetch(around: b) }
            }
            guard current(item) else { continue }
            if PhotoMatcher.isAuthorized && item.photosFetchedAt == nil {
                item.photoIDs = photos.sortedNewestFirst(Array(Set(item.photoIDs + photos.assetIDs(for: item))))
                item.photosFetchedAt = Date()
            }
            if item.healthFetchedAt == nil { await refreshHealth(for: item) }
        }
        guard destination === context else { return }
        try? destination.save()
        fog.save()
    }

    /// At most this many lookups name an import's visits (each new place also claims the rest of its cluster).
    static let importNamingLookups = 300

    /// Names visits that matched no known place, in the given order, one lookup at a time. Each new place also
    /// claims later visits in its cluster, so a few hundred lookups name most of an imported history.
    func nameVisits(_ visits: [TimelineItem]) async {
        guard storageError == nil, !isDemo else { return }
        let destination = context
        var lookups = 0
        for item in visits {
            guard context === destination else { return }
            guard current(item), item.place == nil else { continue }
            if learner.attach(item) != nil { continue }
            guard lookups < Self.importNamingLookups else { break }
            lookups += 1
            await name(item)
            guard destination === context else { return }
            if lookups % 20 == 0 { try? destination.save() }
            try? await Task.sleep(for: .seconds(2))
        }
        if destination === context { try? destination.save() }
    }

    /// Names one unnamed visit: a known place first, then a lookup. A failure is recorded on the visit (shown
    /// in its detail) and retried later with a growing pause, instead of being forgotten.
    func name(_ item: TimelineItem) async {
        guard current(item), item.isVisit, item.place == nil else { return }
        if learner.attach(item) != nil {
            item.namingFailure = nil
            return
        }
        if let last = item.namingAttemptedAt, Date().timeIntervalSince(last) < 300 { return }
        item.namingAttemptedAt = Date()
        let result = await namer.name(for: item.center, radius: item.radius)
        guard current(item), item.place == nil, item.isVisit else { return }
        if !result.retryable { item.namingAttempts += 1 }
        if let candidate = result.candidate {
            learner.createPlace(for: item, name: candidate.name, category: candidate.category,
                                source: candidate.source, locality: candidate.locality)
            item.namingFailure = nil
        } else {
            item.namingFailure = result.failure
        }
    }

    /// Retry recent visits and older imports that already started naming, at most 20 per call, after a
    /// pause that doubles with every attempt (5 min, 10 min, … up to a day), five attempts at most.
    func retryNaming() async {
        guard storageError == nil, !isDemo, !retryingNames else { return }
        retryingNames = true
        defer { retryingNames = false }
        let destination = context
        let now = Date()
        let since = now.addingTimeInterval(-30 * 86_400)
        let visitRaw = SegmentDraft.Kind.visit.rawValue
        let descriptor = FetchDescriptor<TimelineItem>(predicate: #Predicate {
            $0.kindRaw == visitRaw && $0.isClosed == true && ($0.startDate > since || $0.namingFailure != nil)
        }, sortBy: [SortDescriptor(\.startDate, order: .reverse)])
        let due = ((try? context.fetch(descriptor)) ?? []).filter { item in
            guard item.place == nil, item.namingAttempts < 5 else { return false }
            let wait = min(86_400, 300 * pow(2, Double(item.namingAttempts)))
            return item.namingAttemptedAt.map { now.timeIntervalSince($0) >= wait } ?? true
        }
        for item in due.prefix(20) {
            guard destination === context else { return }
            await name(item)
            try? await Task.sleep(for: .seconds(2))
        }
        if destination === context && !due.isEmpty { try? destination.save() }
    }

    // MARK: Debug traces

    /// The stored fixes and items of a stretch of time, for Settings → Debug → Export Raw Samples (JSON).
    func rawTrace(from start: Date, to end: Date) -> RawTrace {
        let samples = context.samples(from: start, to: end).map(\.geoSample)
        let items = context.items(from: start, to: end).map {
            RawTrace.Item(kind: $0.kind, mode: $0.mode, start: $0.startDate, end: $0.endDate, distance: $0.distance,
                          confidence: $0.confidence, title: $0.title, isUserEdited: $0.isUserEdited,
                          isClosed: $0.isClosed)
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return RawTrace(exportedAt: Date(), appVersion: version, timeZone: TimeZone.current.identifier, note: nil,
                        samples: samples, items: items)
    }

    func attachPhotos(recentDays: Int) {
        let start = Calendar.current.date(byAdding: .day, value: -recentDays, to: Date()) ?? Date()
        for item in context.items(from: start, to: Date()) where item.photosFetchedAt == nil {
            item.photoIDs = photos.assetIDs(for: item)
            item.photosFetchedAt = Date()
        }
        try? context.save()
    }

    @ObservationIgnored private var retryingNames = false
    @ObservationIgnored private var retryingHealth = false
    @ObservationIgnored private var fetchingHealth = Set<UUID>()

    /// HealthKit may be inaccessible even while Core Location is recording.
    func retryHealth() {
        guard storageError == nil, !isDemo, healthConnected, !retryingHealth,
              UIApplication.shared.isProtectedDataAvailable else { return }
        let destination = context
        retryingHealth = true
        Task { await retryPendingHealth(in: destination) }
    }

    private func pendingHealth(in destination: ModelContext) throws -> [TimelineItem] {
        let missing = #Predicate<TimelineItem> { item in
            item.isClosed == true && item.healthFetchedAt == nil && item.importSource == nil
        }
        let newest = SortDescriptor<TimelineItem>(\.endDate, order: .reverse)
        var query = FetchDescriptor<TimelineItem>(predicate: missing, sortBy: [newest])
        query.fetchLimit = 100
        return try destination.fetch(query)
    }

    private func retryPendingHealth(in destination: ModelContext) async {
        defer { retryingHealth = false }
        guard destination === context, let pending = try? pendingHealth(in: destination) else { return }
        for item in pending {
            guard destination === context, UIApplication.shared.isProtectedDataAvailable else { return }
            guard current(item), item.healthFetchedAt == nil, item.endDate > item.startDate else { continue }
            await refreshHealth(for: item)
        }
    }

    func refreshHealth(for item: TimelineItem) async {
        guard healthConnected, current(item) else { return }
        let id = item.id, start = item.startDate, end = item.endDate
        guard fetchingHealth.insert(id).inserted else { return }
        defer { fetchingHealth.remove(id) }
        guard let m = try? await health.metrics(from: start, to: end), current(item),
              item.startDate == start, item.endDate == end else { return }
        item.steps = m.steps
        item.activeEnergy = m.activeEnergy
        item.flightsClimbed = m.flightsClimbed
        item.heartRateAverage = m.heartRateAverage
        item.heartRateMax = m.heartRateMax
        item.healthFetchedAt = Date()
        try? context.save()
    }

    func publishWidget() {
        let today = Calendar.current.startOfDay(for: Date())
        let visits = context.items(from: today, to: today.addingTimeInterval(86_400)).filter(\.isVisit).count
        let snapshot = WidgetSnapshot(placeName: live.mode == nil ? live.placeName : nil, modeRaw: live.mode?.rawValue,
                                      since: live.since ?? Date(), todayDistance: live.todayDistance,
                                      todayVisits: visits, isTracking: live.isTracking, updated: Date())
        WidgetBridge.publish(snapshot)
    }
}
