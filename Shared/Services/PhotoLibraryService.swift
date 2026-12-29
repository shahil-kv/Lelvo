import Foundation
import Photos
import AVFoundation
import CoreLocation
#if os(iOS)
import UIKit
#endif
import UniformTypeIdentifiers
import LelvoCore

struct AlbumInfo: Identifiable, Hashable {
    let id: String
    let title: String
    let count: Int
}

/// The original bytes of one asset, exported to disk.
struct ExportedAsset {
    let kind: MediaKind
    let primaryURL: URL
    let primaryFilename: String
    let primaryUTI: String?
    let pairedVideoURL: URL?
    let pairedVideoFilename: String?
    /// The rendered edit (crop, filter, trim…) when the item was edited in Photos.
    var editedURL: URL? = nil
    var editedFilename: String? = nil
    /// The rest of what Photos keeps for this item (edit recipe, RAW of a RAW + JPEG pair, edited Live Photo video).
    var extras: [ExportedExtra] = []

    func cleanup() {
        try? FileManager.default.removeItem(at: primaryURL)
        if let pairedVideoURL { try? FileManager.default.removeItem(at: pairedVideoURL) }
        if let editedURL { try? FileManager.default.removeItem(at: editedURL) }
        for e in extras { try? FileManager.default.removeItem(at: e.url) }
    }
}

/// One more file of an asset, stored under its own caption role (docs/CLOUD_FORMAT.md §2).
struct ExportedExtra {
    /// `ad`, `ad2`, `ra` or `epv`.
    let role: CaptionMeta.Role
    let url: URL
    let filename: String
}

/// On a Mac where the Photos library isn't set up (or is still being opened), every PhotoKit call waits about
/// 30 s for the photos daemon. The library is probed once, off the main thread; until it answers the app works
/// with cloud items only, and if it never answers properly PhotoKit isn't touched again this session.
/// On iPhone the library is always there, so it counts as available straight away.
enum PhotoAvailability {
    enum State { case unknown, probing, available, unavailable }
    static let didChange = Notification.Name("Lelvo.photoAvailabilityChanged")
    private static let lock = NSLock()
    #if os(macOS)
    private nonisolated(unsafe) static var state: State = .unknown
    #else
    private nonisolated(unsafe) static var state: State = .available
    #endif
    private nonisolated(unsafe) static var lastProbe = Date.distantPast

    static var isAvailable: Bool { lock.withLock { state == .available } }

    /// Starts the probe if it hasn't run (call at launch and when the app becomes active).
    static func probeIfNeeded() {
        let start: Bool = lock.withLock {
            guard state == .unknown else { return false }
            state = .probing
            lastProbe = Date()
            return true
        }
        guard start else { return }
        Task.detached(priority: .userInitiated) {
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard status == .authorized || status == .limited else {
                lock.withLock { state = .unknown }
                return
            }
            let began = Date()
            let options = PHFetchOptions()
            options.fetchLimit = 1
            let found = PHAsset.fetchAssets(with: options).count
            let seconds = Date().timeIntervalSince(began)
            // A real library answers in milliseconds; a long wait with nothing found means there is no usable library.
            let usable = found > 0 || seconds < 5
            lock.withLock {
                state = usable ? .available : .unavailable
                lastProbe = Date()
            }
            appLog(String(format: "Photos library %@ (probe %.1f s)", usable ? "available" : "not set up on this device", seconds))
            await MainActor.run { NotificationCenter.default.post(name: didChange, object: nil) }
        }
    }

    /// Re-checks when returning to the app (e.g. after granting Photos access or setting the System Photo Library).
    /// Throttled when `.unavailable` so focusing the window repeatedly never stalls on a missing Photos daemon.
    static func recheckIfNeeded(force: Bool = false) {
        let shouldProbe: Bool = lock.withLock {
            switch state {
            case .unknown:
                return true
            case .unavailable:
                guard force || Date().timeIntervalSince(lastProbe) >= 10 else { return false }
                state = .unknown
                return true
            case .probing, .available:
                return false
            }
        }
        if shouldProbe { probeIfNeeded() }
    }

    /// After permission is granted (state goes back to unknown, then probes).
    static func reset() {
        lock.withLock { if state != .available { state = .unknown } }
        probeIfNeeded()
    }
}

enum StreamingCopyError: LocalizedError {
    case unsupported
    /// The encoded copy isn't the shape of the original (it would play turned or stretched).
    case wrongShape
    var errorDescription: String? { "This video can't be converted to a fast version. It still plays in original quality." }
}

enum PhotoLibraryError: LocalizedError {
    case noOriginalResource
    case assetMissing
    case notAuthorized
    case albumUnavailable
    case albumNotDeletable

    var errorDescription: String? {
        switch self {
        case .noOriginalResource: return "This item has no original file to back up."
        case .assetMissing: return "The photo is no longer in your library."
        case .notAuthorized: return "Lelvo doesn't have access to your photo library. Allow access in Settings, then try again."
        case .albumUnavailable: return "That album is no longer in Photos. Choose another album or make a new one."
        case .albumNotDeletable: return "Photos doesn't let apps delete this album, for example a shared album. Delete it in the Photos app."
        }
    }
}

final class PhotoLibraryService: @unchecked Sendable {
    let gridImages: PHCachingImageManager = {
        let m = PHCachingImageManager()
        m.allowsCachingHighQualityImages = false
        return m
    }()

    /// Grid thumbnails like Photos: a quick low-res image first, then the sharp one. The request is
    /// cancelled as soon as the cell scrolls away, so fast scrolling doesn't queue up hundreds of loads.
    func thumbnails(for asset: PHAsset, pixels: CGFloat) -> AsyncStream<PlatformImage> {
        let manager = gridImages
        return AsyncStream { cont in
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let id = manager.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                          contentMode: .aspectFill, options: options) { image, info in
                if let image { cont.yield(image) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !degraded || info?[PHImageCancelledKey] != nil || info?[PHImageErrorKey] != nil { cont.finish() }
            }
            cont.onTermination = { _ in manager.cancelImageRequest(id) }
        }
    }

