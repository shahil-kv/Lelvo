import Foundation
import Photos
import Vision
import CoreLocation
import LelvoCore

/// On-device search (#14). Vision reads each photo once (text in it, and things and scenes) into the local database;
/// places come from the photo's location, dates and kinds from the timeline itself. Photos are read on the device and
/// never sent anywhere. Place names are looked up once per ~1 km area with Apple's geocoder, which receives only that
/// rounded location.
final class SearchService: @unchecked Sendable {
    private let store: LibraryStore
    private let photos: PhotoLibraryService
    private let media: () -> CloudMediaService
    private let lock = NSLock()
    private var running = false
    /// True after a full pass found zero unindexed photos and zero remaining places; cleared on any timeline change or reset.
    private var upToDate = false
    private var places: [String: String]?
    private var _status: (indexed: Int, total: Int) = (0, 0)
    /// (read, to read) of the last indexing pass, for Search's footer.
    var status: (indexed: Int, total: Int) {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }

    static let didIndex = Notification.Name("Lelvo.searchDidIndex")

    init(store: LibraryStore, photos: PhotoLibraryService, media: @escaping () -> CloudMediaService) {
        self.store = store
        self.photos = photos
        self.media = media
    }

    // MARK: - Query

    /// Free words (dates, places, filenames, albums, kinds) and the full index including Vision text/things (#16D).
    struct Indexes: Sendable {
        let free: SearchIndex
        let full: SearchIndex
    }

    /// The inverted index of every entry's words, built once per library change so typing is a lookup.
    /// Pass `includeFree: false` for Pro users so only the full index is built (half the CPU and RAM).
    func index(for entries: [GalleryEntry], includeFree: Bool = true) -> Indexes {
        let indexed = (try? store.searchWords()) ?? [:]
        let places = loadPlaces()
        var freePairs: [(id: String, words: [String])] = []
        var fullPairs: [(id: String, words: [String])] = []
        if includeFree { freePairs.reserveCapacity(entries.count) }
        fullPairs.reserveCapacity(entries.count)
        for e in entries {
            var free = SearchMatcher.dateWords(e.date)
            if let cell = Self.cell(e), let place = places[cell] { free += SearchMatcher.words(place) }
            if let item = e.item {
                free += SearchMatcher.words(((item.albums ?? []) + [item.filename]).joined(separator: " "))
            }
            free += Self.kindWords(e)
            if includeFree { freePairs.append((e.id, free)) }
            var full = free
            if let words = indexed[e.id] { full += words.split(separator: " ").map(String.init) }
            fullPairs.append((e.id, full))
        }
        return Indexes(free: includeFree ? SearchIndex(entries: freePairs) : .empty,
                       full: SearchIndex(entries: fullPairs))
    }

    /// Places, months and kinds for Search, each with its newest item as the cover, in one pass over the timeline.
    func suggestions(for entries: [GalleryEntry]) -> SearchSuggestions {
        let places = loadPlaces()
        var builder = SearchSuggestions.Builder()
        let calendar = Calendar.current
        let format = DateFormatter()
        format.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        // The timeline is in date order, so each month's name is made once rather than once per photo.
        var month: (start: Date, end: Date, name: String)?
        for e in entries {
            var monthName: String?
            if let date = e.date {
                if let m = month, date >= m.start, date < m.end {
                    monthName = m.name
                } else if let range = calendar.dateInterval(of: .month, for: date) {
                    let name = format.string(from: date)
                    month = (range.start, range.end, name)
                    monthName = name
                }
            }
            let place = Self.cell(e).flatMap { places[$0]?.split(separator: ",").first }.map(String.init)
            builder.add(id: e.id, place: place, month: monthName, kinds: Self.kinds(e))
        }
        return builder.build()
    }

