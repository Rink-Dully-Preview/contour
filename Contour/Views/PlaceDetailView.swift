import SwiftUI

/// The place screen (issue #8): photos taken there, notes and connected items, visit stats.
/// Presented by `MapTimelineView` when `ui.placeDetail` is set (`ui.showPlace(_:)`).
struct PlaceDetailView: View {
    @Bindable var ui: TimelineUIState
    let place: Place

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(place.name).font(Theme.sans(22, .semibold)).foregroundStyle(Theme.primary)
            Text("\(place.visitCount) visits").font(Theme.num(13)).foregroundStyle(Theme.secondary)
            Spacer()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .preferredColorScheme(.dark)
    }
}
