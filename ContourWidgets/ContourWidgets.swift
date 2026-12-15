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

/// Lock Screen and Home Screen: the current place or activity, since when, and today's distance. Red Hat Display
/// for the place, Red Hat Text with tabular figures for numbers, sentence-case labels. Where you are is marked
/// privacy sensitive, so the locked Lock Screen redacts it.
struct NowWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowEntry

    private var s: WidgetSnapshot { entry.snapshot }
    private var symbol: String { s.mode?.symbol ?? "mappin.circle.fill" }
    private var accent: Color { s.mode?.color ?? .white }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label {
                Text("\(s.headline) · \(km(s.todayDistance))").privacySensitive()
            } icon: {
                Image(systemName: symbol)
            }
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                    Text(shortKm(s.todayDistance)).font(number(13, .semibold))
                    Text(s.todayDistance < 1_000 ? "m" : "km").font(text(9, .medium))
                }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                    Text(s.headline).font(display(15, .semibold)).lineLimit(1).privacySensitive()
                }
                Text("Since \(clock(s.since)) · \(km(s.todayDistance))")
                    .font(number(13))
                    .lineLimit(1)
            }
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                main
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 10) {
                    figure("Today", km(s.todayDistance))
                    figure(s.todayVisits == 1 ? "Visit" : "Visits", "\(s.todayVisits)")
                    figure("Updated", clock(s.updated))
                }
            }
        default:
            main
        }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(s.isTracking ? Color.white : Color.white.opacity(0.4)).frame(width: 5, height: 5)
                Text(s.isTracking ? "Recording" : "Paused")
                    .font(text(12, .medium))
                    .foregroundStyle(.white.opacity(0.62))
            }
            Spacer(minLength: 0)
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accent)
            Text(s.headline)
                .font(display(17, .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .privacySensitive()
            Text("Since \(clock(s.since))")
                .font(number(13))
                .foregroundStyle(.white.opacity(0.62))
        }
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(label).font(text(12, .medium)).foregroundStyle(.white.opacity(0.62))
            Text(value).font(number(16, .semibold)).foregroundStyle(.white)
        }
    }

    private func display(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        AppFont.fixed(.display, size: size, weight: weight, tabular: false)
    }

    private func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        AppFont.fixed(.text, size: size, weight: weight, tabular: false)
    }

    private func number(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        AppFont.fixed(.text, size: size, weight: weight, tabular: true)
    }

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    private func clock(_ date: Date) -> String { Self.clockFormatter.string(from: date) }

    private func km(_ meters: Double) -> String {
        meters < 1_000 ? "\(Int(meters.rounded())) m" : String(format: "%.1f km", meters / 1_000)
    }

    /// The circular widget's number; its unit sits on the line below.
    private func shortKm(_ meters: Double) -> String {
        meters < 1_000 ? "\(Int(meters.rounded()))" : String(format: "%.1f", meters / 1_000)
    }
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
    init() {
        AppFont.register()
    }

    var body: some Widget {
        NowWidget()
    }
}
