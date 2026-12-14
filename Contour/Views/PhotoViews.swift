import SwiftUI

/// Thumbnails of the photos taken during an item. Tapping one grows it into the full viewer (matched geometry).
struct PhotoStrip: View {
    let ids: [String]
    @Bindable var ui: TimelineUIState
    let ns: Namespace.ID

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel(text: "Photos · \(ids.count)")
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(ids, id: \.self) { id in
                        ZStack {
                            if ui.expandedPhotoID != id {
                                AssetImage(id: id, targetSize: CGSize(width: 240, height: 240))
                                    .matchedGeometryEffect(id: "photo-\(id)", in: ns)
                                    .frame(width: 96, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            } else {
                                Color.clear.frame(width: 96, height: 96)
                            }
                        }
                        .onTapGesture {
                            withAnimation(Theme.spring) { ui.expandedPhotoID = id }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// Full-size photo over everything, grown from its thumbnail.
struct PhotoViewer: View {
    let id: String
    let ns: Namespace.ID
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.94)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)
                .transition(.opacity)
            VStack(spacing: 12) {
                Spacer()
                AssetImage(id: id, targetSize: CGSize(width: 1_600, height: 1_600))
                    .matchedGeometryEffect(id: "photo-\(id)", in: ns)
                    .frame(maxWidth: .infinity)
                    .frame(height: 460)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 14)
                    .onTapGesture(perform: onClose)
                Text(id.hasPrefix("demo:") ? "DEMO PHOTO" : "TAP TO CLOSE")
                    .font(Theme.num(10, .medium))
                    .foregroundStyle(Theme.tertiary)
                Spacer()
            }
        }
    }
}

/// A photo picked on the place screen, for `fullScreenCover(item:)`.
struct PhotoPick: Identifiable, Equatable {
    let id: String
}

/// The photos taken at a place: a square grid, newest first. Thumbnails load on demand as they scroll in.
struct PlacePhotoGrid: View {
    let ids: [String]
    let onOpen: (String) -> Void
    /// How many show before "Show all", so a busy place does not bury the rest of the screen.
    var initialLimit = 24
    @State private var showAll = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 3)

    var body: some View {
        let shown = showAll ? ids : Array(ids.prefix(initialLimit))
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(shown, id: \.self) { id in
                    Button { onOpen(id) } label: {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay { AssetImage(id: id, targetSize: CGSize(width: 300, height: 300)) }
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScale())
                }
            }
            if ids.count > initialLimit {
                Button {
                    withAnimation(Theme.spring) { showAll.toggle() }
                } label: {
                    Text(showAll ? "Show fewer" : "Show all \(ids.count)")
                        .font(Theme.sans(13, .medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.vertical, 6)
                }
                .buttonStyle(PressScale())
                .sensoryFeedback(.selection, trigger: showAll)
            }
        }
    }
}

/// Full-screen photos of a place: swipe between them, tap or the close button to leave.
struct PlacePhotoViewer: View {
    let ids: [String]
    @State private var current: String
    @Environment(\.dismiss) private var dismiss

    init(ids: [String], start: String) {
        self.ids = ids
        _current = State(initialValue: start)
    }

    private var position: Int { (ids.firstIndex(of: current) ?? 0) + 1 }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(ids, id: \.self) { id in
                    AssetImage(id: id, targetSize: CGSize(width: 1_600, height: 1_600), fit: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { dismiss() }
                        .tag(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            HStack {
                Text("\(position) of \(ids.count)")
                    .font(Theme.num(13, .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
                    .contentTransition(.numericText())
                    .animation(Theme.snap, value: position)
                Spacer()
                InstrumentButton(symbol: "xmark") { dismiss() }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        }
        .sensoryFeedback(.selection, trigger: current)
        .preferredColorScheme(.dark)
    }
}