    /// The name found for a `SearchMatcher.placeCell` (first part, e.g. the city), if it was looked up.
    func placeName(cell: String) -> String? {
        loadPlaces()[cell]?.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func cell(_ e: GalleryEntry) -> String? {
        if let loc = e.asset?.location { return SearchMatcher.placeCell(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude) }
        if let item = e.item, let lat = item.latitude, let lon = item.longitude { return SearchMatcher.placeCell(latitude: lat, longitude: lon) }
        return nil
    }

    /// The kinds Search suggests, from the same facts as `kindWords`, so a suggestion's search finds what it counted.
    private static func kinds(_ e: GalleryEntry) -> Set<SearchSuggestions.Kind> {
        var out: Set<SearchSuggestions.Kind> = []
        if e.isVideo { out.insert(.videos) }
        if e.isLive { out.insert(.livePhotos) }
        if e.asset?.isFavorite == true || e.item?.favorite == true { out.insert(.favorites) }
        if e.asset?.mediaSubtypes.contains(.photoScreenshot) == true { out.insert(.screenshots) }
        return out
    }

    private static func kindWords(_ e: GalleryEntry) -> [String] {
        var out: [String] = []
        if e.isVideo { out += ["video", "videos"] }
        if e.isLive { out += ["live", "photo"] }
        if !e.isVideo { out += ["photo", "photos"] }
        if e.asset?.isFavorite == true || e.item?.favorite == true { out += ["favorite", "favourite", "favorites"] }
        if let a = e.asset {
            if a.mediaSubtypes.contains(.photoScreenshot) { out += ["screenshot", "screenshots"] }
            if a.mediaSubtypes.contains(.photoPanorama) { out += ["panorama"] }
        }
        return out
    }

    // MARK: - Indexing

    /// Reads photos not read yet (or edited since) until done or `isCancelled`. One pass at a time.
    func index(isCancelled: @escaping @Sendable () -> Bool) async {
        let start: Bool = lock.withLock {
            // A pass still finishing (the app was left and opened again): it runs once more when done.
            if running { rerun = true; return false }
            running = true
            return true
        }
        guard start else { return }
        defer {
            let again: Bool = lock.withLock {
                running = false
                // If `indexInForeground` owns this pass, let its wrapper clear `foreground` before restarting.
                guard foreground == nil, rerun else { return false }
                rerun = false
                return true
            }
            if again { indexInForeground() }
        }
        guard PhotoLibraryService.hasAccess || ((try? store.hasItems(status: .backedUp)) ?? false) else { return }
        let started = Date()

        // Policy guardrail (Telegram API 1.5 & Google Limited Use): on-device Vision ML runs ONLY on local
        // device photos — never downloads cloud-only media from Telegram or Google Drive for ML indexing.
        // Locked Folder items are never indexed or cached for search.
        let lockedLocal = await MainActor.run { LockedFolderStore.shared.pendingLocalIds }
            .union(((try? store.lockedItems()) ?? []).compactMap(\.localIdentifier))
        var work: [(key: String, stamp: String, asset: PHAsset)] = []
        if PhotoLibraryService.hasAccess {
            photos.fetchAllAssets().enumerateObjects { a, _, _ in
                guard !lockedLocal.contains(a.localIdentifier) else { return }
                work.append((a.localIdentifier, "p\(Int64(a.modificationDate?.timeIntervalSince1970 ?? 0))", a))
            }
        }
        let stamps = (try? store.searchStamps()) ?? [:]
        // Entries that are gone from the timeline leave the index.
        let keys = Set(work.map(\.key))
        try? store.deleteSearch(keys: stamps.keys.filter { !keys.contains($0) })
        let todo = work.filter { stamps[$0.key] != $0.stamp }
        status = (work.count - todo.count, work.count)
        if !todo.isEmpty { NotificationCenter.default.post(name: Self.didIndex, object: nil) }
        // Place names come from the network, photos from the device: both at once.
        let places = Task.detached(priority: .utility) { [self] in await lookUpPlaces(isCancelled: isCancelled) }

        var done = 0, missing = 0
        var lastNotice = Date()
        for entry in todo {
            if isCancelled() || Task.isCancelled || Self.isTooHot { break }
            let image = await phoneImage(entry.asset)
            guard let image else {
                // No image yet (only in iCloud Photos on mobile data): not marked as read,
                // so a later pass tries again.
                missing += 1
                continue
            }
            let found = Self.read(image)
            try? store.setSearch(key: entry.key, stamp: entry.stamp, words: found.words, things: found.things,
                                 score: found.score, utility: found.utility)
            done += 1
            status = (work.count - todo.count + done, work.count - missing)
            // Search and Memories rebuild on this: often enough to see progress, not on every photo.
            if Date().timeIntervalSince(lastNotice) > 20 {
                lastNotice = Date()
                NotificationCenter.default.post(name: Self.didIndex, object: nil)
            }
            // On battery, leave room for everything else the phone is doing.
            if !Device.isCharging { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        status = (work.count - todo.count + done, work.count - missing)
        if Task.isCancelled { places.cancel() }
        let placesResult = await places.value
        let finishedCleanly = !Task.isCancelled && !isCancelled() && !Self.isTooHot
        if finishedCleanly && todo.count == done && missing == 0 && placesResult.remaining == 0 {
            lock.withLock { upToDate = true }
        }
        if done > 0 || placesResult.found > 0 {
            NotificationCenter.default.post(name: Self.didIndex, object: nil)
        }
        if done > 0 || !todo.isEmpty || placesResult.found > 0 {
            appLog(String(format: "Search index: read %d of %d new photos (%d of %d indexed, %d without an image yet) in %.0f s",
                          done, todo.count, status.indexed, status.total, missing, Date().timeIntervalSince(started)))
        }
    }

    /// Marks the search index dirty after a photo library or cloud index change so the next foreground pass runs.
    func markDirty() {
        lock.withLock { upToDate = false }
    }

    /// Stops any running search pass and wipes cached status and geocoded places (called on sign-out / reset).
    func reset() {
        stopForeground()
        lock.withLock {
            _status = (0, 0)
            upToDate = false
            places = nil
        }
        try? FileManager.default.removeItem(at: placesURL)
        try? FileManager.default.removeItem(at: AppPaths.support.appendingPathComponent("search-places.json"))
    }

    private var foreground: Task<Void, Never>?
    /// Which `indexInForeground` call owns `foreground`, so an older pass ending can't clear a newer one.
    private var foregroundToken = UUID()
    private var rerun = false
    /// Pauses background Vision indexing & thumbnail fetches while the user is actively viewing photos or videos.
    private var viewerOpen = false
    private var resumeAfterViewer = false

    private static var isTooHot: Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    private static var isBackupBusy: Bool {
        AppEnvironment.shared.engine.isRunning
    }

    private var isViewerOpen: Bool {
        lock.withLock { viewerOpen }
    }

    func setViewerOpen(_ open: Bool) {
        if open {
            let hadActive: Bool = lock.withLock {
                viewerOpen = true
                let active = foreground != nil || running || rerun
                if active { resumeAfterViewer = true }
                return active
            }
            if hadActive { stopForeground() }
        } else {
            let shouldResume: Bool = lock.withLock {
                viewerOpen = false
                let resume = resumeAfterViewer
                resumeAfterViewer = false
                return resume
            }
            if shouldResume { indexInForeground(delay: 2) }
        }
    }

    /// While the app is open, as Ente and Immich read photos for search: at low priority, a short pause between photos
    /// when not charging, and not at all in Low Power Mode, when the device is hot, while the viewer is open, or while
    /// a backup run is actively uploading (avoids competing for CPU and Drive connections).
    func indexInForeground(delay: TimeInterval = 0) {
        if lock.withLock({ upToDate }) { return }
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled, !Self.isTooHot, !Self.isBackupBusy, !isViewerOpen else {
            if isViewerOpen { lock.withLock { resumeAfterViewer = true } }
            return
        }
        lock.withLock {
            // A pass is already running (e.g. phone photos before sign-in): run one more pass after it ends so newly
            // restored cloud items are picked up without restarting the app.
            guard foreground == nil else { rerun = true; return }
            let token = UUID()
            foregroundToken = token
            foreground = Task.detached(priority: .utility) { [self] in
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard !Task.isCancelled else {
                        lock.withLock { if foregroundToken == token { foreground = nil } }
                        return
                    }
                }
                await index(isCancelled: { ProcessInfo.processInfo.isLowPowerModeEnabled || Self.isTooHot || Self.isBackupBusy || self.isViewerOpen })
                let again: Bool = lock.withLock {
                    if foregroundToken == token { foreground = nil }
                    guard foreground == nil, rerun, !viewerOpen else { return false }
                    rerun = false
                    return true
                }
                if again { indexInForeground() }
            }
        }
    }

    func stopForeground() {
        let task: Task<Void, Never>? = lock.withLock {
            let current = foreground
            foreground = nil
            rerun = false
            return current
        }
        task?.cancel()
    }

    /// Text in the photo, the things and scenes Vision recognises, and (iOS 18 and macOS 15 on) how good it looks and
    /// whether it's a screenshot or document, all on the device.
    private static func read(_ image: CGImage) -> (words: String, things: [String], score: Double?, utility: Bool) {
        autoreleasepool {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = .accurate
            text.usesLanguageCorrection = true
            text.automaticallyDetectsLanguage = true
            let things = VNClassifyImageRequest()
            var requests: [VNRequest] = [text, things]
            var aesthetics: VNRequest?
            if #available(iOS 18.0, macOS 15.0, *) {
                let r = VNCalculateImageAestheticsScoresRequest()
                aesthetics = r
                requests.append(r)
            }
            try? VNImageRequestHandler(cgImage: image).perform(requests)
            let lines = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let labels = Array((things.results ?? []).filter { $0.confidence >= 0.35 }.prefix(10).map(\.identifier))
            var score: Double?, utility = false
            if #available(iOS 18.0, macOS 15.0, *), let r = (aesthetics as? VNCalculateImageAestheticsScoresRequest)?.results?.first {
                score = Double(r.overallScore)
                utility = r.isUtility
            }
            return (SearchMatcher.storedWords(text: lines, things: labels), labels, score, utility)
        }
    }

