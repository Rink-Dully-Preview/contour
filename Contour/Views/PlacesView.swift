import SwiftData
import SwiftUI

/// Places Contour has learned, busiest first. One row per real place: spellings that differ only by case, width
/// or spaces and sit within 150 m of each other show as one row, with a Merge action. Tapping a row opens the
/// place screen; renaming one renames every visit in its cluster.
struct PlacesView: View {
    @Bindable var ui: TimelineUIState
    let isFull: Bool
    @Query(sort: \Place.visitCount, order: .reverse) private var places: [Place]
    @Environment(\.modelContext) private var context
    @State private var renaming: PlaceGroup?
    @State private var newName = ""
    @State private var merging: PlaceGroup?
    @State private var tapped = 0

    var body: some View {
        let groups = PlaceGroup.make(places)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    InstrumentLabel(text: "\(groups.count) places")
                    Spacer()
                    InstrumentLabel(text: "\(groups.filter(\.isUserNamed).count) named by you")
                }
                .padding(.bottom, 8)
                ForEach(groups) { group in
                    PlaceRow(group: group) { merging = group }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            tapped += 1
                            ui.showPlace(group.primary)
                        }
                        .contextMenu {
                            Button {
                                ui.showPlace(group.primary)
                            } label: { Label("Open", systemImage: "info.circle") }
                            Button {
                                ui.fly(to: group.primary.center, span: max(500, group.primary.radius * 8))
                            } label: { Label("Show on map", systemImage: "map") }
                            Button {
                                newName = group.name
                                renaming = group
                            } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
                            if group.places.count > 1 {
                                Button {
                                    merging = group
                                } label: { Label("Merge \(group.places.count) spellings", systemImage: "arrow.triangle.merge") }
                            }
                        }
                    Hairline()
                }
                if places.isEmpty {
                    Text("Places appear after your first visits. Rename one and Contour remembers it by location.")
                        .font(Theme.sans(13))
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

struct PlaceRow: View {
    let group: PlaceGroup
    let onMerge: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: group.primary.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.surface))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(group.name).font(Theme.sans(15, .semibold)).lineLimit(1)
                    if group.isUserNamed {
                        Image(systemName: "checkmark.seal").font(.system(size: 10)).foregroundStyle(Theme.tertiary)
                    }
                }
                HStack(spacing: 8) {
                    Text("\(group.visitCount)×")
                        .contentTransition(.numericText())
                    Text(Format.duration(group.totalDuration))
                    if let last = group.lastVisit {
                        Text("last \(last.formatted(.dateTime.month(.abbreviated).day()))")
                    }
                }
                .font(Theme.num(11))
                .monospacedDigit()
                .foregroundStyle(Theme.secondary)
            }
            Spacer()
            if group.places.count > 1 {
                Button(action: onMerge) {
                    Text("Merge")
                        .font(Theme.sans(11, .semibold))
                        .foregroundStyle(Theme.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Theme.surface))
                }
                .buttonStyle(PressScale())
            } else if let locality = group.locality {
                Text(locality).font(Theme.sans(11, .medium)).foregroundStyle(Theme.tertiary)
            }
        }
        .padding(.vertical, 12)
    }
}
