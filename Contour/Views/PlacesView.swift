import SwiftData
import SwiftUI

/// Places Contour has learned. One row per real place: spellings that differ only by case, width or spaces and sit
/// within 150 m of each other show as one row, with a Merge action. Search and sort sit on top; tapping a row opens
/// the place screen, and each row's menu renames it (renaming one renames every visit in its cluster) or shows it on
/// the map. While this tab is open the map shows the places instead of the day.
struct PlacesView: View {
    private enum Sort: String, CaseIterable { case visits = "Most visited", recent = "Recent", name = "A–Z" }

    @Bindable var ui: TimelineUIState
    let isFull: Bool
    @Query(sort: \Place.visitCount, order: .reverse) private var places: [Place]
    @Environment(\.modelContext) private var context
    @State private var groups: [PlaceGroup] = []
    @State private var sort: Sort = .visits
    @State private var search = ""
    @State private var renaming: PlaceGroup?
    @State private var newName = ""
    @State private var merging: PlaceGroup?
    @State private var tapped = 0

    var body: some View {
        let shown = sorted(filtered(groups))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                controls
                Text(groups.count == 1 ? "1 place" : "\(groups.count) places")
                    .font(Theme.sans(13, .medium)).foregroundStyle(Theme.secondary)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                ForEach(shown) { group in
                    Button {
                        tapped += 1
                        ui.showPlace(group.primary)
                    } label: {
                        PlaceRow(group: group)
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .trailing) { menu(group) }
                    .contextMenu { actions(group) }
                    Hairline()
                }
                if places.isEmpty {
                    Text("Places appear after your first visits. Rename one and Contour remembers it by location.")
                        .font(Theme.sans(14))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 20)
                } else if shown.isEmpty {
                    Text("No place matches “\(search)”.")
                        .font(Theme.sans(14))
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 20)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 40)
        }
        .scrollDisabled(!isFull)
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: tapped)
        // Grouping folds names and measures distances: done when the places change, not on every render.
        .task(id: signature) { groups = PlaceGroup.make(places) }
        .alert("Rename place", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                if let group = renaming {
                    var changed = false
                    for p in group.places where p.applyUserName(newName) { changed = true }
                    if changed { try? context.save() }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Every visit here, past and future, uses this name.")
        }
        .confirmationDialog("Merge into one place?",
                            isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } }),
                            titleVisibility: .visible, presenting: merging) { group in
            Button("Merge \(group.places.count) places") {
                PlaceMerger.merge(group.places, in: context)
                merging = nil
            }
            Button("Cancel", role: .cancel) { merging = nil }
        } message: { group in
            Text("\(group.spellings.joined(separator: ", ")) become \(group.name), with all \(group.visitCount) visits.")
        }
    }

    /// Changes whenever a place is added, removed, renamed, moved or visited.
    private var signature: Int {
        var hasher = Hasher()
        for p in places {
            hasher.combine(p.id)
            hasher.combine(p.name)
            hasher.combine(p.visitCount)
            hasher.combine(p.latitude)
            hasher.combine(p.longitude)
            hasher.combine(p.isUserNamed)
        }
        return hasher.finalize()
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                TextField("Search places", text: $search)
                    .font(Theme.sans(15))
                    .foregroundStyle(Theme.primary)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: Theme.minTap)
            .surfaceCard(cornerRadius: 12)
            PillSegment(selection: $sort, options: Sort.allCases) { $0.rawValue }
        }
    }

    private func filtered(_ groups: [PlaceGroup]) -> [PlaceGroup] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return groups }
        return groups.filter { group in
            group.spellings.contains { $0.localizedCaseInsensitiveContains(query) }
                || group.locality?.localizedCaseInsensitiveContains(query) == true
        }
    }

    private func sorted(_ groups: [PlaceGroup]) -> [PlaceGroup] {
        switch sort {
        case .visits: return groups
        case .recent: return groups.sorted { ($0.lastVisit ?? .distantPast) > ($1.lastVisit ?? .distantPast) }
        case .name: return groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// A visible way to rename: the row's "…" menu (the same actions as a long press).
    private func menu(_ group: PlaceGroup) -> some View {
        Menu { actions(group) } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .frame(width: Theme.minTap, height: Theme.minTap)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More for \(group.name)")
    }

    @ViewBuilder
    private func actions(_ group: PlaceGroup) -> some View {
        Button {
            newName = group.name
            renaming = group
        } label: { Label("Rename", systemImage: "pencil") }
        Button {
            ui.fly(to: group.primary.center, span: max(500, group.primary.radius * 8))
            if ui.detent == .full { withAnimation(Theme.spring) { ui.detent = .half } }
        } label: { Label("Show on map", systemImage: "map") }
        if group.places.count > 1 {
            Button {
                merging = group
            } label: { Label("Merge \(group.places.count) spellings", systemImage: "arrow.triangle.merge") }
        }
    }
}

/// Places that are one real place: the same folded name within 150 m (`PlaceGrouping`).
struct PlaceGroup: Identifiable {
    let places: [Place]
    /// The place the row opens and a merge keeps: user-named first, then the busiest.
    let primary: Place
    let name: String

    var id: UUID { primary.id }
    var isUserNamed: Bool { places.contains(where: \.isUserNamed) }
    var visitCount: Int { places.reduce(0) { $0 + $1.visitCount } }
    var totalDuration: Double { places.reduce(0) { $0 + $1.totalDuration } }
    var lastVisit: Date? { places.compactMap(\.lastVisit).max() }
    var locality: String? { primary.locality ?? places.lazy.compactMap(\.locality).first }
    var spellings: [String] {
        var seen = Set<String>()
        return places.map(\.name).filter { seen.insert($0).inserted }
    }

    /// Groups in the order of the query (busiest first).
    static func make(_ places: [Place]) -> [PlaceGroup] {
        let entries = places.map { PlaceGrouping.Entry(name: $0.name, center: $0.center) }
        return PlaceGrouping.groups(entries).compactMap { (indices: [Int]) -> PlaceGroup? in
            let members = indices.map { places[$0] }
            guard let primary = members.max(by: { a, b in
                if a.isUserNamed != b.isUserNamed { return !a.isUserNamed }
                return a.visitCount < b.visitCount
            }) else { return nil }
            let userNames = members.filter(\.isUserNamed).map(\.name)
            let name = PlaceNames.preferred(userNames.isEmpty ? members.map(\.name) : userNames) ?? primary.name
            return PlaceGroup(places: members, primary: primary, name: name)
        }
    }
}

/// Folds duplicate places into one: visits relinked, numbers summed, photos united, other names kept as aliases.
@MainActor
enum PlaceMerger {
    static func merge(_ places: [Place], in context: ModelContext) {
        guard places.count > 1 else { return }
        let sources = places.map {
            PlaceMerge.Source(name: $0.name, center: $0.center, radius: $0.radius, isUserNamed: $0.isUserNamed,
                              visitCount: $0.visitCount, totalDuration: $0.totalDuration, firstVisit: $0.firstVisit,
                              lastVisit: $0.lastVisit, photoIDs: $0.photoIDs, aliases: $0.aliases)
        }
        guard let r = PlaceMerge.combine(sources) else { return }
        let keep = places[r.keep]
        for (i, other) in places.enumerated() where i != r.keep {
            for visit in Array(other.visits) { visit.place = keep }
            if keep.category == nil { keep.category = other.category }
            if keep.locality == nil { keep.locality = other.locality }
            if let note = other.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                let mine = keep.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                keep.note = mine.isEmpty ? note : mine + "\n\n" + note
            }
            context.delete(other)
        }
        keep.name = r.name
        keep.latitude = r.center.latitude
        keep.longitude = r.center.longitude
        keep.radius = r.radius
        keep.visitCount = r.visitCount
        keep.totalDuration = r.totalDuration
        keep.firstVisit = r.firstVisit
        keep.lastVisit = r.lastVisit
        keep.photoIDs = r.photoIDs
        keep.photosFetchedAt = nil // the place screen re-sorts the united photos by capture time
        keep.aliases = r.aliases
        if r.isUserNamed {
            keep.isUserNamed = true
            keep.sourceRaw = "user"
        }
        try? context.save()
    }
}

