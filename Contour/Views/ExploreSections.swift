import Charts
import SwiftUI

struct ExploreProgress: View {
    let report: ExploreReport

    var body: some View {
        let district = report.districts.first { $0.fraction != nil }
        let fraction = report.tokyoFraction ?? district?.fraction
        InsightCard("Explored") {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if let fraction {
                        let approximate = report.tokyoFraction == nil && district?.isApproximate == true
                        Ticker(value: fraction * 100, format: { (approximate ? "≈" : "") + String(format: "%.2f%%", $0) },
                               font: Theme.num(44, .semibold))
                            .lineLimit(1).minimumScaleFactor(0.55)
                        Text(report.tokyoFraction != nil ? "Tokyo’s 23 wards" : district?.name ?? "")
                            .font(Theme.num(12)).foregroundStyle(Theme.secondary)
                    } else {
                        Ticker(value: report.area / 1_000_000, format: { String(format: "%.2f", $0) },
                               font: Theme.num(44, .semibold))
                            .lineLimit(1).minimumScaleFactor(0.55)
                        Text("km² cleared").font(Theme.sans(12)).foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 4)
                ZStack {
                    Circle().stroke(Theme.fill, lineWidth: 6)
                    Circle().trim(from: 0, to: CGFloat(fraction ?? 0))
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "map").font(.system(size: 17)).foregroundStyle(Theme.accent)
                }
                .frame(width: 55, height: 55)
                .accessibilityHidden(true)
            }
            HStack(alignment: .center, spacing: 16) {
                StatCell(label: "New cells this week", value: Double(report.newCellsThisWeek), format: Fmt.integer)
                VStack(alignment: .leading, spacing: 4) {
                    InstrumentLabel(text: "Last 30 days")
                    Chart(report.dailyCells) { day in
                        BarMark(x: .value("Day", day.date, unit: .day), y: .value("New cells", day.count))
                            .foregroundStyle(Theme.accent)
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .frame(height: 28)
                    .accessibilityLabel("New cells discovered per day for the last 30 days")
                    .frame(maxWidth: 116)
                }
            }
            if report.undatedCells > 0 {
                Text("Some older discoveries have an unknown date.")
                    .font(Theme.sans(11)).foregroundStyle(Theme.secondary)
            }
        }
    }
}

struct ExploreLayers: View {
    @Binding var showFog: Bool
    @Binding var showHeatmap: Bool

    var body: some View {
        InsightCard("Map layers") {
            Toggle("Fog of world", isOn: $showFog).tint(Theme.accent)
            Toggle("Visit and travel heatmap", isOn: $showHeatmap).tint(Theme.accent)
            if showHeatmap {
                HStack(spacing: 9) {
                    Text("Items per cell").font(Theme.sans(11)).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    ForEach(HeatmapPalette.labels.indices, id: \.self) { level in
                        HStack(spacing: 3) {
                            Circle().fill(HeatmapPalette.color(level)).frame(width: 8, height: 8)
                            Text(HeatmapPalette.labels[level]).font(Theme.num(10))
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
            Text(badge.title).font(Theme.num(13, .semibold))
                .foregroundStyle(unlocked ? Theme.primary : Theme.secondary)
                .lineLimit(2)
            Text(unlocked ? "Unlocked" : badge.requirement).font(Theme.num(10))
                .foregroundStyle(unlocked ? Theme.accent : Theme.secondary)
                .lineLimit(2)
        }
        .padding(9)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .background(celebrating ? Theme.accent.opacity(0.22) : Theme.fill, in: RoundedRectangle(cornerRadius: 12))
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
        case .firstCell: return "Clear your first cell"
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
                        number(meters / 1_000) { String(format: "Your furthest cleared cell is %.1f km from home.", $0) }
                        Spacer()
                        Image(systemName: "location").foregroundStyle(Theme.accent)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Fly to the cell")
            case let .clearedCells(count):
                number(Double(count)) { "Your travels have cleared \(Fmt.integer($0)) cells." }
            case let .longestStreak(days):
                number(Double(days)) { "Your longest streak lasted \(Fmt.integer($0)) moving days." }
            }
        }
    }

    private func number(_ value: Double, format: @escaping (Double) -> String) -> some View {
        Ticker(value: value, format: format, font: Theme.num(15, .medium))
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
                .accessibilityHint("Fly to this district and show recorded activity")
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
                Image(systemName: "location").font(.system(size: 10)).foregroundStyle(Theme.accent)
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
                   format: { String(format: "%.2f km² cleared", $0) }, font: Theme.num(11), color: Theme.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct ExploreRecent: View {
    let cells: [UInt64]
    let dates: [UInt64: Date]
    let select: (UInt64) -> Void

    var body: some View {
        InsightCard("Recent discoveries") {
            ForEach(cells, id: \.self) { key in
                Button { select(key) } label: {
                    HStack {
                        Image(systemName: "square.grid.2x2").foregroundStyle(Theme.accent)
                        Text(dates[key]?.formatted(.dateTime.month(.abbreviated).day().hour().minute()) ?? "Unknown date")
                            .font(Theme.num(13))
                        Spacer()
                        Image(systemName: "location").font(.system(size: 10)).foregroundStyle(Theme.accent)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Fly to this cell and show recorded activity")
            }
        }
    }
}

struct ExploreRecordCard: View {
    let selection: ExploreView.Selection
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(selection.title).font(Theme.sans(14, .semibold))
                Ticker(value: Double(selection.records.itemCount), format: { "\(Fmt.integer($0)) recorded items" },
                       font: Theme.num(12), color: Theme.secondary)
                if let date = selection.records.latestDate {
                    Text("Last recorded \(date.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .font(Theme.num(11)).foregroundStyle(Theme.secondary)
                } else if let date = selection.firstSeen {
                    Text("Cleared \(date.formatted(.dateTime.month(.abbreviated).day().year()))")
                        .font(Theme.num(11)).foregroundStyle(Theme.secondary)
                } else {
                    Text("Visit date unknown").font(Theme.sans(11)).foregroundStyle(Theme.secondary)
                }
            }
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close recorded activity")
        }
        .foregroundStyle(Theme.primary)
        .padding(12)
        .surfaceCard()
    }
}