    /// Big enough to read text in, from what's on the device (nothing is downloaded from iCloud Photos for this).
    /// A photo kept only in iCloud Photos (Optimize Storage) comes as a small image from iCloud on Wi-Fi, as Photos
    /// reads its own; on mobile data it waits for a later pass.
    private func phoneImage(_ asset: PHAsset) async -> CGImage? {
        guard let image = await photos.image(for: asset, targetSize: CGSize(width: 1024, height: 1024),
                                             mode: .highQualityFormat, allowNetwork: !NetworkStatus.shared.isExpensive) else { return nil }
        return Self.cgImage(image)
    }

    private static func cgImage(_ image: PlatformImage) -> CGImage? {
        #if os(macOS)
        image.cgImageValue
        #else
        image.cgImage
        #endif
    }

    // MARK: - Places

    private var placesURL: URL { AppPaths.caches.appendingPathComponent("search-places.json") }

    private func loadPlaces() -> [String: String] {
        lock.withLock {
            if let places { return places }
            let loaded = (try? Data(contentsOf: placesURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            places = loaded
            return loaded
        }
    }

    /// Names for areas not looked up yet, one request at a time with a pause between, as Apple's geocoder asks.
    private func lookUpPlaces(isCancelled: @escaping @Sendable () -> Bool) async -> (found: Int, remaining: Int) {
        var cells = Set<String>()
        var coords: [String: CLLocation] = [:]
        func add(_ lat: Double, _ lon: Double) {
            let cell = SearchMatcher.placeCell(latitude: lat, longitude: lon)
            // Apple's geocoder gets the middle of the ~1 km area, never a photo's own location.
            if cells.insert(cell).inserted { coords[cell] = CLLocation(latitude: (lat * 100).rounded() / 100, longitude: (lon * 100).rounded() / 100) }
        }
        let lockedItems = (try? store.lockedItems()) ?? []
        let lockedLocalIds = await MainActor.run { LockedFolderStore.shared.pendingLocalIds }
            .union(lockedItems.compactMap(\.localIdentifier))
        if PhotoLibraryService.hasAccess {
            photos.fetchAllAssets().enumerateObjects { a, _, _ in
                guard !lockedLocalIds.contains(a.localIdentifier) else { return }
                if let c = a.location?.coordinate { add(c.latitude, c.longitude) }
            }
        }
        for item in (try? store.items(status: .backedUp)) ?? [] where item.locked != true && item.hidden != true {
            if let lat = item.latitude, let lon = item.longitude { add(lat, lon) }
        }
        var known = loadPlaces()
        let missing = cells.filter { known[$0] == nil }
        guard !missing.isEmpty else { return (0, 0) }
        guard NetworkStatus.shared.isOnline else { return (0, missing.count) }
        let geocoder = CLGeocoder()
        var found = 0
        var flushed = 0
        var lastFlush = Date()
        func publishPlaces() {
            lock.withLock { places = known }
            if let data = try? JSONEncoder().encode(known) { try? data.write(to: placesURL, options: .atomic) }
            flushed = found
            lastFlush = Date()
            NotificationCenter.default.post(name: Self.didIndex, object: nil)
        }
        for cell in missing {
            if isCancelled() || Task.isCancelled { break }
            guard let location = coords[cell] else { continue }
            if let mark = try? await geocoder.reverseGeocodeLocation(location).first {
                let parts = [mark.locality ?? mark.subAdministrativeArea, mark.administrativeArea, mark.country]
                    + (mark.areasOfInterest ?? []) + [mark.subLocality]
                known[cell] = parts.compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
                found += 1
                // Publish in batches so Search places and Memories trip titles appear right after sign-in instead of
                // waiting minutes for every area to finish (or until the app is closed).
                let batch = flushed == 0 ? 3 : 8
                if found - flushed >= batch || Date().timeIntervalSince(lastFlush) >= 10 { publishPlaces() }
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        if found > flushed { publishPlaces() }
        if found > 0 { appLog("Search index: named \(found) of \(missing.count) new places") }
        return (found, max(0, missing.count - found))
    }
}