    /// Single-shot local-only fast thumbnail for fast flings: reads directly from Photos' local thumbnail table with no
    /// network access so locally available photos render immediately while scrolling fast.
    func fastLocalThumbnail(for asset: PHAsset, pixels: CGFloat) async -> PlatformImage? {
        let manager = gridImages
        let requestBox = PhotoRequestBox<PHImageRequestID> { manager.cancelImageRequest($0) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let options = PHImageRequestOptions()
                options.deliveryMode = .fastFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = false
                var resumed = false
                let lock = NSLock()
                let id = manager.requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                              contentMode: .aspectFill, options: options) { image, _ in
                    lock.lock()
                    let shouldResume = !resumed
                    resumed = true
                    lock.unlock()
                    if shouldResume { cont.resume(returning: image) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }

    static var authorizationStatus: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }

    /// Permission granted and the library actually answers (see `PhotoAvailability`).
    static var hasAccess: Bool {
        let s = authorizationStatus
        return (s == .authorized || s == .limited) && PhotoAvailability.isAvailable
    }

    static func requestAuthorization() async -> PHAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        PhotoAvailability.reset()
        return status
    }

    // MARK: - Fetching

    /// Every photo and video, newest first (used by the gallery).
    /// `includeHidden`: PhotoKit leaves hidden photos out unless asked; only the backup (with Include hidden photos on)
    /// asks. The timeline never shows them.
    func fetchAllAssets(includeHidden: Bool = false) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.includeHiddenAssets = includeHidden
        options.includeAssetSourceTypes = Self.backedUpSources
        // PhotoKit's default, said here because it is a choice: one photo per burst, the one Photos shows (the user
        // keeps more frames by picking them in Photos, which makes them photos of their own). Ente does the same.
        options.includeAllBurstAssets = false
        return PHAsset.fetchAssets(with: options)
    }

    /// The library only, PhotoKit's default made explicit. Not iCloud Shared Albums: their items are reduced copies
    /// (about 2048 px, videos 720p) owned by whoever shared them, and the user's own are already in their library.
    /// Not photos synced from a computer with Finder: the computer has the originals, and iOS can't delete them.
    static let backedUpSources: PHAssetSourceType = [.typeUserLibrary]

    /// Creation date of the newest photo or video; call off the main thread.
    func newestAssetDate() -> Date? {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        return PHAsset.fetchAssets(with: options).firstObject?.creationDate
    }

    func asset(localIdentifier: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject
    }

    /// Assets by local identifier, fetched in bounded batches inside `autoreleasepool` so 25k-item lookups never
    /// pin hundreds of megabytes of autoreleased Obj-C `PHAsset`s on Swift cooperative worker threads.
    func assets(localIdentifiers ids: [String]) -> [String: PHAsset] {
        guard !ids.isEmpty else { return [:] }
        var found: [String: PHAsset] = [:]
        found.reserveCapacity(ids.count)
        let batchSize = 2_000
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            autoreleasepool {
                let slice = Array(ids[start..<min(start + batchSize, ids.count)])
                PHAsset.fetchAssets(withLocalIdentifiers: slice, options: nil).enumerateObjects { a, _, _ in
                    found[a.localIdentifier] = a
                }
            }
        }
        return found
    }

    func existingIdentifiers(_ ids: [String]) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        // Hidden photos are still in Photos; without this PhotoKit omits them and Save All would duplicate them.
        var found = Set<String>()
        found.reserveCapacity(ids.count)
        let batchSize = 2_000
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            autoreleasepool {
                let options = PHFetchOptions()
                options.includeHiddenAssets = true
                let slice = Array(ids[start..<min(start + batchSize, ids.count)])
                PHAsset.fetchAssets(withLocalIdentifiers: slice, options: options).enumerateObjects { a, _, _ in
                    found.insert(a.localIdentifier)
                }
            }
        }
        return found
    }

    func userAlbums() -> [AlbumInfo] {
        var result: [AlbumInfo] = []
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            let collections = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            collections.enumerateObjects { c, _, _ in
                let count = PHAsset.fetchAssets(in: c, options: nil).count
                // Shared albums aren't backed up (`backedUpSources`), so picking one would back up nothing.
                guard count > 0, c.assetCollectionSubtype != .smartAlbumAllHidden,
                      c.assetCollectionSubtype != .smartAlbumRecentlyAdded, c.assetCollectionSubtype != .albumCloudShared,
                      c.assetCollectionSubtype != .albumMyPhotoStream else { return }
                result.append(AlbumInfo(id: c.localIdentifier, title: c.localizedTitle ?? "Album", count: count))
            }
        }
        return result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The albums the user made that can take more items, newest first like Photos' Add To list, with the local
    /// identifier of each one's newest item for its cover. Smart and shared albums can't be added to, so they're left out.
    func editableAlbums() -> [(album: AlbumInfo, coverId: String?)] {
        var result: [(album: AlbumInfo, coverId: String?, date: Date)] = []
        let newestFirst = PHFetchOptions()
        newestFirst.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { c, _, _ in
            guard c.canPerform(.addContent) else { return }
            let assets = PHAsset.fetchAssets(in: c, options: newestFirst)
            // An empty album has no date: it was most likely just made, so it goes first instead of last.
            result.append((AlbumInfo(id: c.localIdentifier, title: c.localizedTitle ?? "Album", count: assets.count),
                           assets.firstObject?.localIdentifier, c.startDate ?? .distantFuture))
        }
        return result.sorted { $0.date > $1.date }.map { ($0.album, $0.coverId) }
    }

    /// Reads the user's Apple Photos folder and nested album hierarchy (`PHCollectionList` folders + `PHAssetCollection`
    /// albums), preserving nesting and order, and appends any remaining non-folder albums (such as app or synced albums)
    /// so nothing is ever missed.
    nonisolated static func fetchAlbumTree() -> [AlbumTreeNode] {
        guard hasAccess else { return [] }
        var visitedLists = Set<String>()
        var visitedAlbums = Set<String>()

        func readAssetIds(in collection: PHAssetCollection) -> Set<String> {
            var ids = Set<String>()
            PHAsset.fetchAssets(in: collection, options: nil).enumerateObjects { a, _, _ in
                ids.insert(a.localIdentifier)
            }
            return ids
        }

        func walk(_ result: PHFetchResult<PHCollection>) -> [AlbumTreeNode] {
            var nodes: [AlbumTreeNode] = []
            result.enumerateObjects { collection, _, _ in
                if let list = collection as? PHCollectionList, list.collectionListType == .folder {
                    guard visitedLists.insert(list.localIdentifier).inserted else { return }
                    let nested = walk(PHCollection.fetchCollections(in: list, options: nil))
                    nodes.append(.folder(id: list.localIdentifier, title: list.localizedTitle ?? "Folder", children: nested))
                } else if let album = collection as? PHAssetCollection, album.assetCollectionType == .album {
                    guard visitedAlbums.insert(album.localIdentifier).inserted else { return }
                    nodes.append(.album(id: album.localIdentifier, title: album.localizedTitle ?? "Album", localIds: readAssetIds(in: album)))
                }
            }
            return nodes
        }

        var topLevel = walk(PHCollectionList.fetchTopLevelUserCollections(with: nil))
        // Catch any user/app/synced albums that Photos doesn't surface in `fetchTopLevelUserCollections`.
        var extras: [AlbumTreeNode] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { album, _, _ in
            guard visitedAlbums.insert(album.localIdentifier).inserted else { return }
            extras.append(.album(id: album.localIdentifier, title: album.localizedTitle ?? "Album", localIds: readAssetIds(in: album)))
        }
        if !extras.isEmpty {
            extras.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            topLevel += extras
        }
        return topLevel
    }

    /// Deletes a single user album by PhotoKit `localIdentifier` (so deleting `2017 › Trip` never touches `2018 › Trip`).
    func deleteAlbum(localIdentifier: String) async throws -> Int {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return 0
        }
        guard album.assetCollectionSubtype == .albumRegular && album.canPerform(.delete) else {
            throw PhotoLibraryError.albumNotDeletable
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.deleteAssetCollections([album] as NSArray)
        }
        invalidateAlbumPathCache()
        return 1
    }

    /// Deletes the user's albums with this title, like Delete Album in Photos: the photos stay in the library. Photos
    /// asks the user to confirm; cancelling throws. Returns how many albums went (0 when Photos has none by that name).
    /// Throws `albumNotDeletable` when Photos has the album but won't let an app delete it (shared, synced from a
    /// computer): then nothing changes anywhere.
    func deleteAlbums(titled title: String) async throws -> Int {
        let wanted = MetaLog.albumName(title) ?? title
        var found: [PHAssetCollection] = [], locked = false
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            guard let t = c.localizedTitle, (MetaLog.albumName(t) ?? t) == wanted else { return }
            if c.assetCollectionSubtype == .albumRegular && c.canPerform(.delete) { found.append(c) } else { locked = true }
        }
        if found.isEmpty && locked { throw PhotoLibraryError.albumNotDeletable }
        guard !found.isEmpty else { return 0 }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.deleteAssetCollections(found as NSArray)
        }
        return found.count
    }

    /// Makes a new empty album and returns its local identifier.
    func createAlbum(titled title: String) async throws -> String {
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id else { throw PhotoLibraryError.albumUnavailable }
        return id
    }

    /// Adds the assets to the album. Photos ignores any already in it, so nothing is added twice.
    func add(_ identifiers: [String], toAlbum albumId: String) async throws {
        guard !identifiers.isEmpty else { return }
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil).firstObject else {
            throw PhotoLibraryError.albumUnavailable
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest(for: album)?.addAssets(assets)
        }
    }

    /// Takes the assets out of a single user album identified by PhotoKit `localIdentifier`.
    func remove(_ identifiers: [String], fromAlbumId albumId: String) async throws {
        guard !identifiers.isEmpty else { return }
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil).firstObject,
              album.assetCollectionSubtype == .albumRegular && album.canPerform(.removeContent) else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard assets.count > 0 else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest(for: album)?.removeAssets(assets)
        }
    }

    /// Whether the user has an editable album with this PhotoKit `localIdentifier`.
    func hasEditableAlbum(localIdentifier: String) -> Bool {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return false
        }
        return album.assetCollectionSubtype == .albumRegular && album.canPerform(.removeContent)
    }

    /// Whether the user has an album with this title that Lelvo can take photos out of. Smart albums (Videos, Live
    /// Photos) and shared ones can't be changed.
    func hasEditableAlbum(titled title: String) -> Bool {
        let wanted = MetaLog.albumName(title) ?? title
        var found = false
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { c, _, stop in
            guard let t = c.localizedTitle, (MetaLog.albumName(t) ?? t) == wanted, c.canPerform(.removeContent) else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    /// Takes the assets out of the user's albums with this title, like Remove from Album in Photos. The assets stay in
    /// the library.
    func remove(_ identifiers: [String], fromAlbumsTitled title: String) async throws {
        guard !identifiers.isEmpty else { return }
        let wanted = MetaLog.albumName(title) ?? title
        var albums: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { c, _, _ in
            guard let t = c.localizedTitle, (MetaLog.albumName(t) ?? t) == wanted, c.canPerform(.removeContent) else { return }
            albums.append(c)
        }
        guard !albums.isEmpty else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            for album in albums { PHAssetCollectionChangeRequest(for: album)?.removeAssets(assets) }
        }
    }

    func setFavorite(_ identifiers: [String], _ favorite: Bool) async throws {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            assets.enumerateObjects { a, _, _ in PHAssetChangeRequest(for: a).isFavorite = favorite }
        }
    }

    /// Assets that match the backup selection (media type, screenshots, date range, albums), newest first.
    /// `among`: only these assets (new and changed ones from Photos' change history) instead of the whole library.
    func backupCandidates(among ids: Set<String>? = nil) -> [PHAsset] {
        if let ids, ids.isEmpty { return [] }
        return autoreleasepool {
            let filter = Prefs.mediaFilter
        let since = Prefs.dateFrom
        let includeScreenshots = Prefs.includeScreenshots
        let skipScreenRecordings = Prefs.skipScreenRecordings
        let mode = Prefs.albumMode
        let albumIds = Prefs.albumIds

        // Only the members among `ids` when given, so a few new photos don't read every member of a big album.
        let memberOptions: PHFetchOptions? = ids.map { ids in
            let o = PHFetchOptions()
            o.predicate = NSPredicate(format: "localIdentifier IN %@", Array(ids))
            o.includeHiddenAssets = Prefs.includeHidden
            return o
        }
        func albumMembers(_ albums: Set<String>) -> Set<String> {
            var members = Set<String>()
            let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: Array(albums), options: nil)
            collections.enumerateObjects { c, _, _ in
                PHAsset.fetchAssets(in: c, options: memberOptions).enumerateObjects { a, _, _ in members.insert(a.localIdentifier) }
            }
            return members
        }

        let included: Set<String>? = (mode == .include) ? albumMembers(albumIds) : nil
        var excluded: Set<String> = (mode == .exclude) ? albumMembers(albumIds) : []
        let isPlus = PlusStore.isPlusSnapshot
        if isPlus && skipScreenRecordings {
            // Query all smart albums: Screen Recordings is subtype 217 (.smartAlbumScreenRecordings), NOT .smartAlbumVideos.
            let smartAlbums = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
            smartAlbums.enumerateObjects { c, _, _ in
                if c.assetCollectionSubtype.rawValue == 217 || SelectiveBackupRules.isScreenRecordingFolder(c.localizedTitle) {
                    PHAsset.fetchAssets(in: c, options: memberOptions).enumerateObjects { a, _, _ in excluded.insert(a.localIdentifier) }
                }
            }
        }
        if isPlus && Prefs.skipMessagingFolders {
            let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            let rules = Prefs.selectiveBackupRules
            userAlbums.enumerateObjects { c, _, _ in
                if let title = c.localizedTitle,
                   rules.shouldSkip(isPlus: isPlus, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: [title]) {
                    PHAsset.fetchAssets(in: c, options: memberOptions).enumerateObjects { a, _, _ in excluded.insert(a.localIdentifier) }
                }
            }
        }

        var out: [PHAsset] = []
        let source: PHFetchResult<PHAsset>
        if let ids {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.includeHiddenAssets = Prefs.includeHidden
            options.includeAssetSourceTypes = Self.backedUpSources
            options.includeAllBurstAssets = false
            source = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: options)
        } else {
            source = fetchAllAssets(includeHidden: Prefs.includeHidden)
        }
        source.enumerateObjects { a, _, _ in
            if a.mediaType != .image && a.mediaType != .video { return }
            if a.mediaType == .video && filter == .photos { return }
            if a.mediaType == .image && filter == .videos { return }
            if let since, (a.creationDate ?? .distantPast) < since { return }
            if !includeScreenshots && a.mediaSubtypes.contains(.photoScreenshot) { return }
            if let included, !included.contains(a.localIdentifier) { return }
            if excluded.contains(a.localIdentifier) { return }
            out.append(a)
        }
        return out
        }
    }

    // MARK: - Change history

    /// Photos' current change token, archived for the store.
    func changeToken() -> Data? {
        try? NSKeyedArchiver.archivedData(withRootObject: PHPhotoLibrary.shared().currentChangeToken, requiringSecureCoding: true)
    }

    /// Assets added and changed since `token` (from `changeToken`), or nil when Photos can't say: an unreadable token, or
    /// history that no longer goes back that far. The caller then reads the whole library.
    func changedAssets(since token: Data) -> (inserted: Set<String>, updated: Set<String>)? {
        guard let since = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: token) else { return nil }
        do {
            var inserted = Set<String>(), updated = Set<String>()
            let watchAlbums = Prefs.albumMode != .all ? Prefs.albumIds : []
            for change in try PHPhotoLibrary.shared().fetchPersistentChanges(since: since) {
                if !watchAlbums.isEmpty {
                    // Adding an existing photo to an included album (or removing from an excluded one) changes the
                    // collection, not the asset; fall back to a full scan so album membership changes aren't missed.
                    let collections = try change.changeDetails(for: .assetCollection)
                    let touched = collections.insertedLocalIdentifiers
                        .union(collections.updatedLocalIdentifiers)
                        .union(collections.deletedLocalIdentifiers)
                    if !touched.isDisjoint(with: watchAlbums) { return nil }
                }
                let details = try change.changeDetails(for: .asset)
                inserted.formUnion(details.insertedLocalIdentifiers)
                updated.formUnion(details.updatedLocalIdentifiers)
            }
            return (inserted, updated.subtracting(inserted))
        } catch {
            AppLog.shared.warn("Photos' change history isn't available (\(error.localizedDescription)); reading the whole library")
            return nil
        }
    }

    private let albumPathLock = NSLock()
    private var cachedAlbumPaths: [String: String] = [:]
    private var cachedAlbumPathsAt: Date = .distantPast
    private var albumPathObserversInstalled = false

    func invalidateAlbumPathCache() {
        albumPathLock.withLock {
            cachedAlbumPathsAt = .distantPast
            cachedAlbumPaths = [:]
        }
    }

    private func installAlbumPathObserversIfNeeded() {
        let shouldInstall = albumPathLock.withLock { () -> Bool in
            guard !albumPathObserversInstalled else { return false }
            albumPathObserversInstalled = true
            return true
        }
        guard shouldInstall else { return }
        for name in [Notification.Name.photoLibraryChanged, .albumsChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.invalidateAlbumPathCache()
            }
        }
    }

    /// Returns the folder-qualified cloud path (e.g. `"2017 › chicago"`) for a PhotoKit album identifier, or
    /// `fallbackTitle` if the album isn't in the folder tree.
    func albumPath(forAlbumId albumId: String, fallbackTitle: String? = nil) -> String? {
        installAlbumPathObserversIfNeeded()
        let now = Date()
        let cached: String? = albumPathLock.withLock {
            guard now.timeIntervalSince(cachedAlbumPathsAt) < 30 else { return nil }
            return cachedAlbumPaths[albumId]
        }
        if let cached { return cached }
        // Cache missed or expired (e.g. newly created/moved album): refetch the folder tree now.
        let fresh = AlbumFolderTree.pathByAlbumId(in: Self.fetchAlbumTree())
        albumPathLock.withLock {
            cachedAlbumPaths = fresh
            cachedAlbumPathsAt = now
        }
        return fresh[albumId] ?? fallbackTitle
    }

    private func albumPath(for collection: PHAssetCollection) -> String? {
        albumPath(forAlbumId: collection.localIdentifier, fallbackTitle: collection.localizedTitle)
    }

    /// Names (or folder-qualified paths like `"2017 › chicago"`) of the user albums containing `asset`, stored in the
    /// caption so both albums and their Apple Photos folders survive Free Up Space and cross-device restores.
    func albumNames(for asset: PHAsset) -> [String]? {
        var names: [String] = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil).enumerateObjects { c, _, _ in
            if let path = self.albumPath(for: c), !path.isEmpty { names.append(path) }
        }
        return names.isEmpty ? nil : names
    }

    // MARK: - Export

    static func kind(of asset: PHAsset) -> MediaKind {
        if asset.mediaType == .video { return .video }
        if asset.mediaSubtypes.contains(.photoLive) { return .livePhoto }
        return .photo
    }

    /// Picks the unedited original resource(s).
    func originalResources(for asset: PHAsset) -> (primary: PHAssetResource, paired: PHAssetResource?)? {
        let resources = PHAssetResource.assetResources(for: asset)
        func first(_ types: [PHAssetResourceType]) -> PHAssetResource? {
            for t in types { if let r = resources.first(where: { $0.type == t }) { return r } }
            return nil
        }
        switch Self.kind(of: asset) {
        case .video:
            guard let v = first([.video, .fullSizeVideo]) else { return nil }
            return (v, nil)
        case .livePhoto:
            guard let p = first([.photo, .fullSizePhoto]) else { return nil }
            return (p, first([.pairedVideo, .fullSizePairedVideo]))
        case .photo:
            guard let p = first([.photo, .fullSizePhoto, .alternatePhoto]) else { return nil }
            return (p, nil)
        }
    }

    /// Exports original bytes (downloading from iCloud Photos if needed) into `directory`.
    /// `extras`: also the edit recipe, RAW of a RAW + JPEG pair and edited Live Photo video (for the backup; sharing
    /// doesn't need them).
    func exportOriginal(of asset: PHAsset, into directory: URL, extras: Bool = false) async throws -> ExportedAsset {
        guard let res = originalResources(for: asset) else { throw PhotoLibraryError.noOriginalResource }
        let base = UUID().uuidString
        var primaryURL = directory.appendingPathComponent("\(base)-\(res.primary.originalFilename.sanitizedFilename)")
        var primaryFilename = res.primary.originalFilename
        var primaryUTI = res.primary.uniformTypeIdentifier
        do {
            try await write(res.primary, to: primaryURL)
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.requestNotSupportedForAsset.rawValue
                    && Self.kind(of: asset) != .video {
            // Some edited photos refuse raw resource export (3306); take the rendered image instead, like the share sheet.
            let (data, uti) = try await renderedImageData(of: asset)
            let ext = uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
            primaryFilename = ((res.primary.originalFilename as NSString).deletingPathExtension as NSString).appendingPathExtension(ext) ?? "\(base).\(ext)"
            primaryUTI = uti ?? UTType.jpeg.identifier
            primaryURL = directory.appendingPathComponent("\(base)-\(primaryFilename.sanitizedFilename)")
            try data.write(to: primaryURL)
            appLog("Exported the rendered image of \(res.primary.originalFilename) (raw export not supported)")
        }
        var pairedURL: URL?
        if let paired = res.paired {
            let url = directory.appendingPathComponent("\(base)-\(paired.originalFilename.sanitizedFilename)")
            do {
                try await write(paired, to: url)
                pairedURL = url
            } catch {
                try? FileManager.default.removeItem(at: primaryURL)
                throw error
            }
        }
        let kind: MediaKind = (Self.kind(of: asset) == .livePhoto && pairedURL == nil) ? .photo : Self.kind(of: asset)
        var exported = ExportedAsset(kind: kind, primaryURL: primaryURL, primaryFilename: primaryFilename,
                                     primaryUTI: primaryUTI, pairedVideoURL: pairedURL,
                                     pairedVideoFilename: res.paired?.originalFilename)
        // Edited in Photos: keep the rendered edit too, so a restore doesn't lose crops, filters or trims.
        if let edit = editedResource(for: asset), edit !== res.primary {
            let url = directory.appendingPathComponent("\(base)-edit-\(edit.originalFilename.sanitizedFilename)")
            do {
                try await write(edit, to: url)
                exported.editedURL = url
                exported.editedFilename = edit.originalFilename
            } catch {
                AppLog.shared.warn("Couldn't export the edited version of \(primaryFilename): \(error.localizedDescription)")
            }
        }
        if extras {
            do {
                exported.extras = try await exportExtras(of: asset, into: directory, edit: exported.editedURL != nil)
            } catch {
                exported.cleanup()
                throw error
            }
        }
        return exported
    }

    /// Everything else Photos keeps for `asset` that a restore needs: the RAW of a RAW + JPEG pair (`ra`), and for an
    /// edited asset its adjustment data (`ad`, `ad2`) and an edited Live Photo's video (`epv`). The RAW is part of the
    /// photo, so failing to read it fails the export; the edit's extras only refine a restore and are skipped with a
    /// warning. `allowNetwork: false` uses only what's on the device (never iCloud Photos).
    func exportExtras(of asset: PHAsset, into directory: URL, edit: Bool, allowNetwork: Bool = true,
                      skip: Set<CaptionMeta.Role> = []) async throws -> [ExportedExtra] {
        let resources = PHAssetResource.assetResources(for: asset)
        let base = UUID().uuidString
        var out: [ExportedExtra] = []
        func export(_ r: PHAssetResource, role: CaptionMeta.Role) async throws {
            let url = directory.appendingPathComponent("\(base)-\(role.rawValue)-\(r.originalFilename.sanitizedFilename)")
            try await write(r, to: url, allowNetwork: allowNetwork)
            out.append(ExportedExtra(role: role, url: url, filename: r.originalFilename))
        }
        do {
            if asset.mediaType == .image, !skip.contains(.rawAlternate), resources.contains(where: { $0.type == .photo }),
               let raw = resources.first(where: { $0.type == .alternatePhoto }) {
                try await export(raw, role: .rawAlternate)
            }
        } catch {
            for e in out { try? FileManager.default.removeItem(at: e.url) }
            throw error
        }
        guard edit else { return out }
        // Photos names them Adjustments.plist and AdjustmentsSecondary.data.
        let adjustments = resources.filter { $0.type == .adjustmentData }
        let main = adjustments.first { $0.originalFilename.lowercased().hasSuffix(".plist") } ?? adjustments.first
        let secondary = adjustments.first { $0 !== main }
        let editedVideo = asset.mediaSubtypes.contains(.photoLive) ? resources.first { $0.type == .fullSizePairedVideo } : nil
        let edits: [(PHAssetResource?, CaptionMeta.Role)] = [(main, .adjustment), (secondary, .adjustmentSecondary), (editedVideo, .editedPairedVideo)]
        for (resource, role) in edits {
            guard let resource, !skip.contains(role) else { continue }
            do { try await export(resource, role: role) } catch {
                AppLog.shared.warn("Couldn't export \(role.rawValue) of \(asset.localIdentifier.prefix(8)): \(error.localizedDescription)")
            }
        }
        return out
    }

    /// Writes one resource (e.g. the edited version) into `directory`.
    /// `allowNetwork`: false fails instead of downloading the resource from iCloud Photos.
    func exportResource(_ resource: PHAssetResource, into directory: URL, allowNetwork: Bool = true) async throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString)-\(resource.originalFilename.sanitizedFilename)")
        try await write(resource, to: url, allowNetwork: allowNetwork)
        return url
    }

    /// The rendered edit of an edited asset (`fullSizePhoto` / `fullSizeVideo`), nil if never edited.
    /// Sizes of the files `exportOriginal` writes (original, Live Photo video, edit), from Photos' own records, so free
    /// space can be checked before a large video is copied out. Nil when Photos doesn't say; the export then goes ahead.
    func exportSizes(of asset: PHAsset) -> [Int64]? {
        guard let res = originalResources(for: asset) else { return nil }
        let edit = editedResource(for: asset).flatMap { $0 !== res.primary ? $0 : nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let raw: PHAssetResource? = (asset.mediaType == .image && resources.contains(where: { $0.type == .photo }))
            ? resources.first(where: { $0.type == .alternatePhoto }) : nil
        var sizes: [Int64] = []
        for resource in [res.primary, res.paired, edit, raw].compactMap({ $0 }) {
            // `fileSize` isn't public API, but PHAssetResource has answered to it since iOS 10 and macOS 10.15.
            guard let size = (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value, size > 0 else { return nil }
            sizes.append(size)
        }
        return sizes
    }

    func editedResource(for asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        let original = resources.contains { $0.type == .photo || $0.type == .video }
        guard original else { return nil } // only a rendered version exists: that's already the primary
        let type: PHAssetResourceType = asset.mediaType == .video ? .fullSizeVideo : .fullSizePhoto
        return resources.first { $0.type == type }
    }

    /// The fast version of a video (role `sp`) from what Photos plays: edits and slow motion applied.
    func exportStreamingCopy(of asset: PHAsset, to url: URL) async throws -> (url: URL, width: Int, height: Int) {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.version = .current
        options.deliveryMode = .highQualityFormat
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        let source: AVAsset? = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                let id = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { a, _, _ in cont.resume(returning: a) }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
        try Task.checkCancellation()
        guard let source else { throw PhotoLibraryError.noOriginalResource }
        return try await StreamingCopyEncoder.encode(source, to: url)
    }

    private func renderedImageData(of asset: PHAsset) async throws -> (Data, String?) {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let id = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, info in
                    if (info?[PHImageCancelledKey] as? Bool) == true { cont.resume(throwing: CancellationError()) }
                    else if let data { cont.resume(returning: (data, uti)) }
                    else { cont.resume(throwing: (info?[PHImageErrorKey] as? Error) ?? PhotoLibraryError.noOriginalResource) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }

    private func write(_ resource: PHAssetResource, to url: URL, allowNetwork: Bool = true) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw PhotoLibraryError.noOriginalResource }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        #if DEBUG
        let progressLock = NSLock()
        var lastPct = -1
        options.progressHandler = { progress in
            let pct = Int((progress * 100).rounded())
            let shouldLog = progressLock.withLock {
                if pct >= lastPct + 25 || (lastPct < 0 && pct > 0) { lastPct = pct; return true }
                return false
            }
            if shouldLog { debugLog("iCloud Photos download: \(pct)%") }
        }
        #endif
        let requestBox = PhotoRequestBox<PHAssetResourceDataRequestID> { PHAssetResourceManager.default().cancelDataRequest($0) }
        let writeLock = NSLock()
        var writeError: Error?
        var closed = false
        let closeOnce = {
            let shouldClose = writeLock.withLock { () -> Bool in
                guard !closed else { return false }
                closed = true
                return true
            }
            if shouldClose { Darwin.close(fd) }
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    let id = PHAssetResourceManager.default().requestData(for: resource, options: options, dataReceivedHandler: { data in
                        // Drain every PhotoKit chunk immediately and write via POSIX fd: without autoreleasepool,
                        // multi-GB video exports accumulate bridged NSData slabs on PhotoKit's queue and hit Jetsam OOM.
                        autoreleasepool {
                            let shouldWrite = writeLock.withLock { writeError == nil && !closed }
                            guard shouldWrite else { return }
                            let err: Error? = data.withUnsafeBytes { raw in
                                guard var base = raw.baseAddress else { return nil }
                                var remaining = raw.count
                                while remaining > 0 {
                                    let written = Darwin.write(fd, base, remaining)
                                    if written < 0 {
                                        if errno == EINTR { continue }
                                        return NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                                    }
                                    base = base.advanced(by: written)
                                    remaining -= written
                                }
                                return nil
                            }
                            if let err {
                                writeLock.withLock { if writeError == nil { writeError = err } }
                                requestBox.cancel()
                            }
                        }
                    }, completionHandler: { error in
                        closeOnce()
                        let ioError = writeLock.withLock { writeError }
                        if let ioError {
                            cont.resume(throwing: ioError)
                        } else if let error {
                            if Task.isCancelled || ((error as NSError).domain == PHPhotosErrorDomain && (error as NSError).code == PHPhotosError.userCancelled.rawValue) {
                                cont.resume(throwing: CancellationError())
                            } else {
                                cont.resume(throwing: error)
                            }
                        } else {
                            cont.resume()
                        }
                    })
                    requestBox.set(id)
                }
            } onCancel: {
                requestBox.cancel()
            }
        } catch {
            closeOnce()
            try? fm.removeItem(at: url)
            throw error
        }
    }

    // MARK: - Images

    func image(for asset: PHAsset, targetSize: CGSize, mode: PHImageRequestOptionsDeliveryMode = .highQualityFormat,
               allowNetwork: Bool = true) async -> PlatformImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = mode
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = allowNetwork
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        let resumeLock = NSLock()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                var resumed = false
                let id = PHImageManager.default().requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFit, options: options) { image, info in
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let terminal = info?[PHImageCancelledKey] != nil || info?[PHImageErrorKey] != nil
                    if degraded && mode == .highQualityFormat && !terminal { return }
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { cont.resume(returning: image) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }

    /// ~320 px JPEG under 60 KB for the cloud thumbnail.
    func thumbnailJPEG(for asset: PHAsset) async -> Data? {
        guard let image = await image(for: asset, targetSize: CGSize(width: 320, height: 320)) else { return nil }
        return Self.compressedJPEG(image, maxPixel: 320, maxBytes: 60_000)
    }

    static func compressedJPEG(_ image: PlatformImage, maxPixel: CGFloat, maxBytes: Int) -> Data? {
        autoreleasepool {
            var side = maxPixel
            while side >= 80 {
                let result: Data? = autoreleasepool {
                    let scaled = image.scaledToFit(maxPixel: side)
                    for quality in stride(from: 0.75, through: 0.3, by: -0.15) {
                        if let data = scaled.jpegData(compressionQuality: quality), data.count <= maxBytes { return data }
                    }
                    return nil
                }
                if let result { return result }
                side *= 0.8
            }
            return image.scaledToFit(maxPixel: 80).jpegData(compressionQuality: 0.3)
        }
    }

    // MARK: - Changes

    func deleteAssets(_ identifiers: [String]) async throws {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }

    /// Saves a downloaded original back into Photos, restoring date and location. Returns the new local identifier.
    /// How an edit comes back. Photos keeps an edit as the original plus the rendered result plus a description of the
    /// edit; a restore can only create a new asset, and Apple's way to give it an edit is a content editing output made
    /// from the new asset's placeholder in the same change (adding the edit files as plain resources made Photos crash
    /// on the next edit, developer forums 771373 and 79204).
    enum RestoredEdit: String {
        /// The edit with Photos' own adjustment data: Photos can reopen the edit where it was.
        case photosAdjustments = "with Photos' edit data"
        /// The edit with Lelvo's marker as adjustment data: shown, and Revert gives the original.
        case revertible = "revertible"
        /// What the user saw, saved as the photo itself (how earlier versions restored edits).
        case asShown = "as shown"
        case none = "no edit"
    }

    /// Restores `item` as a new asset from the downloaded `files` (by caption role, `RestorePlan`), trying the most
    /// complete form first: Photos can refuse an edit it can't rebuild, and then a simpler form is tried. Returns the
    /// new asset's local identifier.
    func restore(_ item: MediaItem, plan: RestorePlan, files: [String: URL], albums: [String]) async throws -> String? {
        guard let original = files[plan.original] else { throw PhotoLibraryError.noOriginalResource }
        var attempts: [RestoredEdit] = [.none]
        // Edited photos come back as they looked, the way earlier versions restored them. If Photos refuses the edited
        // representation (for example an edited Live Photo whose still and paired video content identifiers differ),
        // fall back to restoring the untouched original so the photo still comes back.
        if plan.edit != nil, files["e"] != nil { attempts = [.asShown, .none] }
        let leafAlbums = albums.map { AlbumFolderTree.splitPath($0).album }.filter { !$0.isEmpty }
        let existingAlbums = albumCollections(titled: leafAlbums)
        var lastError: Error = PhotoLibraryError.noOriginalResource
        for edit in attempts {
            do {
                let id = try await create(item, original: original, plan: plan, files: files, edit: edit,
                                          albums: leafAlbums, existingAlbums: existingAlbums)
                appLog("Saved \(item.filename) to Photos (edit: \(edit.rawValue), \(leafAlbums.count) album\(leafAlbums.count == 1 ? "" : "s")\(plan.hidden ? ", hidden" : ""))")
                return id
            } catch {
                lastError = error
                AppLog.shared.warn("Photos refused \(item.filename) with edit \(edit.rawValue): \(error.localizedDescription)")
            }
        }
        throw lastError
    }

    private func create(_ item: MediaItem, original: URL, plan: RestorePlan, files: [String: URL], edit: RestoredEdit,
                        albums: [String], existingAlbums: [String: PHAssetCollection]) async throws -> String? {
        let adjustment: PHAdjustmentData? = switch edit {
        case .photosAdjustments: files["ad"].flatMap(Self.photosAdjustmentData)
        case .revertible: PHAdjustmentData(formatIdentifier: "com.shahil-kv.lelvo.restore", formatVersion: "1", data: Data("restored".utf8))
        case .asShown, .none: nil
        }
        if edit == .photosAdjustments, adjustment == nil { throw PhotoLibraryError.noOriginalResource }
        var placeholderId: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            func add(_ type: PHAssetResourceType, _ url: URL, _ name: String?) {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = name
                request.addResource(with: type, fileURL: url, options: options)
            }
            // `asShown`: the edited file stands in for the original, as earlier versions restored it.
            let primary = edit == .asShown ? (files["e"] ?? original) : original
            let primaryName = edit == .asShown ? (item.editedFilename ?? item.filename) : item.filename
            switch item.kind {
            case .video:
                add(.video, primary, primaryName)
            case .photo:
                add(.photo, primary, primaryName)
                if let raw = plan.rawAlternate.flatMap({ files[$0] }) { add(.alternatePhoto, raw, item.roleNames?["ra"]) }
            case .livePhoto:
                add(.photo, primary, primaryName)
                let video = edit == .asShown ? (plan.edit?.pairedVideo.flatMap { files[$0] } ?? files["pv"]) : files["pv"]
                if let video { add(.pairedVideo, video, item.pairedVideoFilename) }
            }
            if let adjustment, let rendered = files["e"], let placeholder = request.placeholderForCreatedAsset {
                let output = PHContentEditingOutput(placeholderForCreatedAsset: placeholder)
                output.adjustmentData = adjustment
                let type = UTType(filenameExtension: rendered.pathExtension) ?? (item.kind == .video ? .quickTimeMovie : .jpeg)
                let target = item.kind == .video ? output.renderedContentURL : ((try? output.renderedContentURL(for: type)) ?? output.renderedContentURL)
                try? FileManager.default.removeItem(at: target)
                try? FileManager.default.copyItem(at: rendered, to: target)
                request.contentEditingOutput = output
            }
            request.creationDate = item.creationDate
            if let lat = item.latitude, let lon = item.longitude { request.location = CLLocation(latitude: lat, longitude: lon) }
            request.isFavorite = plan.favorite
            request.isHidden = plan.hidden
            if let placeholder = request.placeholderForCreatedAsset {
                for title in albums {
                    if let album = existingAlbums[title] {
                        PHAssetCollectionChangeRequest(for: album)?.addAssets([placeholder] as NSArray)
                    } else {
                        PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title).addAssets([placeholder] as NSArray)
                    }
                }
            }
            placeholderId = request.placeholderForCreatedAsset?.localIdentifier
        }
        return placeholderId
    }

    /// The user's albums with these titles (the first of each title), fetched before a change so it can add to them.
    private func albumCollections(titled titles: [String]) -> [String: PHAssetCollection] {
        guard !titles.isEmpty else { return [:] }
        // By name without surrounding spaces, as notes keep them (§7.3), so "Trip " in Photos is the album "Trip".
        let wanted = Dictionary(titles.map { (MetaLog.albumName($0) ?? $0, $0) }, uniquingKeysWith: { a, _ in a })
        var found: [String: PHAssetCollection] = [:]
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { c, _, _ in
            if let t = c.localizedTitle, let asked = wanted[MetaLog.albumName(t) ?? t], found[asked] == nil { found[asked] = c }
        }
        return found
    }

    /// Photos' adjustment data from a backed-up `Adjustments.plist` (its format identifier, version and data).
    static func photosAdjustmentData(_ url: URL) -> PHAdjustmentData? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let format = plist["adjustmentFormatIdentifier"] as? String,
              let version = plist["adjustmentFormatVersion"] as? String,
              let payload = plist["adjustmentData"] as? Data else { return nil }
        return PHAdjustmentData(formatIdentifier: format, formatVersion: version, data: payload)
    }
}

