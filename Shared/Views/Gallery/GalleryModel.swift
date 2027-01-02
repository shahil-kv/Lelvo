import Foundation
import Photos
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import LelvoCore

/// One tile in the unified timeline: a phone asset, a cloud item, or both.
struct GalleryEntry: Identifiable, Equatable, Hashable {
    let id: String
    let date: Date?
    let asset: PHAsset?
    let item: MediaItem?

    var isVideo: Bool { asset.map { $0.mediaType == .video } ?? (item?.kind == .video) }
    var isLive: Bool { asset.map { $0.mediaSubtypes.contains(.photoLive) } ?? (item?.kind == .livePhoto) }
    var duration: Double? { asset?.duration ?? item?.duration }
    var isCloudOnly: Bool { asset == nil }
    /// Photos decides for an item on this device; otherwise the Telegram library's favorite note.
    var isFavorite: Bool { asset?.isFavorite ?? (item?.favorite == true) }

    var badge: BackupBadge {
        guard let item else { return .phoneOnly }
        switch item.status {
        case .backedUp:
            if item.sizeClass == .uploadOnly { return .viewNeedsV2 }
            return asset == nil ? .cloudOnly : .backedUp
        case .tooLarge: return .tooLarge
        case .queued: return .waiting
        case .uploading: return .uploading
        case .failed: return .failed
        // Deleted from the cloud: only the phone copy is left.
        case .trashed: return .phoneOnly
        }
    }

    var accessibilityLabel: String {
        let kind = isVideo ? "Video" : (isLive ? "Live Photo" : "Photo")
        return "\(kind)\(isFavorite ? ", Favorite" : ""), \(Format.date(date, style: .long, time: .short)), \(badge.label)"
    }

    static func == (a: GalleryEntry, b: GalleryEntry) -> Bool { a.id == b.id && a.item == b.item && a.asset == b.asset }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// What a grid shows: the whole timeline, or a smart/device album.
enum GalleryFilter: Hashable {
    case videos, livePhotos, favorites, inCloud, cloudOnly, notBackedUp
    case album(title: String, localIds: Set<String>, cloudKey: String? = nil, albumId: String? = nil)
    /// Photos in the order they were added/saved to this device (AirDrop, downloads, saves), newest saved first.
    case recentlySaved(localIds: [String])
    /// Search results and other fixed sets of timeline entries, by entry id.
    case matching(title: String, ids: Set<String>)
    /// Locked folder (synced `MediaItem.locked` + pending phone-only; source is `GalleryModel.allEntries`).
    case locked

    var title: String {
        switch self {
        case .videos: return "Videos"
        case .livePhotos: return "Live Photos"
        case .favorites: return "Favorites"
        case .inCloud: return "In the cloud"
        case .cloudOnly: return "Only in the cloud"
        case .notBackedUp: return "Not backed up"
        case .album(let t, _, _, _): return t
        case .recentlySaved: return "Recently Saved"
        case .matching(let t, _): return t
        case .locked: return "Locked"
        }
    }

    /// Filters that read items hidden from the main timeline must use `allEntries`.
    var needsAllEntries: Bool {
        if case .locked = self { return true }
        return false
    }

