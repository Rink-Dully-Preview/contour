import Charts
import SwiftUI

struct ExploreProgress: View {
    let report: ExploreReport

    var body: some View {
        let district = report.districts.first { $0.fraction != nil }
        let fraction = report.tokyoFraction ?? district?.fraction
        InsightCard("Explored") {
            // The one place the fog is explained; everything else uses the same words ("squares", "cleared").
            Text("Fog covers the map wherever you haven’t been. Each 60\u{00A0}m square you pass through is cleared.")
                .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: 12) {
                headline(fraction: fraction, district: district)
                Spacer(minLength: 4)
                // A ring only when the share is big enough to read as one (a 0.4% arc is a dot).
                if let fraction, fraction >= 0.02 {
                    ZStack {
                        Circle().stroke(Theme.fill, lineWidth: 6)
                        Circle().trim(from: 0, to: CGFloat(fraction))
                            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 55, height: 55)
                    .accessibilityHidden(true)
                }
            }
            recent
            if report.undatedCells > 0 {
                Text("Some older squares have no discovery date.")
                    .font(Theme.sans(12)).foregroundStyle(Theme.secondary)
            }
        }
    }

    @ViewBuilder
    private func headline(fraction: Double?, district: ExploreDistrict?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let fraction {
                let approximate = report.tokyoFraction == nil && district?.isApproximate == true
                Ticker(value: fraction * 100, format: { (approximate ? "≈" : "") + String(format: "%.2f%%", $0) },
                       font: Theme.num(44, .semibold))
                    .lineLimit(1).minimumScaleFactor(0.55)
                Text(report.tokyoFraction != nil ? "of Tokyo’s 23 wards" : "of " + (district?.name ?? ""))
                    .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            } else {
                Ticker(value: report.area / 1_000_000, format: { String(format: "%.2f", $0) },
                       font: Theme.num(44, .semibold))
                    .lineLimit(1).minimumScaleFactor(0.55)
                Text("km² cleared").font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// New squares lately: a 30-day bar chart when there are any, otherwise one plain sentence.
    @ViewBuilder
    private var recent: some View {
        let lastMonth = report.dailyCells.reduce(0) { $0 + $1.count }
        if lastMonth == 0 {
            Text("No new ground in the last 30 days. A street you’ve never walked clears the next squares.")
                .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .bottom, spacing: 16) {
                StatCell(label: "New squares this week", value: Double(report.newCellsThisWeek), format: Fmt.integer)
                VStack(alignment: .leading, spacing: 4) {
                    InstrumentLabel(text: "Last 30 days")
                    Chart(report.dailyCells) { day in
                        BarMark(x: .value("Day", day.date, unit: .day), y: .value("New squares", day.count))
                            .foregroundStyle(Theme.accent)
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .frame(height: 28)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("New squares in the last 30 days")
                    .accessibilityValue("\(lastMonth)")
                }
                .frame(maxWidth: 140)
            }
        }
    }
}

struct ExploreLayers: View {
    @Binding var showFog: Bool
    @Binding var showHeatmap: Bool

    var body: some View {
        InsightCard("Map layers") {
            Toggle("Fog", isOn: $showFog).tint(Theme.accent)
            Toggle("Heatmap of visits and trips", isOn: $showHeatmap).tint(Theme.accent)
            if showHeatmap {
                HStack(spacing: 9) {
                    Text("Visits and trips per square").font(Theme.sans(12)).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    ForEach(HeatmapPalette.labels.indices, id: \.self) { level in
                        HStack(spacing: 3) {
                            Circle().fill(HeatmapPalette.color(level)).frame(width: 8, height: 8)
                            Text(HeatmapPalette.labels[level]).font(Theme.num(12))
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(Theme.sans(14))
    }
}

struct ExploreMilestones: View {
    let badges: Set<ExploreBadge>
    let celebrating: Set<ExploreBadge>

    var body: some View {
        InsightCard("Milestones") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(ExploreBadge.allCases) { badge in
                    tile(badge, unlocked: badges.contains(badge))
                }
            }
        }
    }

    private func tile(_ badge: ExploreBadge, unlocked: Bool) -> some View {
        let celebrating = celebrating.contains(badge)
        return VStack(alignment: .leading, spacing: 6) {
            Image(systemName: unlocked ? badge.symbol : "lock")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(unlocked ? Theme.accent : Theme.tertiary)
                .scaleEffect(celebrating ? 1.25 : 1)
                .accessibilityHidden(true)
            Text(badge.title).font(Theme.sans(13, .semibold))
                .foregroundStyle(unlocked ? Theme.primary : Theme.secondary)
                .lineLimit(2)
            Text(unlocked ? "Unlocked" : badge.requirement).font(Theme.sans(12))
                .foregroundStyle(unlocked ? Theme.accent : Theme.secondary)
                .lineLimit(2)
        }
        .padding(9)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .background(celebrating ? Theme.accent.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityValue(unlocked ? "Unlocked" : "Locked")
    }
}

private extension ExploreBadge {
    var title: String {
        switch self {
        case .firstCell: return "First discovery"
        case .firstWard: return "Ward explorer"
        case .tenSquareKilometers: return "10 km² explored"
        case .newRegion: return "New region"
        case .hundredDays: return "100-day streak"
        case .newCountry: return "New country"
        }
    }

    var requirement: String {
        switch self {
        case .firstCell: return "Clear your first square"
        case .firstWard: return "Clear over 1% of a ward"
        case .tenSquareKilometers: return "Clear 10 km²"
        case .newRegion: return "Explore a second region"
        case .hundredDays: return "Move on 100 days in a row"
        case .newCountry: return "Explore a second country"
        }
    }

    var symbol: String {
        switch self {
        case .firstCell: return "sparkle"
        case .firstWard: return "building.2"
        case .tenSquareKilometers: return "square.grid.3x3.fill"
        case .newRegion: return "map"
        case .hundredDays: return "flame.fill"
        case .newCountry: return "globe"
        }
    }
}

struct ExploreFactCard: View {
    let fact: ExploreFact
    let fly: (UInt64) -> Void

    var body: some View {
        InsightCard("Today’s fact") {
            switch fact {
            case let .yamanoteLoops(loops):
                number(loops) { String(format: "You’ve walked the equivalent of %.1f Yamanote loops.", $0) }
            case let .tokyoFogged(fraction):
                number(fraction * 100) { String(format: "%.2f%% of Tokyo’s 23 wards are still under fog.", $0) }
            case let .furthestFromHome(meters, key):
                Button { fly(key) } label: {
                    HStack {
                        number(meters / 1_000) { String(format: "Your furthest cleared square is %.1f km from home.", $0) }
                        Spacer()
                        Image(systemName: "location").foregroundStyle(Theme.accent)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows it on the map")
            case let .clearedCells(count):
                number(Double(count)) { "Your travels have cleared \(Fmt.integer($0)) squares." }
            case let .longestStreak(days):
                number(Double(days)) { "Your longest streak lasted \(Fmt.integer($0)) moving days." }
            }
        }
    }

    private func number(_ value: Double, format: @escaping (Double) -> String) -> some View {
        Ticker(value: value, format: format, font: Theme.sans(15, .medium))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ExploreDistricts: View {
    let districts: [ExploreDistrict]
    let select: (ExploreDistrict) -> Void

    var body: some View {
        let largest = districts.compactMap(\.fraction).max() ?? 0
        InsightCard("By ward or city") {
            if districts.isEmpty {
                Text("Districts appear as Contour identifies where you’ve explored.")
                    .font(Theme.sans(13)).foregroundStyle(Theme.secondary)
            }
            ForEach(districts) { district in
                Button { select(district) } label: {
                    row(district, scale: largest)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows it on the map with its recorded activity")
            }
        }
    }

    private func row(_ district: ExploreDistrict, scale: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(district.name).font(Theme.sans(14, .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if let fraction = district.fraction {
                    Ticker(value: fraction * 100,
                           format: { (district.isApproximate ? "≈" : "") + String(format: "%.2f%%", $0) },
                           font: Theme.num(13, .semibold))
                }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fill)
                    if let fraction = district.fraction, scale > 0 {
                        Capsule().fill(Theme.accent).frame(width: geo.size.width * CGFloat(fraction / scale))
                    }
                }
            }
            .frame(height: 2)
            Ticker(value: district.exploredArea / 1_000_000,
                   format: { String(format: "%.2f km² cleared", $0) }, font: Theme.num(12), color: Theme.secondary)
        }
        .padding(.vertical, 6)
        .frame(minHeight: Theme.minTap)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct ExploreRecent: View {
    let cells: [UInt64]
    let dates: [UInt64: Date]
    let name: (UInt64) -> String
    let select: (UInt64) -> Void

    var body: some View {
        InsightCard("Recent discoveries") {
            ForEach(cells, id: \.self) { key in
                Button { select(key) } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(name(key)).font(Theme.sans(15, .semibold)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(dates[key].map(Self.when) ?? "Date unknown")
                            .font(Theme.num(13)).foregroundStyle(Theme.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                    }
                    .frame(minHeight: Theme.minTap)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows it on the map with its recorded activity")
            }
        }
    }

    private static func when(_ date: Date) -> String {
        "\(date.formatted(.dateTime.day().month(.abbreviated))), \(Theme.clock(date))"
    }
}

struct ExploreRecordCard: View {
    let selection: ExploreView.Selection
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(selection.title).font(Theme.sans(15, .semibold))
                Ticker(value: Double(selection.records.itemCount),
                       format: { $0 == 1 ? "1 visit or trip recorded here" : "\(Fmt.integer($0)) visits and trips recorded here" },
                       font: Theme.num(13), color: Theme.secondary)
                if let date = selection.records.latestDate {
                    Text("Last recorded \(date.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .font(Theme.num(12)).foregroundStyle(Theme.secondary)
                } else if let date = selection.firstSeen {
                    Text("Cleared \(date.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .font(Theme.num(12)).foregroundStyle(Theme.secondary)
                } else {
                    Text("Date unknown").font(Theme.sans(12)).foregroundStyle(Theme.secondary)
                }
            }
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                    .frame(width: Theme.minTap, height: Theme.minTap)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close recorded activity")
        }
        .foregroundStyle(Theme.primary)
        .padding(12)
        .surfaceCard()
    }
}
