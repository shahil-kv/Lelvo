import Foundation
import Photos
import LelvoCore

/// What an album's header shows, worked out off the main thread from the album's items (newest first).
struct AlbumHeaderFacts: Equatable {
    /// The newest item on this device, else the newest one: a local photo gives a sharp cover at full width.
    let cover: GalleryEntry?
    let detail: String
    let count: Int
    /// What Play plays, picked the way a memory's photos are. Nil when nothing has a date.
    let story: Memories.Memory?
    let hasPlaces: Bool

    /// Albums with only a few items get a plain title instead of a large cover (option B in the design review).
    static let coverMinimum = 4
    var showsCover: Bool { count >= Self.coverMinimum }

    nonisolated static func make(_ entries: [GalleryEntry]) -> AlbumHeaderFacts {
        var photos = 0, videos = 0
        var story: [Memories.Photo] = []
        story.reserveCapacity(entries.count)
        var hasPlaces = false
        for e in entries {
            if e.isVideo { videos += 1 } else { photos += 1 }
            var lat: Double?, lon: Double?
            if let c = e.asset?.location?.coordinate {
                lat = c.latitude; lon = c.longitude
            } else if let item = e.item, let a = item.latitude, let b = item.longitude, a != 0 || b != 0 {
                lat = a; lon = b
            }
            if lat != nil { hasPlaces = true }
            if let date = e.date { story.append(Memories.Photo(id: e.id, date: date, latitude: lat, longitude: lon)) }
        }
        let dates = entries.compactMap(\.date)
        var parts: [String] = []
        if let first = dates.min(), let last = dates.max() {
            let f = DateIntervalFormatter()
            f.dateStyle = .medium
            f.timeStyle = .none
            parts.append(f.string(from: first, to: last))
        }
        let counts = [(photos, "photo", "photos"), (videos, "video", "videos")]
            .filter { $0.0 > 0 }
            .map { "\($0.0.formatted()) \($0.0 == 1 ? $0.1 : $0.2)" }
            .joined(separator: ", ")
        if !counts.isEmpty { parts.append(counts) }
        return AlbumHeaderFacts(cover: entries.first { $0.asset != nil } ?? entries.first, detail: parts.joined(separator: " · "),
                                count: entries.count, story: Memories.album(story), hasPlaces: hasPlaces)
    }
}