    func matches(_ e: GalleryEntry) -> Bool {
        switch self {
        case .videos: return e.isVideo
        case .livePhotos: return e.isLive
        case .favorites: return e.asset?.isFavorite == true || e.item?.favorite == true
        case .inCloud: return e.badge == .backedUp || e.badge == .cloudOnly
        case .cloudOnly: return e.isCloudOnly
        case .notBackedUp: return [.phoneOnly, .waiting, .failed].contains(e.badge)
        case .matching(_, let ids): return ids.contains(e.id)
        case .locked: return true // caller already restricted the source to locked ids
        case .album(let title, let ids, let cloudKey, _):
            if let local = e.asset?.localIdentifier, ids.contains(local) { return true }
            guard let itemAlbums = e.item?.albums else { return false }
            if let cloudKey {
                if itemAlbums.contains(cloudKey) { return true }
                // For nested albums (encoded with folder path), only match exact path so `2016 › Trip` never pulls in `2017 › Trip`.
                if AlbumFolderTree.isNestedPath(cloudKey) { return false }
            }
            return itemAlbums.contains(title)
        case .recentlySaved(let order):
            return e.asset.map { order.contains($0.localIdentifier) } == true
        }
    }
}

struct GallerySection: Identifiable {
    let id: String
    let title: String
    let entries: [GalleryEntry]
}

@MainActor
final class GalleryModel: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published private(set) var sections: [GallerySection] = []
    @Published private(set) var entries: [GalleryEntry] = []
    /// Full timeline including Locked folder items (main `entries` hide those).
    private(set) var allEntries: [GalleryEntry] = []
    @Published private(set) var loaded = false
    /// Bumped on every reload, so views can recompute derived data without comparing entries.
    @Published private(set) var revision = 0
    /// Entries updated in-place on the most recent incremental refresh (e.g. 1–5 backup badge updates).
    /// Non-empty when structure (`sectionIds` and entry order) did NOT change, allowing `NativePhotoGrid` to
    /// patch only those K entries in O(K) instead of rebuilding a 27k-entry dictionary on every upload.
    private(set) var lastPatchedEntries: [GalleryEntry] = []
    /// Bumped whenever `sections` changes (reload or regrouping), for views that mirror them.
    @Published private(set) var sectionsRevision = 0
    /// Bumped whenever Locked Folder filtering changes `entries`, so derived views purge locked items immediately
    /// even when ordinary backup refreshes are deferred.
    @Published private(set) var lockedRevision = 0
    @Published var authorization = PhotoLibraryService.authorizationStatus

    private let env = AppEnvironment.shared
    private let source = TimelineSource()
    private var reloadTask: Task<Void, Never>?
    /// Changes waiting for the next throttled refresh (see `scheduleReload`).
    private var pending = TimelineSource.Changes()
    /// One refresh at a time: each compares against what the one before it showed.
    private var refreshing = false, refreshAgain = false
    /// Whether the user is viewing a timeline-backed tab (not the Backup tab or backgrounded).
    private var timelineVisible = true
    /// Whether a backup run is actively uploading or starting.
    private var backupActive = false
    /// Duration of the previous `refreshOnce` pass, used to space refreshes so slow merges never loop back-to-back.
    private var lastRefreshDuration: TimeInterval = 0
    private var observer: NSObjectProtocol?
    private var lockedObserver: NSObjectProtocol?
    private var grouping: Grouping = .day

    enum Grouping: Equatable {
        case day, month, year
        /// Denser grids group by month so date headers always stay visible instead of vanishing into a dateless wall.
        init(columns: Int) { self = columns >= 6 ? .month : .day }
    }

    private var availabilityObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var registered = false

