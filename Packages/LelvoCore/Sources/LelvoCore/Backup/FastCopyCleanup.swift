import Foundation

/// Cloud library byte breakdown computed purely from the local SQLite index (zero network calls).
public struct CloudStorageBreakdown: Equatable, Sendable {
    public let photoBytes: Int64
    public let videoBytes: Int64
    public let liveBytes: Int64
    public let previewBytes: Int64
    public let fastVideoBytes: Int64
    public let photoCount: Int
    public let videoCount: Int
    public let liveCount: Int
    public let fastVideoCount: Int

    public var originalTotal: Int64 { photoBytes + videoBytes + liveBytes }
    public var total: Int64 { max(originalTotal + previewBytes + fastVideoBytes, 1) }

    public static func compute(from items: [MediaItem]) -> CloudStorageBreakdown {
        var photoBytes: Int64 = 0, videoBytes: Int64 = 0, liveBytes: Int64 = 0
        var previewBytes: Int64 = 0, fastVideoBytes: Int64 = 0
        var photoCount = 0, videoCount = 0, liveCount = 0, fastVideoCount = 0

        for item in items where item.status == .backedUp {
            let editBytes = item.hasEdit == true ? (item.editedSize ?? 0) : 0
            let origSize = item.fileSize + (item.pairedVideoSize ?? 0) + editBytes
            if item.kind == .video || ((item.duration ?? 0) > 0 && item.pairedVideoSize == nil) {
                videoBytes += origSize
                videoCount += 1
            } else if item.kind == .livePhoto || item.pairedVideoSize != nil {
                liveBytes += origSize
                liveCount += 1
            } else {
                photoBytes += origSize
                photoCount += 1
            }

            let thumbBytes = item.parts("t").reduce(Int64(0)) { $0 + max($1.size, 0) }
            let screenBytes = item.parts("d").reduce(Int64(0)) { $0 + max($1.size, 0) }
            previewBytes += thumbBytes + screenBytes

            let spParts = item.parts("sp")
            if !spParts.isEmpty {
                fastVideoBytes += spParts.reduce(Int64(0)) { $0 + max($1.size, 0) }
                fastVideoCount += 1
            }
        }

        return CloudStorageBreakdown(
            photoBytes: photoBytes,
            videoBytes: videoBytes,
            liveBytes: liveBytes,
            previewBytes: previewBytes,
            fastVideoBytes: fastVideoBytes,
            photoCount: photoCount,
            videoCount: videoCount,
            liveCount: liveCount,
            fastVideoCount: fastVideoCount
        )
    }
}

/// Five-layer safety planner for removing optional fast video copies (`sp`) without ever risking an original photo,
/// original video, edit, Live Photo video, thumbnail, or screen copy (AGENTS.md Rule 1).
public enum FastCopyCleanupPlanner {
    /// Returns ONLY the `sp` object refs that are provably safe to delete for `item`, or `[]` when any safety check
    /// fails (incomplete original, incomplete edit, non-video, not backed up, or any ref overlap with protected roles).
    public static func removableRefs(for item: MediaItem) -> [ObjectRef] {
        guard item.status == .backedUp, item.kind == .video else { return [] }

        // Layer 1: Original video must be present and 100% complete.
        let origParts = item.parts("o")
        let expectedOrig = item.expectedParts?["o"] ?? 1
        guard !origParts.isEmpty, origParts.count == expectedOrig else { return [] }

        // Layer 2: If the video has an edit, the edited copy must also be 100% complete.
        if item.hasEdit == true {
            let editParts = item.parts("e")
            let expectedEdit = item.expectedParts?["e"] ?? 1
            guard !editParts.isEmpty, editParts.count == expectedEdit else { return [] }
        }

        // Layer 3: Must actually have `sp` parts to remove.
        let spParts = item.parts("sp")
        guard !spParts.isEmpty else { return [] }

        // Layer 4: Disjoint-ref guard — refuse completely if any `sp` ref collides with any protected role.
        var protectedRefs = Set<ObjectRef>()
        for role in ["o", "e", "pv", "t", "d"] {
            for part in item.parts(role) {
                protectedRefs.insert(part.ref)
            }
        }
        if let legacyOrig = item.original { protectedRefs.insert(legacyOrig.ref) }
        if let legacyPV = item.pairedVideo { protectedRefs.insert(legacyPV.ref) }
        if let legacyThumb = item.thumbnail { protectedRefs.insert(legacyThumb.ref) }

        let spRefs = spParts.map(\.ref)
        guard spRefs.allSatisfy({ !protectedRefs.contains($0) }) else { return [] }

        return spRefs
    }

    /// Total byte size of the `sp` parts that `removableRefs(for:)` would remove.
    public static func removableBytes(for item: MediaItem) -> Int64 {
        guard !removableRefs(for: item).isEmpty else { return 0 }
        return item.parts("sp").reduce(Int64(0)) { $0 + max($1.size, 0) }
    }
}