/// Bridges Swift task cancellation to PhotoKit request IDs, even if cancellation fires before the ID is stored.
final class PhotoRequestBox<ID>: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelBlock: (ID) -> Void
    private var id: ID?
    private var cancelled = false

    init(cancel: @escaping (ID) -> Void) { self.cancelBlock = cancel }

    func set(_ id: ID) {
        let shouldCancel: Bool = lock.withLock {
            self.id = id
            return cancelled
        }
        if shouldCancel { cancelBlock(id) }
    }

    func cancel() {
        let current: ID? = lock.withLock {
            cancelled = true
            return id
        }
        if let current { cancelBlock(current) }
    }
}

#if os(iOS)
extension UIImage {
    func scaledToFit(maxPixel: CGFloat) -> UIImage {
        let pixelW = size.width * scale, pixelH = size.height * scale
        let ratio = min(1, maxPixel / max(pixelW, pixelH))
        let target = CGSize(width: max(1, (pixelW * ratio).rounded()), height: max(1, (pixelH * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
#endif

extension String {
    var sanitizedFilename: String {
        // Cut to fit the file system's name limit too (I13); the full name stays in the caption.
        FileNames.safe(self)
    }

    var mimeTypeForFilename: String {
        let ext = (self as NSString).pathExtension
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }
}

import AVFoundation

/// Codec and HDR flavour of a video, for the caption (`c`, `hdr`).
enum VideoInfo {
    struct Result { let codec: String?; let hdr: Int }

    static func inspect(asset: PHAsset) async -> Result? {
        guard asset.mediaType == .video else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.version = .original
        let avAsset: AVAsset? = await withCheckedContinuation { cont in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { a, _, _ in cont.resume(returning: a) }
        }
        guard let avAsset else { return nil }
        return await inspect(asset: avAsset)
    }

    /// Same inspection for a file already open as an `AVAsset`. Takeout import has no `PHAsset`.
    static func inspect(asset: AVAsset) async -> Result? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let formats = try? await track.load(.formatDescriptions), let desc = formats.first else { return nil }
        let subtype = CMFormatDescriptionGetMediaSubType(desc)
        let codec: String?
        switch subtype {
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: codec = "hevc"
        case kCMVideoCodecType_H264: codec = "h264"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes422LT,
             kCMVideoCodecType_AppleProRes422Proxy, kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ:
            codec = "prores"
        case 0x64766831 /* dvh1 */, 0x64766865 /* dvhe */: codec = "hevc"
        default: codec = nil
        }
        var hdr = 0
        let characteristics = (try? await track.load(.mediaCharacteristics)) ?? []
        if characteristics.contains(.containsHDRVideo) { hdr = 1 }
        if subtype == 0x64766831 || subtype == 0x64766865 { hdr = 2 }
        if let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any],
           let atoms = ext["SampleDescriptionExtensionAtoms"] as? [String: Any], atoms["dvcC"] != nil || atoms["dvvC"] != nil {
            hdr = 2
        }
        return Result(codec: codec, hdr: hdr)
    }
}
