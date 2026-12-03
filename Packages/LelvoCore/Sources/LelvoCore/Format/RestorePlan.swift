import Foundation

/// What a restore into Photos needs for one item, and how each stored file goes back (docs/CLOUD_FORMAT.md §2).
/// The goal is the photo as it was: the untouched original, its edit shown and revertible, the RAW of a RAW + JPEG
/// pair, the Live Photo's video, favourite, hidden and albums. Items backed up before some of these were stored come
/// back with what they have.
public struct RestorePlan: Equatable, Sendable {
    /// The rendered edit, applied as a revertible edit on top of the original.
    public struct Edit: Equatable, Sendable {
        /// The rendered still or video (role `e`).
        public var rendered: String = "e"
        /// Photos' own adjustment data (role `ad`), when it was backed up.
        public var adjustment: String?
        /// An edited Live Photo's rendered video (role `epv`), when it was backed up.
        public var pairedVideo: String?

        public init(rendered: String = "e", adjustment: String? = nil, pairedVideo: String? = nil) {
            self.rendered = rendered
            self.adjustment = adjustment
            self.pairedVideo = pairedVideo
        }
    }

    public var kind: MediaKind
    public var original = "o"
    /// The Live Photo's video (role `pv`).
    public var pairedVideo: String?
    /// The RAW of a RAW + JPEG pair (role `ra`).
    public var rawAlternate: String?
    public var edit: Edit?
    /// Albums that didn't fit the caption are in role `md`.
    public var metadata: String?
    public var favorite: Bool
    public var hidden: Bool
    public var albums: [String]

    /// The files to download, original first.
    public var downloads: [String] {
        [original, pairedVideo, rawAlternate, edit?.rendered, edit?.adjustment, edit?.pairedVideo, metadata].compactMap { $0 }
    }

    public static func make(for item: MediaItem) -> RestorePlan {
        let legacy = item.cloudParts == nil
        func has(_ role: String) -> Bool { !legacy && !item.parts(role).isEmpty }
        var plan = RestorePlan(kind: item.kind, favorite: item.favorite == true, hidden: item.hidden == true, albums: item.albums ?? [])
        if item.kind == .livePhoto, legacy ? item.pairedVideo != nil : has("pv") { plan.pairedVideo = "pv" }
        if item.kind != .video, has("ra") { plan.rawAlternate = "ra" }
        if item.hasEdit == true, has("e") {
            plan.edit = Edit(adjustment: has("ad") ? "ad" : nil,
                             pairedVideo: item.kind == .livePhoto && has("epv") ? "epv" : nil)
        }
        if has("md") { plan.metadata = "md" }
        return plan
    }

    /// Total bytes this item's restore plan will download (original, paired video, RAW alternate, edit, metadata).
    public static func estimatedBytes(for item: MediaItem) -> Int64 {
        let plan = make(for: item)
        var total = item.fileSize
        if let pv = plan.pairedVideo {
            total += item.pairedVideoSize ?? item.parts(pv).reduce(0) { $0 + $1.size }
        }
        if let ra = plan.rawAlternate {
            total += item.parts(ra).reduce(0) { $0 + $1.size }
        }
        if let edit = plan.edit {
            total += item.editedSize ?? item.parts(edit.rendered).reduce(0) { $0 + $1.size }
            if let ad = edit.adjustment { total += item.parts(ad).reduce(0) { $0 + $1.size } }
            if let epv = edit.pairedVideo { total += item.parts(epv).reduce(0) { $0 + $1.size } }
        }
        if let md = plan.metadata {
            total += item.parts(md).reduce(0) { $0 + $1.size }
        }
        return total
    }

    /// Plain-English result alert for a bulk "Save all to Photos" run.
    public struct SaveAllSummary: Equatable, Sendable {
        public let title: String
        public let message: String
    }

    public static func saveAllSummary(saved: Int, failed: Int, total: Int, stopped: Bool, stopReason: String? = nil, libraryName: String = "your backup") -> SaveAllSummary {
        if stopped {
            let title = stopReason != nil ? "Paused" : "Stopped"
            if let stopReason {
                let progress = saved > 0
                    ? "\(saved) of \(total) saved so far. Tap Save again to continue."
                    : "Tap Save again when ready."
                return SaveAllSummary(title: title, message: "\(stopReason) \(progress)")
            }
            if saved == 0 {
                return SaveAllSummary(title: title, message: "Nothing was saved yet. Tap Save again to start.")
            }
            return SaveAllSummary(title: title, message: "\(saved) of \(total) saved to Photos. Tap Save again to continue with the rest.")
        }
        if failed == 0 {
            return SaveAllSummary(title: "Saved \(saved) to Photos",
                                  message: "They're in Photos, linked to your backup.")
        }
        if saved == 0 {
            let noun = failed == 1 ? "this item" : "\(failed) items"
            return SaveAllSummary(title: "Couldn't save \(noun)",
                                  message: "See the list below. They're still in \(libraryName).")
        }
        return SaveAllSummary(title: "Saved \(saved) to Photos",
                              message: "\(failed) couldn't be saved; see the list below. Tap Save again to retry.")
    }
}
