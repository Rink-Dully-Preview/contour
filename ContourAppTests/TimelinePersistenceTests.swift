import SwiftData
import XCTest
@testable import Contour

/// Use the app's schema and check relationships in a fresh context, after each edit has been saved.
@MainActor
private final class TimelineFixture {
    private var reader: ModelContext?
    let container: ModelContainer
    let context: ModelContext
    let recorder: TimelineRecorder
    let editor: TimelineEditor
    let park = DemoScenario.yoyogiPark.point
    let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))

    init() throws {
        let store = try ContourStore.makeContainer(inMemory: true)
        let context = ModelContext(store)
        let learner = PlaceLearner(context: context)
        self.container = store
        self.context = context
        recorder = TimelineRecorder(context: context, learner: learner)
        editor = TimelineEditor(context: context, learner: learner)
    }

    func at(_ minute: Int) -> Date { midnight.addingTimeInterval(Double(minute * 60)) }

    func row(_ kind: SegmentDraft.Kind, _ minutes: ClosedRange<Int>, closed: Bool = true) -> TimelineItem {
        let item = TimelineItem(kind: kind, mode: kind == .visit ? .unknown : .walking,
                                start: at(minutes.lowerBound), end: at(minutes.upperBound), center: park)
        item.isClosed = closed
        context.insert(item)
        return item
    }

    func stay(_ minutes: ClosedRange<Int>, ownedBy item: TimelineItem? = nil) {
        for minute in minutes {
            let sample = LocationSample(GeoSample(timestamp: at(minute), latitude: park.latitude,
                                                  longitude: park.longitude, speed: 0, motion: .stationary))
            context.insert(sample)
            sample.item = item
        }
    }

    func read() throws -> [TimelineItem] {
        let fresh = ModelContext(container)
        reader = fresh
        let rows = try fresh.fetch(FetchDescriptor<TimelineItem>(sortBy: [SortDescriptor(\.startDate)]))
        // A missing inverse, an orphan, or a fix linked to two rows must not pass a row-count check.
        let fixes = try fresh.fetch(FetchDescriptor<LocationSample>())
        XCTAssertTrue(fixes.allSatisfy { $0.item != nil })
        XCTAssertEqual(rows.flatMap(\.samples).count, fixes.count)
        for row in rows {
            XCTAssertTrue(row.samples.allSatisfy { $0.item === row })
        }
        return rows
    }
}

final class TimelinePersistenceTests: XCTestCase {
    @MainActor
    func testClosedVisitAbsorbsSamePlaceTail() async throws {
        let f = try TimelineFixture()
        let visit = f.row(.visit, 0...10)
        f.stay(0...10, ownedBy: visit)
        f.stay(11...22)
        try f.context.save()
        f.recorder.processTail()
        let rows = try f.read()
        XCTAssertEqual(rows.map(\.id), [visit.id])
        XCTAssertEqual(rows.first?.endDate, f.at(22))
        XCTAssertEqual(rows.first?.samples.count, 23)
        XCTAssertEqual(rows.first?.isClosed, true)
    }

    @MainActor
    func testHandEditSurvivesAnotherTailPass() async throws {
        let f = try TimelineFixture()
        let trip = f.row(.trip, 0...10)
        f.stay(0...9, ownedBy: trip)
        f.editor.setMode(trip, .cycling)
        f.stay(11...30)
        try f.context.save()
        f.recorder.processTail()
        let rows = try f.read()
        XCTAssertEqual(rows.count, 2)
        let kept = try XCTUnwrap(rows.first)
        XCTAssertEqual(kept.id, trip.id)
        XCTAssertTrue(kept.isUserEdited)
        XCTAssertEqual(kept.mode, .cycling)
        XCTAssertEqual(kept.endDate, f.at(10))
        XCTAssertEqual(kept.samples.count, 10)
        XCTAssertEqual(rows.last?.kind, .visit)
    }

    @MainActor
    func testResegmentationMovesFixesOutOfAnObsoleteTrip() async throws {
        let f = try TimelineFixture()
        let old = f.row(.trip, 0...12, closed: false)
        let oldID = old.id
        f.stay(0...12, ownedBy: old)
        try f.context.save()
        f.recorder.processTail()
        let rows = try f.read()
        XCTAssertEqual(rows.map(\.kind), [.visit])
        let visit = try XCTUnwrap(rows.first)
        XCTAssertNotEqual(visit.id, oldID)
        XCTAssertEqual(visit.sortedSamples.map(\.timestamp), (0...12).map(f.at))
    }

