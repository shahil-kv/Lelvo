import Foundation
import Photos
import LelvoCore

/// Smart cleanup (#16C): screenshots, large videos, and low-quality shots on this device, plus a cheap burst
/// estimate for the paywall teaser. Exact cloud/phone duplicates stay in `DuplicatesView` (free). Nothing is
/// deleted here — the view selects and confirms.
final class SmartCleanupService: @unchecked Sendable {
    /// Videos at least this long, or this large, count as "large" for cleanup.
    static var largeVideoSeconds: TimeInterval { SmartCleanupPolicy.largeVideoSeconds }
    static var largeVideoBytes: Int64 { SmartCleanupPolicy.largeVideoBytes }
    /// Vision aesthetics under this (iOS 18 / macOS 15) count as blurry / low quality.
    static var blurryScoreCeiling: Double { SmartCleanupPolicy.blurryScoreCeiling }

    struct Item: Identifiable, Sendable {
        let id: String
        let asset: PHAsset
        let bytes: Int64
        let subtitle: String
    }

    struct Report: Sendable {
        var screenshots: [Item] = []
        var largeVideos: [Item] = []
        var blurry: [Item] = []
        /// Time-clustered burst extras (no Vision) — count and rough bytes for Free estimate before Plus similar scan.
        var burstExtras: Int = 0
        var burstBytes: Int64 = 0

        var screenshotsBytes: Int64 { screenshots.reduce(0) { $0 + $1.bytes } }
        var largeVideosBytes: Int64 { largeVideos.reduce(0) { $0 + $1.bytes } }
        var blurryBytes: Int64 { blurry.reduce(0) { $0 + $1.bytes } }

        var proBytes: Int64 {
            screenshotsBytes + largeVideosBytes + blurryBytes + burstBytes
        }

        var isEmpty: Bool {
            screenshots.isEmpty && largeVideos.isEmpty && blurry.isEmpty && burstExtras == 0
        }
    }

    private let photos: PhotoLibraryService
    private let store: LibraryStore

    init(photos: PhotoLibraryService, store: LibraryStore) {
        self.photos = photos
        self.store = store
    }

    /// Scans the device library off the main thread. Defers `PHAssetResource.assetResources(for:)` XPC calls to only
    /// matched items (screenshots, videos, low-quality shots, and burst extras) so 50k-photo libraries scan in < 1 s.
    /// [excluding]: device photo ids that never show here (Locked Folder).
    func scan(excluding: Set<String> = []) -> Report {
        guard PhotoLibraryService.hasAccess else { return Report() }
        var report = Report()
        let facts = (try? store.photoFacts()) ?? [:]
        var imageCandidates: [SimilarPhotos.Candidate] = []
        var imageAssets: [String: PHAsset] = [:]
        var cachedBytes: [String: Int64] = [:]

        func fileBytes(_ asset: PHAsset) -> Int64 {
            let id = asset.localIdentifier
            if let existing = cachedBytes[id] { return existing }
            let computed = Self.bytes(of: asset)
            cachedBytes[id] = computed
            return computed
        }

        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            let id = asset.localIdentifier
            if excluding.contains(id) { return }

            if asset.mediaSubtypes.contains(.photoScreenshot) {
                let bytes = fileBytes(asset)
                report.screenshots.append(Item(id: id, asset: asset, bytes: bytes,
                                               subtitle: Format.bytes(bytes)))
                return
            }

            if asset.mediaType == .video {
                let bytes = fileBytes(asset)
                if SmartCleanupPolicy.isLargeVideo(durationSeconds: asset.duration, bytes: bytes) {
                    let clock = SmartCleanupPolicy.formatDuration(seconds: asset.duration)
                    report.largeVideos.append(Item(id: id, asset: asset, bytes: bytes,
                                                   subtitle: "\(clock) · \(Format.bytes(bytes))"))
                }
                return
            }

            if asset.mediaType == .image, let date = asset.creationDate {
                imageAssets[id] = asset
                imageCandidates.append(.init(id: id, date: date,
                                             pixels: asset.pixelWidth * asset.pixelHeight,
                                             favorite: asset.isFavorite))
                let fact = facts[id]
                if SmartCleanupPolicy.isBlurry(aestheticScore: fact?.score, isUtility: fact?.utility == true) {
                    let bytes = fileBytes(asset)
                    report.blurry.append(Item(id: id, asset: asset, bytes: bytes,
                                              subtitle: "Low quality · \(Format.bytes(bytes))"))
                }
            }
        }

        // Biggest first so the list feels useful immediately.
        report.screenshots.sort { $0.bytes > $1.bytes }
        report.largeVideos.sort { $0.bytes > $1.bytes }
        report.blurry.sort { $0.bytes > $1.bytes }

        // Burst teaser without Vision: every photo after the first in a time run is an "extra".
        for run in SimilarPhotos.runs(imageCandidates) {
            guard run.count > 1 else { continue }
            let extras = run.dropFirst()
            report.burstExtras += extras.count
            report.burstBytes += extras.reduce(0) { sum, candidate in
                guard let asset = imageAssets[candidate.id] else { return sum }
                return sum + fileBytes(asset)
            }
        }

        return report
    }

    static func bytes(of asset: PHAsset) -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        var total: Int64 = 0
        for r in resources {
            total += (r.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
        }
        return total
    }
}