extension Place {
    /// The person named this place. The cleaned name is stored; an automatic name it replaces (not just a
    /// different casing of it) is kept as an alias. Returns false for an empty or unchanged name.
    @discardableResult
    func applyUserName(_ raw: String) -> Bool {
        let clean = PlaceNames.clean(raw)
        guard !clean.isEmpty, clean != name || !isUserNamed else { return false }
        let old = PlaceNames.clean(name)
        if !old.isEmpty, old != "Unknown place", !PlaceNames.same(old, clean),
           !aliases.contains(where: { PlaceNames.same($0, old) }) {
            aliases.append(old)
        }
        aliases.removeAll { PlaceNames.same($0, clean) }
        name = clean
        isUserNamed = true
        sourceRaw = "user"
        return true
    }
}

/// The SF Symbol for a place on the list and map: towers and landmarks are buildings, museums keep their columns.
extension Place {
    var listSymbol: String { category == "landmark" ? "building.2" : symbol }
}

struct PlaceRow: View {
    let group: PlaceGroup

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: group.primary.listSymbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.surface))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(group.name).font(Theme.sans(16, .semibold)).foregroundStyle(Theme.primary).lineLimit(1)
                    if group.isUserNamed {
                        Image(systemName: "checkmark.seal").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                            .accessibilityLabel("Named by you")
                    }
                    Spacer(minLength: 6)
                    if group.places.count > 1 {
                        Text("\(group.places.count) spellings").font(Theme.sans(12, .medium)).foregroundStyle(Theme.accent)
                    } else if let locality = group.locality {
                        Text(locality).font(Theme.sans(13)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                Text(details)
                    .font(Theme.num(13))
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            // Room for the row's "…" menu, which sits over this edge.
            Color.clear.frame(width: 30, height: 1)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the place")
    }

    /// "12 visits · 10h 31m · Yesterday".
    private var details: String {
        var parts = [group.visitCount == 1 ? "1 visit" : "\(group.visitCount) visits", Format.duration(group.totalDuration)]
        if let last = group.lastVisit { parts.append(Self.relative(last)) }
        return parts.joined(separator: " · ")
    }

    private static func relative(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}
