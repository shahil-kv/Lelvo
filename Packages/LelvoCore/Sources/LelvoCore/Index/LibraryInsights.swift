import Foundation

/// Step 11: Offline Travel Mode (Pinned Albums) + Library Insights (year breakdown & storage stats).
public struct OfflinePinPlan: Codable, Equatable, Sendable {
    public var pinnedAlbumIds: Set<String>
    public var pinFavorites: Bool

    public init(pinnedAlbumIds: Set<String> = [], pinFavorites: Bool = false) {
        self.pinnedAlbumIds = pinnedAlbumIds
        self.pinFavorites = pinFavorites
    }

    /// Returns `true` if `item` should stay pinned in local disk cache (exempt from LRU eviction) for offline travel.
    public func isPinned(isPlus: Bool, isFavorite: Bool, albums: [String]) -> Bool {
        guard isPlus else { return false }
        if pinFavorites && isFavorite { return true }
        return albums.contains { pinnedAlbumIds.contains($0) }
    }
}

public struct YearInsight: Equatable, Identifiable, Sendable {
    public var id: Int { year }
    public let year: Int
    public let itemCount: Int
    public let totalBytes: Int64

    public init(year: Int, itemCount: Int, totalBytes: Int64) {
        self.year = year
        self.itemCount = itemCount
        self.totalBytes = totalBytes
    }
}

public struct LibraryInsightsReport: Equatable, Sendable {
    public let totalItems: Int
    public let totalBytes: Int64
    public let photoCount: Int
    public let videoCount: Int
    public let livePhotoCount: Int
    public let geotaggedCount: Int
    public let byYear: [YearInsight]

    public init(
        totalItems: Int,
        totalBytes: Int64,
        photoCount: Int,
        videoCount: Int,
        livePhotoCount: Int,
        geotaggedCount: Int,
        byYear: [YearInsight]
    ) {
        self.totalItems = totalItems
        self.totalBytes = totalBytes
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.livePhotoCount = livePhotoCount
        self.geotaggedCount = geotaggedCount
        self.byYear = byYear
    }
}

public enum LibraryInsights {
    public struct Sample: Sendable {
        public let createdAt: Date?
        public let bytes: Int64
        public let isVideo: Bool
        public let isLivePhoto: Bool
        public let hasLocation: Bool

        public init(createdAt: Date?, bytes: Int64, isVideo: Bool, isLivePhoto: Bool, hasLocation: Bool) {
            self.createdAt = createdAt
            self.bytes = bytes
            self.isVideo = isVideo
            self.isLivePhoto = isLivePhoto
            self.hasLocation = hasLocation
        }
    }

    public static func compute(from samples: [Sample], calendar: Calendar = Calendar(identifier: .gregorian)) -> LibraryInsightsReport {
        var totalBytes: Int64 = 0
        var photos = 0, videos = 0, live = 0, geo = 0
        var yearCounts: [Int: (count: Int, bytes: Int64)] = [:]

        for s in samples {
            totalBytes += max(0, s.bytes)
            if s.isLivePhoto { live += 1 }
            else if s.isVideo { videos += 1 }
            else { photos += 1 }
            if s.hasLocation { geo += 1 }
            if let date = s.createdAt {
                let y = calendar.component(.year, from: date)
                let cur = yearCounts[y] ?? (0, 0)
                yearCounts[y] = (cur.count + 1, cur.bytes + max(0, s.bytes))
            }
        }

        let byYear = yearCounts
            .map { YearInsight(year: $0.key, itemCount: $0.value.count, totalBytes: $0.value.bytes) }
            .sorted { $0.year > $1.year }

        return LibraryInsightsReport(
            totalItems: samples.count,
            totalBytes: totalBytes,
            photoCount: photos,
            videoCount: videos,
            livePhotoCount: live,
            geotaggedCount: geo,
            byYear: byYear
        )
    }
}
