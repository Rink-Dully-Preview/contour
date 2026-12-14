import Foundation
import XCTest
@testable import ContourCore

/// Replays real traces exported from Settings → Debug → Export Raw Samples (JSON) through the engine, the way the
/// live recorder runs, and fails on ghost trips, split visits and long slow trips.
///
/// Put the files in `Tests/Traces/` (git-ignored: traces hold real coordinates) or point `CONTOUR_TRACES` at a file
/// or a folder, then run `swift test --filter TraceReplayTests`. Without traces the test is skipped.
final class TraceReplayTests: XCTestCase {
    private static var traceFiles: [URL] {
        let env = ProcessInfo.processInfo.environment["CONTOUR_TRACES"].map { URL(fileURLWithPath: $0) }
        let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Traces")
        let fm = FileManager.default
        for root in [env, local].compactMap({ $0 }) {
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isFolder) else { continue }
            guard isFolder.boolValue else { return [root] }
            let files = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            if !files.isEmpty { return files }
        }
        return []
    }

    func testReplayExportedTraces() throws {
        let files = Self.traceFiles
        guard !files.isEmpty else {
            throw XCTSkip("No traces: put exported JSON in Tests/Traces/ or set CONTOUR_TRACES")
        }
        let context = ClassifierContext(transit: TransitNetwork.bundled)
        let serious: Set<TraceReplay.Finding.Kind> = [.ghostTrip, .splitVisit, .longSlowTrip]
        for url in files {
            let trace = try RawTrace.decode(Data(contentsOf: url))
            let zone = trace.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
            let started = Date()
            let replayed = TraceReplay.replay(trace, context: context)
            let findings = TraceReplay.diagnose(replayed)
            let took = Date().timeIntervalSince(started)
            print("""
            ── \(url.lastPathComponent): \(trace.samples.count) fixes, replayed in \(String(format: "%.1f", took)) s
            stored \(trace.items.filter { $0.kind == .visit }.count) visits / \(trace.items.filter { $0.kind == .trip }.count) trips, \
            replay \(replayed.filter { $0.kind == .visit }.count) visits / \(replayed.filter { $0.kind == .trip }.count) trips
            \(TraceReplay.describe(replayed, timeZone: zone))
            \(findings.isEmpty ? "no findings" : findings.map(\.description).joined(separator: "\n"))
            """)
            let bad = findings.filter { serious.contains($0.kind) }
            XCTAssertTrue(bad.isEmpty, "\(url.lastPathComponent): " + bad.map(\.description).joined(separator: "; "))
            // A replay never loses or reorders time: items follow each other.
            for (a, b) in zip(replayed, replayed.dropFirst()) {
                XCTAssertLessThanOrEqual(a.end, b.start.addingTimeInterval(1), "\(url.lastPathComponent): overlap at \(a.end)")
            }
        }
    }

    /// The export format survives a round trip through a file, and replays to the same timeline.
    func testExportedFileReplaysTheSame() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let samples = Scenario.indoor(at: Scenario.building, from: start, hours: 2, seed: 5)
        let trace = RawTrace(exportedAt: start, appVersion: "test",
                             timeZone: "Asia/Tokyo", samples: samples)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("contour-raw-roundtrip-\(UUID()).json")
        try RawTrace.encode(trace).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let back = try RawTrace.decode(Data(contentsOf: url))
        XCTAssertEqual(back.samples.count, samples.count)
        let a = TraceReplay.replay(trace), b = TraceReplay.replay(back)
        XCTAssertEqual(a.map(\.kind), b.map(\.kind))
        XCTAssertEqual(a.map(\.start), b.map(\.start))
    }
}
