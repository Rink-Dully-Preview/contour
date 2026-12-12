import Foundation
@testable import ContourCore

enum TestSupport {
    static var tokyo: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }

    static var demoDay: Date {
        tokyo.date(from: DateComponents(year: 2026, month: 12, day: 5))!
    }

    static func describe(_ drafts: [SegmentDraft], calendar: Calendar = tokyo) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm:ss"
        return drafts.map { d in
            let name = d.kind == .visit ? (DemoScenario.landmarkName(near: d.center)?.name ?? "visit") : d.mode.rawValue
            return "\(f.string(from: d.start))-\(f.string(from: d.end)) \(d.kind.rawValue) \(name) "
                + "\(Int(d.stats.distance))m n=\(d.samples.count) conf=\(String(format: "%.2f", d.confidence))"
                + (d.detail.map { " [\($0)]" } ?? "")
        }.joined(separator: "\n")
    }
}
