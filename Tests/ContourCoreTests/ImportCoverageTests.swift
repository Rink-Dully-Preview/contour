import Foundation
import XCTest
@testable import ContourCore

final class ImportCoverageTests: XCTestCase {
    private func date(_ n: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(n)) }

    func testNinthPredecessorAndNestedOverlap() {
        var rows = [(date(0), date(100))]
        for i in 1...8 { rows.append((date(i), date(i + 1))) }
        let coverage = ImportCoverage(rows.reversed().map { $0 })
        XCTAssertTrue(coverage.overlaps(date(50), date(60)))
        XCTAssertTrue(coverage.overlaps(date(-1), date(110)))
        XCTAssertTrue(coverage.overlaps(date(3), date(4)))
    }

    func testTouchingAndGaps() {
        let coverage = ImportCoverage([(date(10), date(20)), (date(30), date(40))])
        XCTAssertFalse(coverage.overlaps(date(0), date(10)))
        XCTAssertFalse(coverage.overlaps(date(20), date(30)))
        XCTAssertFalse(coverage.overlaps(date(40), date(50)))
        XCTAssertTrue(coverage.overlaps(date(19), date(30)))
    }

    func testInstantIsIdempotent() {
        let coverage = ImportCoverage([(date(5), date(5))])
        XCTAssertTrue(coverage.overlaps(date(5), date(5)))
        XCTAssertFalse(coverage.overlaps(date(4), date(5)))
        XCTAssertFalse(coverage.overlaps(date(6), date(7)))
    }
}
