import CoreLocation
import Foundation
import Photos
import SwiftUI
import UIKit

/// Finds the photos taken during a visit or trip (by time, and for visits by where they were taken).
/// Only local identifiers are stored; the images stay in the photo library.
@MainActor
final class PhotoMatcher {
    static var isAuthorized: Bool {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return s == .authorized || s == .limited
    }

    func requestAccess() async -> Bool {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return s == .authorized || s == .limited
    }

    func assetIDs(for item: TimelineItem) -> [String] {
        guard Self.isAuthorized else { return [] }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@",
                                        item.startDate as NSDate, item.endDate as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: .image, options: options)
        let center = CLLocation(latitude: item.latitude, longitude: item.longitude)
        let reach = item.isVisit ? max(150, item.radius + 120) : 2_000
        var ids: [String] = []
        result.enumerateObjects { asset, _, stop in
            if let taken = asset.location, taken.distance(from: center) > reach && item.isVisit { return }
            ids.append(asset.localIdentifier)
            if ids.count >= 60 { stop.pointee = true }
        }
        return ids
    }

    /// Capture dates of library photos by local identifier. Demo stand-ins and photos no longer in the library
    /// are left out. One metadata fetch; no image is read.
    func creationDates(for ids: [String]) -> [String: Date] {
        let library = ids.filter { !$0.hasPrefix("demo:") }
        guard Self.isAuthorized, !library.isEmpty else { return [:] }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: library, options: nil)
        var dates: [String: Date] = [:]
        result.enumerateObjects { asset, _, _ in
            if let date = asset.creationDate { dates[asset.localIdentifier] = date }
        }
        return dates
    }

    /// Identifiers sorted by capture date, newest first; undated ones sort by `fallback`, then keep their order.
    func sortedNewestFirst(_ ids: [String], fallback: [String: Date] = [:]) -> [String] {
        PlacePhotos.union([ids], dates: creationDates(for: ids), fallback: fallback)
    }

    /// Gathers the photos of every visit to a place into `place.photoIDs` (union by identifier, newest first)
    /// and stamps `place.photosFetchedAt`. A visit is searched in the library only when it never was, or was
    /// searched before it ended; the place list is re-sorted only when the union changed, so opening a place
    /// again costs one in-memory comparison. Pass `searchLibrary: false` for demo data (its photos are drawn
    /// stand-ins already on the visits). Returns whether anything changed; the caller saves.
    @discardableResult
    func gatherPhotos(for place: Place, searchLibrary: Bool) async -> Bool {
        let visits = place.visits.filter(\.isVisit)
        var searched = false
        if searchLibrary && Self.isAuthorized {
            for visit in visits where PlacePhotos.visitNeedsFetch(end: visit.endDate, fetchedAt: visit.photosFetchedAt) {
                if Task.isCancelled { break }
                visit.photoIDs = assetIDs(for: visit)
                visit.photosFetchedAt = Date()
                searched = true
                await Task.yield() // keep scrolling smooth while a long history is searched the first time
            }
        }
        let perVisit = visits.map(\.photoIDs)
        let union = Set(perVisit.joined())
        guard searched || place.photosFetchedAt == nil || union != Set(place.photoIDs) else { return false }
        var fallback: [String: Date] = [:]
        for visit in visits {
            for id in visit.photoIDs where fallback[id] == nil { fallback[id] = visit.startDate }
        }
        place.photoIDs = PlacePhotos.union(perVisit, dates: creationDates(for: Array(union)), fallback: fallback)
        place.photosFetchedAt = Date()
        return true
    }
}

enum PhotoLoader {
    static let manager = PHCachingImageManager()

    static func image(for id: String, size: CGSize) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}

/// A photo from the library, or a drawn stand-in for demo data ("demo:" identifiers).
struct AssetImage: View {
    let id: String
    var targetSize = CGSize(width: 600, height: 600)
    /// Show the whole photo (the full-screen viewer) instead of filling the frame (thumbnails).
    var fit = false
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if id.hasPrefix("demo:") {
                if fit {
                    DemoPhoto(seed: id).aspectRatio(3 / 4, contentMode: .fit)
                } else {
                    DemoPhoto(seed: id)
                }
            } else if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
            } else {
                Rectangle().fill(Color.white.opacity(0.06))
            }
        }
        .task(id: id) {
            guard !id.hasPrefix("demo:"), image == nil else { return }
            image = await PhotoLoader.image(for: id, size: targetSize)
        }
    }
}

/// Deterministic monochrome "photo" for demo days: contour lines over a dark field.
struct DemoPhoto: View {
    let seed: String

    var body: some View {
        Canvas { context, size in
            var hash: UInt64 = 1469598103934665603
            for b in seed.utf8 { hash = (hash ^ UInt64(b)) &* 1099511628211 }
            var rng = SeededRandom(seed: hash)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0x111114)))
            let cx = size.width * rng.uniform(0.3, 0.7), cy = size.height * rng.uniform(0.3, 0.7)
            for k in 0..<12 {
                let r = Double(k + 1) * Double(max(size.width, size.height)) / 11
                var path = Path()
                for i in 0...120 {
                    let a = Double(i) / 120 * 2 * .pi
                    let wobble = 1 + 0.12 * sin(3 * a + Double(k) * 0.7) + 0.06 * sin(5 * a)
                    let p = CGPoint(x: cx + r * wobble * cos(a), y: cy + r * wobble * sin(a) * 0.8)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(.white.opacity(0.10 + 0.04 * Double(k % 3))), lineWidth: 1)
            }
        }
    }
}
