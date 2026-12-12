import SwiftUI
import WidgetKit

struct NowEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct NowProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowEntry {
        NowEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowEntry) -> Void) {
        completion(NowEntry(date: Date(), snapshot: context.isPreview ? .placeholder : (WidgetStore.load() ?? .placeholder)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowEntry>) -> Void) {
        let snapshot = WidgetStore.load() ?? WidgetSnapshot(placeName: nil, modeRaw: nil, since: Date(), todayDistance: 0,
                                                            todayVisits: 0, isTracking: false, updated: Date())
        let entry = NowEntry(date: Date(), snapshot: snapshot)
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

/// Lock Screen and Home Screen: the current place or activity, since when, and today's distance.
struct NowWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowEntry

    private var s: WidgetSnapshot { entry.snapshot }
    private var symbol: String { s.mode?.symbol ?? "mappin.circle.fill" }
    private var accent: Color { s.mode?.color ?? .white }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("\(s.headline) · \(km(s.todayDistance))", systemImage: symbol)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                    Text(shortKm(s.todayDistance)).font(.system(size: 11, weight: .medium, design: .monospaced))
                }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                    Text(s.headline).font(.headline).lineLimit(1)
                }
                Text("since \(clock(s.since)) · \(km(s.todayDistance))")
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .lineLimit(1)
            }
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                main
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 10) {
                    figure("TODAY", km(s.todayDistance))
                    figure("VISITS", "\(s.todayVisits)")
                    figure("UPDATED", clock(s.updated))
                }
            }
        default:
            main
        }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(s.isTracking ? Color.white : Color.white.opacity(0.35)).frame(width: 5, height: 5)
                Text(s.isTracking ? "CONTOUR" : "PAUSED")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
            }
            Spacer(minLength: 0)
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accent)
            Text(s.headline)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Text("since \(clock(s.since))")
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(label).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.4))
            Text(value).font(.system(size: 14, weight: .medium, design: .monospaced)).foregroundStyle(.white)
        }
    }

    private func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    private func km(_ meters: Double) -> String {
        meters < 1_000 ? "\(Int(meters.rounded())) m" : String(format: "%.1f km", meters / 1_000)
    }

    private func shortKm(_ meters: Double) -> String { String(format: "%.1f", meters / 1_000) }
}

struct NowWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetStore.widgetKind, provider: NowProvider()) { entry in
            NowWidgetView(entry: entry)
                .containerBackground(Color.black, for: .widget)
        }
        .configurationDisplayName("Now")
        .description("Where you are, how you are moving, and today's distance.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

@main
struct ContourWidgets: WidgetBundle {
    var body: some Widget {
        NowWidget()
    }
}
