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
                    .font(Theme.mono(10, .medium))
                    .foregroundStyle(Theme.tertiary)
                Spacer()
            }
        }
    }
}
