import Foundation
import XCTest
@testable import ContourCore

/// EP-15: the live recorder keeps the decoder's work between passes (`ModeDecoder.Cache`). Whatever it reuses,
/// every pass must give exactly what a fresh decode gives.
final class DecoderCacheTests: XCTestCase {
    private static func cases() -> [(label: String, samples: [GeoSample], context: ClassifierContext)] {
        let mixed = SyntheticTrack.generate([.walk, .subway, .walk, .bus, .walk, .localTrain, .walk], seed: 3, cadence: 1)
        let sparse = SyntheticTrack.generate([.walk, .cityCar, .walk, .streetBike, .walk, .expressway, .walk, .bus],
                                             seed: 5, cadence: 30)
        let filtered = SegmenterTests.filtered(mixed.samples)
        // Imports and filter restarts leave speeds unknown: the Doppler fallback looks ahead of each fix.
        let unknown = filtered.map { s -> GeoSample in
            var s = s
            s.speed = -1
            return s
        }
        let silent = EngineScenarios.subwayTrip(rideMinutes: 12, walkAfter: true)
        return [
            ("mixed", filtered, mixed.context),
            // No station map: tunnel candidates come from the fixes alone and pair silences minutes apart.
            ("mixed, no stations", filtered, ClassifierContext()),
            ("sparse", SegmenterTests.filtered(sparse.samples), sparse.context),
            ("unknown speeds", unknown, mixed.context),
            ("silent ride", silent.samples, silent.context),
        ]
    }

    /// Every growing prefix, decoded with the cache, equals a fresh decode, and the cache is really used.
    func testGrowingPiecesDecodeAsFresh() {
        for c in Self.cases() {
            var cached = c.context
            let cache = ModeDecoder.Cache()
            cached.decoderCache = cache
            let step = max(37, c.samples.count / 10)
            var k = 40
            while k <= c.samples.count {
                let piece = Array(c.samples.prefix(k))
                let fresh = TimelineSegmenter.tripDrafts(piece, context: c.context)
                XCTAssertEqual(TimelineSegmenter.tripDrafts(piece, context: cached), fresh, "\(c.label) at \(k)")
                // The same piece again comes straight back.
                XCTAssertEqual(TimelineSegmenter.tripDrafts(piece, context: cached), fresh, "\(c.label) again at \(k)")
                k += step
            }
            XCTAssertGreaterThan(cache.reusedFrames, 0, "\(c.label): \(c.samples.count) fixes")
            XCTAssertGreaterThan(cache.reusedPieces, 0, c.label)
        }
    }

    /// The whole recorder replay, with and without the cache, stores the same timeline.
    func testRecorderReplayIsUnchanged() {
        // Every 90 s rather than 45 keeps the uncached replay short; what is reused works the same way.
        for c in Self.cases() where c.label != "mixed" {
            XCTAssertEqual(TraceReplay.simulateRecorder(c.samples, context: c.context, every: 90),
                           TraceReplay.simulateRecorder(c.samples, context: c.context, every: 90, reuse: false),
                           c.label)
        }
    }

    /// A piece that does not start with the cached one's fixes, or differs inside them, is decoded afresh.
    func testChangedFixesAreNotReused() {
        let track = SyntheticTrack.generate([.walk, .bus, .walk], seed: 11, cadence: 1)
        let samples = SegmenterTests.filtered(track.samples)
        var cached = track.context
        cached.decoderCache = ModeDecoder.Cache()
        _ = TimelineSegmenter.tripDrafts(samples, context: cached)
        var edited = samples
        edited[edited.count / 3].speed += 6
        XCTAssertEqual(TimelineSegmenter.tripDrafts(edited, context: cached),
                       TimelineSegmenter.tripDrafts(edited, context: track.context))
        let longer = edited + samples.suffix(1).map { s -> GeoSample in
            var s = s
            s.timestamp = s.timestamp.addingTimeInterval(1)
            return s
        }
        XCTAssertEqual(TimelineSegmenter.tripDrafts(longer, context: cached),
                       TimelineSegmenter.tripDrafts(longer, context: track.context))
    }
}
