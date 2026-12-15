import MapKit
import SwiftUI

enum HeatmapPalette {
    static let labels = ["1", "2–4", "5–9", "10+"]
    private static let colors = [
        Color(hex: 0x60CEFF), Color(hex: 0xA890FF), Color(hex: 0xF77CBD), Color(hex: 0xFFAB72)
    ]

    static func color(_ level: Int) -> Color { colors[level] }
}

struct HeatmapLayer: MapContent {
    let cells: [HeatmapCell]

    var body: some MapContent {
        // Keyed by zoom and level too: MapKit keeps an element's old shape and colour while its identity stays the same.
        ForEach(cells, id: \.drawID) { cell in
            MapPolygon(coordinates: coordinates(cell))
                .foregroundStyle(HeatmapPalette.color(cell.level).opacity(0.25 + Double(cell.level) * 0.12))
        }
    }

    private func coordinates(_ cell: HeatmapCell) -> [CLLocationCoordinate2D] {
        let tile = FogGrid.coordinates(of: cell.key)
        let bounds = FogGrid.bounds(x: tile.x, y: tile.y, zoom: cell.zoom)
        return [
            CLLocationCoordinate2D(latitude: bounds.minLatitude, longitude: bounds.minLongitude),
            CLLocationCoordinate2D(latitude: bounds.maxLatitude, longitude: bounds.minLongitude),
            CLLocationCoordinate2D(latitude: bounds.maxLatitude, longitude: bounds.maxLongitude),
            CLLocationCoordinate2D(latitude: bounds.minLatitude, longitude: bounds.maxLongitude)
        ]
    }
}

private extension HeatmapCell {
    var drawID: String { "\(zoom)-\(key)-\(level)" }
}
