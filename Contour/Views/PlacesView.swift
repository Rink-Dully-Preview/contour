import SwiftData
import SwiftUI

/// Places Contour has learned, busiest first. Renaming one renames every visit in its cluster.
struct PlacesView: View {
    @Bindable var ui: TimelineUIState
    let isFull: Bool
    @Query(sort: \Place.visitCount, order: .reverse) private var places: [Place]
    @Environment(\.modelContext) private var context
    @State private var renaming: Place?
    @State private var newName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    InstrumentLabel(text: "\(places.count) places")
                    Spacer()
                    InstrumentLabel(text: "\(places.filter(\.isUserNamed).count) named by you")
                }
                .padding(.bottom, 8)
                ForEach(places) { place in
                    PlaceRow(place: place)
                        .contentShape(Rectangle())
                        .onTapGesture { ui.fly(to: place.center, span: max(500, place.radius * 8)) }
                        .contextMenu {
                            Button {
                                newName = place.name
                                renaming = place
                            } label: { Label("Rename", systemImage: "character.cursor.ibeam") }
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
        .alert("Rename place", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                if let p = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    p.name = newName.trimmingCharacters(in: .whitespaces)
                    p.isUserNamed = true
                    p.sourceRaw = "user"
                    try? context.save()
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Every visit here, past and future, uses this name.")
        }
    }
}

struct PlaceRow: View {
    let place: Place

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: place.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(place.name).font(Theme.sans(15, .semibold)).lineLimit(1)
                    if place.isUserNamed {
                        Image(systemName: "checkmark.seal").font(.system(size: 10)).foregroundStyle(Theme.tertiary)
                    }
                }
                HStack(spacing: 8) {
                    Text("\(place.visitCount)×")
                    Text(Format.duration(place.totalDuration))
                    if let last = place.lastVisit {
                        Text("last \(last.formatted(.dateTime.month(.abbreviated).day()))")
                    }
                }
                .font(Theme.mono(11))
                .monospacedDigit()
                .foregroundStyle(Theme.secondary)
            }
            Spacer()
            if let locality = place.locality {
                Text(locality.uppercased()).font(Theme.mono(9, .medium)).foregroundStyle(Theme.tertiary)
            }
        }
        .padding(.vertical, 12)
    }
}
