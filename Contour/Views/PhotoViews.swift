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
                    ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                        Button {
                            withAnimation(Theme.spring) { ui.expandedPhotoID = id }
                        } label: {
                            thumbnail(id)
                        }
                        .buttonStyle(PressScale())
                        .accessibilityLabel("Photo \(index + 1) of \(ids.count)")
                        .accessibilityHint("Opens it full screen")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder
    private func thumbnail(_ id: String) -> some View {
        if ui.expandedPhotoID != id {
            AssetImage(id: id, targetSize: CGSize(width: 240, height: 240))
                .matchedGeometryEffect(id: "photo-\(id)", in: ns)
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Color.clear.frame(width: 96, height: 96)
        }
    }
}

/// Full-screen photos over everything, grown from the tapped thumbnail: opaque black, the whole photo, swipe
/// sideways between the item's photos, swipe down or the close button to leave.
struct PhotoViewer: View {
    let ids: [String]
    @Binding var current: String?
    /// "Yoyogi Park · 07:50".
    let caption: String
    let ns: Namespace.ID
    let onClose: () -> Void
    @State private var drag: CGFloat = 0

    private var position: Int { (ids.firstIndex { $0 == current } ?? 0) + 1 }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
                .opacity(1 - min(0.6, Double(abs(drag)) / 500))
                .ignoresSafeArea()
                .transition(.opacity)
            TabView(selection: $current) {
                ForEach(ids, id: \.self) { id in
                    AssetImage(id: id, targetSize: CGSize(width: 1_600, height: 1_600), fit: true)
                        .modifier(PhotoMatch(id: id, ns: ns, active: current == id))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .tag(Optional(id))
                        .accessibilityLabel(caption)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: max(0, drag))
            .simultaneousGesture(dismissDrag)
            .ignoresSafeArea()
            topBar
            Text(caption)
                .font(Theme.sans(14, .medium))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 24)
                .opacity(drag > 0 ? 0 : 1)
        }
        .sensoryFeedback(.selection, trigger: current)
        .accessibilityAction(.escape, onClose)
    }

    private var topBar: some View {
        HStack {
            if ids.count > 1 {
                Text("\(position) of \(ids.count)")
                    .font(Theme.num(14, .medium))
                    .foregroundStyle(Theme.secondary)
                    .contentTransition(.numericText())
                    .animation(Theme.snap, value: position)
            }
            Spacer()
            InstrumentButton(symbol: "xmark", label: "Close photo", action: onClose)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .opacity(drag > 0 ? 0 : 1)
    }

    /// Pull down to close; a short pull springs back.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                drag = value.translation.height
            }
            .onEnded { value in
                if value.translation.height > 120 || value.predictedEndTranslation.height > 260 {
                    onClose()
                } else {
                    withAnimation(Theme.snap) { drag = 0 }
                }
            }
    }
}

/// Ties only the photo on screen to its thumbnail: a page that is not showing must not take a thumbnail's frame.
private struct PhotoMatch: ViewModifier {
    let id: String
    let ns: Namespace.ID
    let active: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.matchedGeometryEffect(id: "photo-\(id)", in: ns)
        } else {
            content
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
                InstrumentButton(symbol: "xmark", label: "Close photo") { dismiss() }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        }
        .sensoryFeedback(.selection, trigger: current)
        .preferredColorScheme(.dark)
    }
}