    @MainActor
    func testSilentRidePersistsWhenTheWalkBeforeItCloses() async throws {
        let f = try TimelineFixture()
        let a = Geo.destination(from: f.park, distance: 600, bearing: 40)
        let b = Geo.destination(from: a, distance: 5_000, bearing: 85)
        let end = Geo.destination(from: b, distance: 450, bearing: 120)
        f.recorder.classifierContext = {
            ClassifierContext(stationDistance: { min(Geo.distance($0, a), Geo.distance($0, b)) })
        }
        var track = TrackBuilder(seed: 1, start: f.at(0), baseAltitude: 30)
        track.stay(at: f.park, minutes: 40, interval: 60)
        track.travel([f.park, a], style: .walk)
        track.silent(minutes: 13, thenAt: b)
        track.stay(at: b, minutes: 20, interval: 30)
        let cut = track.samples.count
        track.travel([b, end], style: .walk)
        track.stay(at: end, minutes: 20, interval: 30)
        var filter = KalmanFilter2D()
        func record(_ samples: ArraySlice<GeoSample>) throws {
            for fix in samples {
                let variance = KalmanFilter2D.accelerationVariance(for: fix.motion, speed: max(0, fix.speed))
                if let filtered = filter.process(fix, accelerationVariance: variance) {
                    f.context.insert(LocationSample(filtered))
                }
            }
            try f.context.save()
            f.recorder.processTail()
        }
        try record(track.samples.prefix(cut))
        let before = try f.read().filter(\.isTrip)
        XCTAssertEqual(before.map(\.mode), [.walking, .subway])
        XCTAssertEqual(before.first?.isClosed, false)
        try record(track.samples.dropFirst(cut))
        f.recorder.processTail()
        let after = try f.read().filter(\.isTrip)
        XCTAssertEqual(after.map(\.mode), [.walking, .subway, .walking])
        XCTAssertEqual(after.first?.isClosed, true)
        let ride = try XCTUnwrap(after.first { $0.mode == .subway })
        XCTAssertTrue(ride.isClosed)
        XCTAssertTrue(ride.hasEstimatedSegments)
        XCTAssertEqual(ride.estimatedDistance, 5_000, accuracy: 150)
    }

    @MainActor
    func testRebuildProtectsOvernightAndImportedRows() async throws {
        let f = try TimelineFixture()
        let overnight = f.row(.visit, -60...10)
        f.stay(-60...10, ownedBy: overnight)
        let local = f.row(.trip, 11...25)
        let oldID = local.id
        f.stay(11...25, ownedBy: local)
        let imported = f.row(.trip, 26...40)
        imported.importSource = "google"
        f.stay(26...40, ownedBy: imported)
        try f.context.save()
        let created = try f.editor.rebuild(day: f.at(15), context: ClassifierContext())
        XCTAssertEqual(created.map(\.kind), [.visit])
        let rows = try f.read()
        XCTAssertEqual(rows.map(\.id), [overnight.id] + created.map(\.id) + [imported.id])
        XCTAssertFalse(rows.contains { $0.id == oldID })
        XCTAssertEqual(rows.first?.startDate, f.at(-60))
        XCTAssertEqual(rows.last?.importSource, "google")
        XCTAssertEqual(rows.map { $0.samples.count }, [71, 15, 15])
    }

    @MainActor
    func testUndoSplitRestoresSpanAndFixes() async throws {
        let f = try TimelineFixture()
        let original = f.row(.trip, 0...10)
        f.stay(0...10, ownedBy: original)
        try f.context.save()
        let undo = ItemEditUndo(item: original) { f.editor.split(original, at: f.at(5)) }
        XCTAssertEqual(try f.read().map { $0.samples.count }, [5, 6])
        undo.undo(using: f.editor)
        let rows = try f.read()
        XCTAssertEqual(rows.map(\.id), [original.id])
        XCTAssertEqual(rows.first?.endDate, f.at(10))
        XCTAssertEqual(rows.first?.samples.count, 11)
        XCTAssertEqual(rows.first?.isUserEdited, false)
    }

    @MainActor
    func testUndoMergeRestoresBothRowsAndTheirFixes() async throws {
        let f = try TimelineFixture()
        let first = f.row(.trip, 0...5)
        let second = f.row(.trip, 5...10)
        let ids = [first.id, second.id]
        second.mode = .cycling
        second.customTitle = "Park loop"
        f.stay(0...4, ownedBy: first)
        f.stay(5...10, ownedBy: second)
        try f.context.save()
        let undo = ItemEditUndo(item: first, merging: second) {
            f.editor.merge(keep: first, absorb: second)
            return nil
        }
        XCTAssertEqual(try f.read().map { $0.samples.count }, [11])
        undo.undo(using: f.editor)
        let rows = try f.read()
        XCTAssertEqual(rows.map(\.id), ids)
        XCTAssertEqual(rows.map(\.mode), [.walking, .cycling])
        XCTAssertEqual(rows.last?.customTitle, "Park loop")
        XCTAssertEqual(rows.map { $0.samples.count }, [5, 6])
        XCTAssertEqual(rows.first?.endDate, f.at(5))
    }

    @MainActor
    func testOpenChoiceFollowsItsMomentWhenTheOriginalRowIsReused() async throws {
        let f = try TimelineFixture()
        let defaults = UserDefaults.standard
        let key = "ContourOpenModeChoices"
        let saved = defaults.object(forKey: key)
        defaults.removeObject(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        let first = f.row(.trip, 0...20, closed: false)
        f.editor.setMode(first, .train)
        XCTAssertFalse(first.isClosed)
        first.endDate = f.at(8)
        first.mode = .walking
        let later = f.row(.trip, 8...25, closed: false)
        try f.context.save()
        var status = LiveStatus()
        status.since = later.startDate
        status.mode = .walking
        f.editor.applyOpenModes(to: &status)
        XCTAssertEqual(status.mode, .train)
        XCTAssertEqual(try f.read().map(\.mode), [.walking, .train])
        later.isClosed = true
        later.mode = .unknown
        f.editor.applyOpenModes(to: &status)
        let rows = try f.read()
        XCTAssertEqual(rows.map(\.mode), [.walking, .train])
        XCTAssertEqual(rows.last?.isUserEdited, true)
    }
}