    override init() {
        super.init()
        observer = NotificationCenter.default.addObserver(forName: LibraryStore.didChange, object: nil, queue: .main) { [weak self] note in
            let ids = LibraryStore.changedIds(note)
            Task { @MainActor in
                guard let self else { return }
                if let ids { self.pending.itemIds.formUnion(ids) } else { self.pending.everything = true }
                self.scheduleReload()
            }
        }
        lockedObserver = NotificationCenter.default.addObserver(forName: LockedFolderStore.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refilterLocked() }
        }
        // Photos answering (or not) changes what the timeline can show.
        availabilityObserver = NotificationCenter.default.addObserver(forName: PhotoAvailability.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.registerForChangesIfNeeded()
                await self?.reload()
            }
        }
        // Returning from Settings after granting Photos access, or after setting the System Photo Library on Mac.
        #if os(iOS)
        let activeName = UIApplication.didBecomeActiveNotification
        #else
        let activeName = NSApplication.didBecomeActiveNotification
        #endif
        activeObserver = NotificationCenter.default.addObserver(forName: activeName, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleBecameActive() }
        }
        PhotoAvailability.probeIfNeeded()
        registerForChangesIfNeeded()
    }

    deinit {
        if registered { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let lockedObserver { NotificationCenter.default.removeObserver(lockedObserver) }
        if let availabilityObserver { NotificationCenter.default.removeObserver(availabilityObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    /// Re-checks Photos authorization and availability on app focus so newly granted access or a newly set System
    /// Photo Library loads immediately without quitting and reopening the app.
    func handleBecameActive() {
        let current = PhotoLibraryService.authorizationStatus
        let authChanged = current != authorization
        if authChanged {
            authorization = current
            if current == .authorized || current == .limited {
                PhotoAvailability.reset()
            }
        } else {
            PhotoAvailability.recheckIfNeeded()
        }
        let wasRegistered = registered
        registerForChangesIfNeeded()
        if authChanged || (!wasRegistered && registered) {
            Task { await reload() }
        }
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            pending.photoChanges.append(changeInstance)
            scheduleReload()
            NotificationCenter.default.post(name: .photoLibraryChanged, object: nil)
        }
    }

    private var regroupTask: Task<Void, Never>?

    /// Regroups off the main thread (a pinch must not stall the first scroll after it).
    func setGrouping(_ g: Grouping) {
        guard g != grouping else { return }
        grouping = g
        regroupTask?.cancel()
        regroupTask = nil
        // Before the first load completes, `refreshOnce` will group with `self.grouping`.
        guard loaded, !entries.isEmpty else { return }
        let entries = self.entries
        let rev = self.revision
        regroupTask = Task {
            let sections = await Task.detached(priority: .userInitiated) { Self.group(entries, grouping: g) }.value
            guard !Task.isCancelled, self.grouping == g, self.revision == rev else { return }
            self.sections = sections
            sectionsRevision += 1
        }
    }

    /// Updates whether the user is currently viewing a timeline-backed screen; flushes deferred changes when shown.
    func setTimelineVisible(_ visible: Bool) {
        guard visible != timelineVisible else { return }
        timelineVisible = visible
        if visible { flushDeferredIfNeeded() }
    }

    /// Updates whether a backup is active; flushes deferred changes once the backup stops.
    func setBackupActive(_ active: Bool) {
        guard active != backupActive else { return }
        backupActive = active
        if !active { flushDeferredIfNeeded() }
    }

    private func flushDeferredIfNeeded() {
        guard !pending.isEmpty else { return }
        scheduleReload()
    }

    /// Throttled, not debounced: during a backup the store changes every second, and a debounce would keep
    /// postponing the reload; when the Backup tab is open we defer refreshes until backup ends or the user
    /// switches back, and when the grid is visible we space refreshes based on how long the last merge took.
    func scheduleReload() {
        guard reloadTask == nil else { return }
        let full = pending.everything || !loaded
        guard let wait = TimelineRefreshPolicy.delay(
            elapsedSinceLastFinish: Date().timeIntervalSince(lastReload),
            lastDuration: lastRefreshDuration,
            entryCount: entries.count,
            backupActive: backupActive,
            timelineVisible: timelineVisible,
            fullReload: full
        ) else { return }
        reloadTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            reloadTask = nil
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    private var lastReload = Date.distantPast
    private var lastFullRefreshStart = Date.distantPast

    /// Reads the whole photo library and store again (first load, photo access changed, pull to refresh).
    func reload(force: Bool = false) async {
        reloadTask?.cancel()
        reloadTask = nil
        if !force, loaded, !refreshing, pending.isEmpty, Date().timeIntervalSince(lastFullRefreshStart) < 0.35 {
            return
        }
        pending.everything = true
        await refresh()
    }

    /// Applies the pending changes. During a backup these are a few item ids each time, so only those items are read
    /// from the store, and the photo list is patched from Photos' change details instead of being read again.
    private func refresh() async {
        refreshAgain = true
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        while refreshAgain {
            refreshAgain = false
            await refreshOnce()
        }
    }

    private func refreshOnce() async {
        authorization = PhotoLibraryService.authorizationStatus
        registerForChangesIfNeeded()
        var changes = pending
        pending = TimelineSource.Changes()
        let grouping = self.grouping
        let folder = LockedFolderStore.shared
        let syncedLocked = folder.syncedLockedIds
        let pendingLocked = folder.pendingLocalIds
        let source = self.source
        if !loaded {
            changes.everything = true
            // Show cloud items from local SQLite right away (~50 ms) instead of blocking the first frame on
            // PhotoKit's cold `fetchAllAssets()` IPC (which can stall for 20+ s on macOS).
            let fastStarted = Date()
            let fast = await Task.detached(priority: .userInitiated) { () -> (all: [GalleryEntry], visible: [GalleryEntry], sections: [GallerySection])? in
                let merged = await source.cloudEntriesOnly()
                guard !merged.isEmpty else { return nil }
                let visible = Self.filterVisible(merged, syncedLocked: syncedLocked, pendingLocked: pendingLocked)
                return (merged, visible, Self.group(visible, grouping: grouping))
            }.value
            if let fast {
                appLog(String(format: "Timeline refresh (instant cloud) took %.0f ms for %d entries",
                              Date().timeIntervalSince(fastStarted) * 1000, fast.visible.count))
                self.allEntries = fast.all
                self.entries = fast.visible
                self.sections = fast.sections
                sectionsRevision += 1
                revision += 1
                loaded = true
            }
        }
        if changes.everything {
            lastFullRefreshStart = Date()
        }
        let old = loaded ? (entries: self.entries, allEntries: self.allEntries, sections: self.sections) : nil
        let started = Date()
        let result = await Task.detached(priority: .userInitiated) { () -> (all: [GalleryEntry], visible: [GalleryEntry], sections: [GallerySection], patched: [GalleryEntry])? in
            let outcome = await source.entries(applying: changes)
            if !outcome.changed && old != nil { return nil }
            let merged = outcome.entries
            // Ultra-fast O(K) path when only 1–5 known entries changed status (e.g. during active backup) and no
            // locked items are affected: patch `old.entries` and the 1–2 affected sections without scanning 27k items.
            if let old, !outcome.patchedIds.isEmpty, old.entries.count == merged.count {
                let anyLocked = outcome.patchedIds.contains { idx in
                    guard idx < merged.count else { return true }
                    let e = merged[idx]
                    if e.item?.locked == true { return true }
                    if let id = e.item?.id, syncedLocked.contains(id) { return true }
                    if let local = e.asset?.localIdentifier, pendingLocked.contains(local) { return true }
                    return pendingLocked.contains(e.id)
                }
                if !anyLocked {
                    var visible = old.entries
                    var patched: [GalleryEntry] = []
                    patched.reserveCapacity(outcome.patchedIds.count)
                    var structureSame = true
                    for idx in outcome.patchedIds {
                        guard idx < visible.count && idx < merged.count && visible[idx].id == merged[idx].id && visible[idx].date == merged[idx].date else {
                            structureSame = false
                            break
                        }
                        if visible[idx] != merged[idx] {
                            visible[idx] = merged[idx]
                            patched.append(merged[idx])
                        }
                    }
                    if structureSame {
                        if patched.isEmpty { return nil }
                        var updatedSections = old.sections
                        // Update only the sections containing the patched indices.
                        var remaining = Set(outcome.patchedIds)
                        var offset = 0
                        for sIdx in updatedSections.indices where !remaining.isEmpty {
                            let count = updatedSections[sIdx].entries.count
                            let end = offset + count
                            let hits = remaining.filter { $0 >= offset && $0 < end }
                            if !hits.isEmpty {
                                var secEntries = updatedSections[sIdx].entries
                                for globalIdx in hits {
                                    secEntries[globalIdx - offset] = visible[globalIdx]
                                    remaining.remove(globalIdx)
                                }
                                updatedSections[sIdx] = GallerySection(id: updatedSections[sIdx].id, title: updatedSections[sIdx].title, entries: secEntries)
                            }
                            offset = end
                        }
                        return (merged, visible, updatedSections, patched)
                    }
                }
            }

            let visible = Self.filterVisible(merged, syncedLocked: syncedLocked, pendingLocked: pendingLocked)
            // Nothing visible changed (e.g. an upload checkpoint): keep the grid as it is, no re-render.
            if let old, old.entries == visible, old.allEntries == merged, visible.isEmpty == old.sections.isEmpty {
                return nil
            }
            let sections = old.flatMap { Self.sections($0.sections, refilledFrom: $0.entries, with: visible) }
            return (merged, visible, sections ?? Self.group(visible, grouping: grouping), [])
        }.value
        // Measure completion time and duration *after* the work finishes so a slow merge doesn't immediately
        // re-trigger after 0.15 s in a back-to-back CPU loop.
        let finished = Date()
        let took = finished.timeIntervalSince(started)
        lastReload = finished
        lastRefreshDuration = took
        if changes.everything { lastFullRefreshStart = finished }
        // Slow refreshes are what made the timeline stutter during backups in large libraries (#25).
        if changes.everything || took > 0.1 {
            appLog(String(format: "Timeline refresh (%@) took %.0f ms for %d entries", changes.everything ? "full" : "changes",
                          took * 1000, result?.visible.count ?? self.entries.count))
        }
        guard let (all, visible, sections, patched) = result else { return }
        AppEnvironment.shared.search?.markDirty()
        self.allEntries = all
        // A fresh timeline may hold locks from another device: re-read them in the background (it posts `didChange`,
        // which only refilters, when the set changed).
        if patched.isEmpty {
            folder.refreshSyncedLockedIds()
        }
        if folder.syncedLockedIds == syncedLocked, folder.pendingLocalIds == pendingLocked {
            self.lastPatchedEntries = patched
            self.entries = visible
            self.sections = sections
            sectionsRevision += 1
            revision += 1
            loaded = true
        } else {
            self.lastPatchedEntries = []
            // Locked set changed while the background pass ran: re-filter off the main actor before publishing
            // the first load so Collections/Memories/Search don't run once on an empty array.
            refilterLocked(initialLoad: !loaded)
        }
        if self.grouping != grouping, !self.entries.isEmpty {
            let target = self.grouping
            self.grouping = grouping
            setGrouping(target)
        }
    }

    private var refilterTask: Task<Void, Never>?

    /// Hides Locked folder items from the main timeline off the main thread without another Photos/Telegram read.
    private func refilterLocked(initialLoad: Bool = false) {
        guard loaded || initialLoad else { return }
        let merged = self.allEntries
        let grouping = self.grouping
        let folder = LockedFolderStore.shared
        let syncedLocked = folder.syncedLockedIds
        let pendingLocked = folder.pendingLocalIds
        refilterTask?.cancel()
        refilterTask = Task {
            let (visible, sections) = await Task.detached(priority: .userInitiated) {
                let visible = Self.filterVisible(merged, syncedLocked: syncedLocked, pendingLocked: pendingLocked)
                return (visible, Self.group(visible, grouping: grouping))
            }.value
            guard !Task.isCancelled, self.grouping == grouping else { return }
            self.entries = visible
            self.sections = sections
            sectionsRevision += 1
            revision += 1
            lockedRevision += 1
            loaded = true
        }
    }

    nonisolated private static func filterVisible(_ merged: [GalleryEntry], syncedLocked: Set<String>, pendingLocked: Set<String>) -> [GalleryEntry] {
        return merged.filter { entry in
            if entry.item?.locked == true { return false }
            if let id = entry.item?.id, syncedLocked.contains(id) { return false }
            if let local = entry.asset?.localIdentifier, pendingLocked.contains(local) { return false }
            if pendingLocked.contains(entry.id) { return false }
            return true
        }
    }

    /// The same sections with updated entries, when only the entries' contents changed (an upload finished, a badge
    /// changed): same ids in the same order with the same dates, so every section boundary stays where it is.
    /// Nil when anything moved, appeared or went; the caller then groups from scratch.
    nonisolated static func sections(_ sections: [GallerySection], refilledFrom old: [GalleryEntry],
                                     with new: [GalleryEntry]) -> [GallerySection]? {
        guard old.count == new.count, sections.reduce(0, { $0 + $1.entries.count }) == new.count else { return nil }
        for (a, b) in zip(old, new) where a.id != b.id || a.date != b.date { return nil }
        var start = 0
        return sections.map { s in
            defer { start += s.entries.count }
            return GallerySection(id: s.id, title: s.title, entries: Array(new[start..<start + s.entries.count]))
        }
    }

    /// `aliases`: photos that are copies of a backed-up item show that item's badge instead of looking unknown.
    nonisolated static func merge(assets: [PHAsset], items: OrderedItems, aliases: [String: String] = [:]) -> [GalleryEntry] {
        var local: [GalleryEntry] = []
        local.reserveCapacity(assets.count)
        var present = Set<String>()
        /// Items with a photo on this device, its own or a copy of it.
        var onPhone = Set<String>()
        for asset in assets {
            present.insert(asset.localIdentifier)
            let item = items.item(localIdentifier: asset.localIdentifier) ?? aliases[asset.localIdentifier].flatMap { items.item(id: $0) }
            if let item { onPhone.insert(item.id) }
            local.append(GalleryEntry(id: asset.localIdentifier, date: asset.creationDate, asset: asset, item: item))
        }
        // Cloud-only: confirmed uploads whose asset is not on this phone (deleted, restored, other device).
        // `items` is newest first already (`OrderedItems`), so this list needs no sorting.
        let cloud = items.items
            // Hidden in Photos: never shown here (they're in the backup and come back hidden).
            .filter { ($0.status == .backedUp) && $0.hidden != true && !onPhone.contains($0.id)
                && ($0.localIdentifier.map { !present.contains($0) } ?? true) }
            .map { GalleryEntry(id: "cloud-\($0.id)", date: $0.creationDate, asset: nil, item: $0) }

        // Both lists are newest-first; merge them.
        var out: [GalleryEntry] = []
        out.reserveCapacity(local.count + cloud.count)
        var i = 0, j = 0
        while i < local.count || j < cloud.count {
            if j >= cloud.count || (i < local.count && (local[i].date ?? .distantPast) >= (cloud[j].date ?? .distantPast)) {
                out.append(local[i]); i += 1
            } else {
                out.append(cloud[j]); j += 1
            }
        }
        return out
    }

    nonisolated static func group(_ entries: [GalleryEntry], grouping: Grouping) -> [GallerySection] {
        let cal = Calendar.current
        let dayFormatter = DateFormatter()
        dayFormatter.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy")
        let monthFormatter = DateFormatter()
        monthFormatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")

        var sections: [GallerySection] = []
        var currentKey: String?
        var currentTitle = ""
        var bucket: [GalleryEntry] = []
        for entry in entries {
            let key: String
            var title = currentTitle
            if let date = entry.date {
                let c = cal.dateComponents([.year, .month, .day], from: date)
                let y = c.year ?? 0, m = c.month ?? 0, d = c.day ?? 0
                switch grouping {
                case .day: key = "\(y)-\(m)-\(d)"
                case .month: key = "\(y)-\(m)"
                case .year: key = "\(y)"
                }
                if key != currentKey {
                    switch grouping {
                    case .day:
                        if cal.isDateInToday(date) { title = "Today" }
                        else if cal.isDateInYesterday(date) { title = "Yesterday" }
                        else { title = dayFormatter.string(from: date) }
                    case .month: title = monthFormatter.string(from: date)
                    case .year: title = String(y)
                    }
                }
            } else {
                key = "unknown"
                title = "Unknown date"
            }
            if key != currentKey {
                if let currentKey, !bucket.isEmpty { sections.append(GallerySection(id: currentKey, title: currentTitle, entries: bucket)) }
                currentKey = key
                currentTitle = title
                bucket = []
            }
            bucket.append(entry)
        }
        if let currentKey, !bucket.isEmpty { sections.append(GallerySection(id: currentKey, title: currentTitle, entries: bucket)) }
        // Undated items may appear in several runs; keep section ids unique for ScrollViewReader.
        var seen = Set<String>()
        return sections.map { s in
            var id = s.id
            var n = 1
            while !seen.insert(id).inserted { n += 1; id = "\(s.id)#\(n)" }
            return GallerySection(id: id, title: s.title, entries: s.entries)
        }
    }

    /// Off the main thread: registering opens the photo library, which can take a while.
    func registerForChangesIfNeeded() {
        PhotoAvailability.probeIfNeeded()
        guard !registered, PhotoLibraryService.hasAccess else { return }
        registered = true
        Task.detached(priority: .utility) { PHPhotoLibrary.shared().register(self) }
    }
}

/// The timeline's copy of the photo list and the store, kept between refreshes so a change costs only what changed.
actor TimelineSource {
    struct Changes {
        /// Read everything again.
        var everything = false
        var itemIds = Set<String>()
        var photoChanges: [PHChange] = []
        var isEmpty: Bool { !everything && itemIds.isEmpty && photoChanges.isEmpty }
    }

    private var fetch: PHFetchResult<PHAsset>?
    private var assets: [PHAsset] = []
    private var items = OrderedItems([])
    /// Photos linked to a backed-up item as copies of it (`LibraryStore.aliases`), by local identifier.
    private var aliases: [String: String] = [:]
    private var loaded = false
    /// Cached last merged timeline + O(1) index by localIdentifier so single-photo backup status updates patch
    /// 1–5 entries in < 2 ms instead of re-merging 27,000+ PHAssets every few seconds.
    private var cachedMerged: [GalleryEntry] = []
    private var cachedLocalIndex: [String: Int] = [:]
    private var cachedCloudIds: Set<String> = []

    struct MergeOutcome: Sendable {
        let entries: [GalleryEntry]
        let changed: Bool
        /// Non-empty when only these indices in `entries` were patched in place (no structural change).
        let patchedIds: [Int]
    }

    /// Fast launch pass: reads only backed-up cloud items without decoding tens of thousands of queued rows or
    /// waiting for PhotoKit's first IPC. Returns empty when there are no backed-up cloud items yet.
    func cloudEntriesOnly() -> [GalleryEntry] {
        let env = AppEnvironment.shared
        guard let backedUp = try? env.store.items(status: .backedUp), !backedUp.isEmpty else { return [] }
        let ordered = OrderedItems(backedUp)
        let localAliases = Dictionary(((try? env.store.aliases()) ?? []).map { ($0.localIdentifier, $0.itemId) }, uniquingKeysWith: { a, _ in a })
        return GalleryModel.merge(assets: [], items: ordered, aliases: localAliases)
    }

    func entries(applying changes: Changes) -> MergeOutcome {
        let env = AppEnvironment.shared
        var needsFullMerge = changes.everything || !loaded || !changes.photoChanges.isEmpty

        if changes.everything || !loaded {
            loadAssets()
            // A failed read must not stick: the next refresh reads everything again.
            if let all = try? env.store.allItems() {
                items = OrderedItems(all)
                loaded = true
            } else {
                loaded = false
            }
            aliases = Dictionary(((try? env.store.aliases()) ?? []).map { ($0.localIdentifier, $0.itemId) }, uniquingKeysWith: { a, _ in a })
        } else {
            // Access taken away or newly granted in Settings: reload the local asset list.
            if (fetch != nil && !PhotoLibraryService.hasAccess) || (fetch == nil && PhotoLibraryService.hasAccess) {
                loadAssets()
                needsFullMerge = true
            }
            var affectedLocalIds = Set<String>()
            var touchesCloudOnly = false
            if !changes.itemIds.isEmpty {
                for id in changes.itemIds {
                    if let oldItem = items.item(id: id) {
                        if let lid = oldItem.localIdentifier { affectedLocalIds.insert(lid) }
                        else { touchesCloudOnly = true }
                    }
                    if cachedCloudIds.contains(id) { touchesCloudOnly = true }
                }
                // The changed ids are used up by this refresh; if they can't be read, only a full read can recover them.
                if let fresh = try? env.store.items(ids: changes.itemIds) {
                    var newlyRestoredLocalIds: [String] = []
                    for item in fresh {
                        if let lid = item.localIdentifier {
                            affectedLocalIds.insert(lid)
                            // Save to Photos updates `localIdentifier` in SQLite immediately after `performChanges`,
                            // often before `PHPhotoLibraryChangeObserver` delivers the insert (or when PhotoKit omits
                            // backdated inserts from `changeDetails`). Pull fresh assets now so the badge turns green.
                            if cachedLocalIndex[lid] == nil {
                                newlyRestoredLocalIds.append(lid)
                            }
                        } else {
                            touchesCloudOnly = true
                        }
                    }
                    items.update(ids: changes.itemIds, fresh: fresh)
                    if !newlyRestoredLocalIds.isEmpty,
                       !env.photos.assets(localIdentifiers: newlyRestoredLocalIds).isEmpty {
                        loadAssets()
                        needsFullMerge = true
                    }
                } else {
                    loaded = false
                    needsFullMerge = true
                }
            }
            for change in changes.photoChanges { apply(change) }

            // Fast O(K) in-place patch when only known local items changed status/metadata (e.g. during backup).
            if !needsFullMerge && !touchesCloudOnly && !cachedMerged.isEmpty && !affectedLocalIds.isEmpty {
                var patchedIndices: [Int] = []
                var canPatchAll = true
                for lid in affectedLocalIds {
                    guard let idx = cachedLocalIndex[lid], idx < cachedMerged.count else {
                        canPatchAll = false
                        break
                    }
                    let oldEntry = cachedMerged[idx]
                    let updatedItem = items.item(localIdentifier: lid) ?? aliases[lid].flatMap { items.item(id: $0) }
                    if oldEntry.item != updatedItem {
                        cachedMerged[idx] = GalleryEntry(id: oldEntry.id, date: oldEntry.date, asset: oldEntry.asset, item: updatedItem)
                        patchedIndices.append(idx)
                    }
                }
                if canPatchAll {
                    return MergeOutcome(entries: cachedMerged, changed: !patchedIndices.isEmpty, patchedIds: patchedIndices)
                }
            }
            // Refresh aliases before a full merge so newly linked copies pick up their badge at once.
            aliases = Dictionary(((try? env.store.aliases()) ?? []).map { ($0.localIdentifier, $0.itemId) }, uniquingKeysWith: { a, _ in a })
        }

        // Newest first, like the store, so the item kept for a photo with two items is always the same one.
        let merged = GalleryModel.merge(assets: assets, items: items, aliases: aliases)
        cachedMerged = merged
        var localIdx: [String: Int] = [:]
        localIdx.reserveCapacity(assets.count)
        var cloudIds = Set<String>()
        for (i, entry) in merged.enumerated() {
            if let lid = entry.asset?.localIdentifier {
                localIdx[lid] = i
            } else if let cid = entry.item?.id {
                cloudIds.insert(cid)
            }
        }
        cachedLocalIndex = localIdx
        cachedCloudIds = cloudIds
        return MergeOutcome(entries: merged, changed: true, patchedIds: [])
    }

    private func loadAssets() {
        guard PhotoLibraryService.hasAccess else { fetch = nil; assets = []; return }
        autoreleasepool {
            let result = AppEnvironment.shared.photos.fetchAllAssets()
            var list: [PHAsset] = []
            list.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in list.append(asset) }
            fetch = result
            assets = list
        }
    }

    private func apply(_ change: PHChange) {
        guard let fetch else { return loadAssets() }
        guard let details = change.changeDetails(for: fetch) else { return }
        guard details.hasIncrementalChanges, !details.hasMoves else { return loadAssets() }
        let after = details.fetchResultAfterChanges
        let inserted = zip(details.insertedIndexes ?? [], details.insertedObjects).map { (index: $0, element: $1) }
        let changed = zip(details.changedIndexes ?? [], details.changedObjects).map { (index: $0, element: $1) }
        guard let patched = ArrayChanges.apply(to: assets, removed: details.removedIndexes ?? [], inserted: inserted, changed: changed),
              patched.count == after.count else { return loadAssets() }
        self.fetch = after
        assets = patched
    }
}

extension LibraryStore {
    /// The backed-up items the timeline shows as cloud-only, by the same rule as `GalleryModel.merge`: not hidden, and
    /// with no photo on this device, neither their own nor a copy linked to them (aliases). Search and Similar Photos
    /// must use this too: a backup whose copy is on the phone listed as its own photo could be trashed as a "duplicate".
    func cloudOnlyItems(present: Set<String>) -> [MediaItem] {
        let linked = Set(((try? aliases()) ?? []).filter { present.contains($0.localIdentifier) }.map(\.itemId))
        return ((try? items(status: .backedUp)) ?? []).filter { item in
            item.hidden != true && item.locked != true && !linked.contains(item.id) && (item.localIdentifier.map { !present.contains($0) } ?? true)
        }
    }
}
