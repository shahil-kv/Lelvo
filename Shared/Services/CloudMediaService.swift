import Foundation
import ImageIO
import AVFoundation
import LelvoCore

/// Thumbnails and full-size originals for cloud items, with an in-memory cache, a 300 MB thumbnail
/// disk cache and a size-capped LRU cache for viewed originals. Videos stream instead (`StreamingAsset`).
final class CloudMediaService: @unchecked Sendable {
    private unowned let env: AppEnvironment
    private let memory = NSCache<NSString, PlatformImage>()
    /// Thumbnails are small; more in parallel fills the grid faster without starving full-size downloads.
    /// Thumbnails being downloaded: up to 16 at once, with at least 12 slots reserved exclusively for visible
    /// on-screen tiles so off-screen prefetches never stall what the user is looking at (`PriorityGate`).
    private let gate = PriorityGate(limit: 16, backgroundLimit: 4)
    /// True while visible on-screen thumbnails are still being fetched (used so video preloading waits its turn).
    var isLoadingVisibleThumbnails: Bool { get async { await gate.hasUrgentWork } }
    private let inflight = InflightRegistry()
    private let originals = SharedWork<URL>()

    init(environment: AppEnvironment) {
        self.env = environment
        #if os(macOS)
        memory.countLimit = 800
        memory.totalCostLimit = 120 * 1024 * 1024
        #else
        // `ThumbnailPipeline.memory` already caches decoded grid tiles; keep this secondary cache compact on iOS
        // so cloud thumbnails are never double-buffered across two large NSCaches.
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if ramGB <= 4.5 {
            memory.countLimit = 120
            memory.totalCostLimit = 12 * 1024 * 1024
        } else if ramGB <= 6.5 {
            memory.countLimit = 200
            memory.totalCostLimit = 20 * 1024 * 1024
        } else {
            memory.countLimit = 320
            memory.totalCostLimit = 32 * 1024 * 1024
        }
        #endif
    }

    static func thumbnailKey(_ item: MediaItem) -> String { "t_\(item.id)" }
    static func originalKey(_ item: MediaItem, role: String) -> String { "o_\(item.id)_\(role)" }

    func cachedThumbnail(for item: MediaItem) -> PlatformImage? {
        memory.object(forKey: item.id as NSString)
    }

    /// Reads the 320 px thumbnail from the local disk cache if present (no network), for instant viewer placeholders.
    func diskCachedThumbnail(for item: MediaItem) -> PlatformImage? {
        if let img = memory.object(forKey: item.id as NSString) { return img }
        guard item.locked != true else { return nil }
        guard let url = env.thumbnailCache.url(for: Self.thumbnailKey(item)),
              let img = Self.downsampled(url, maxPixel: 400) else { return nil }
        memory.setObject(img, forKey: item.id as NSString, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4))
        return img
    }

    /// Ephemeral directory for locked originals/screen copies while the Locked Folder session is open;
    /// wiped completely when `lockSession()` runs or caches are cleared.
    private var lockedTempDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LelvoLockedMedia", isDirectory: true)
    }

    private func ensureLockedTempDirectory() throws -> URL {
        var dir = lockedTempDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dir.path)
        #endif
        return dir
    }

    /// `urgent`: a tile or screen is waiting for it; false for loading ahead of the scroll.
    func thumbnail(for item: MediaItem, urgent: Bool = true, priority: Int? = nil) async throws -> PlatformImage {
        if let img = memory.object(forKey: item.id as NSString) { return img }
        if let demo = DemoMode.fileURL(for: item) {
            guard let image = await Self.demoImage(demo) else { throw MediaReader.ReadError.missing }
            memory.setObject(image, forKey: item.id as NSString)
            return image
        }
        let key = Self.thumbnailKey(item)
        let tdPriority = priority ?? (urgent ? 20 : 8)
        // Already waiting as a prefetch: this request joins it below, so move it to the front.
        if urgent { await gate.promote(key) }
        if item.locked == true {
            // Never persist decrypted plaintext thumbnails of Locked Folder items to disk.
            try await env.waitForStorage(timeout: 30)
            let data = try await gate.run(key: key, urgent: urgent) { try await self.env.reader.thumbnailData(item, priority: tdPriority) }
            guard let image = Self.downsampled(data, maxPixel: 400) else { throw MediaReader.ReadError.missing }
            memory.setObject(image, forKey: item.id as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
            return image
        }
        let url = try await inflight.run(key) { [self] in
            if let cached = env.thumbnailCache.url(for: key) { return cached }
            // Cold start: wait for the Telegram session instead of failing the tile.
            try await env.waitForStorage(timeout: 30)
            let data = try await gate.run(key: key, urgent: urgent) { try await self.env.reader.thumbnailData(item, priority: tdPriority) }
            return try env.thumbnailCache.store(data: data, for: key, ext: "jpg")
        }
        guard let image = Self.downsampled(url, maxPixel: 400) else { throw MediaReader.ReadError.missing }
        memory.setObject(image, forKey: item.id as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        return image
    }

    /// What the user sees: the edited version when the item was edited in Photos, else the original.
    func displayed(for item: MediaItem, priority: Int? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        try await original(for: item, role: item.hasEdit == true && !item.parts("e").isEmpty ? .edited : .original, priority: priority, progress: progress)
    }

    static func displayedFilename(_ item: MediaItem) -> String {
        item.hasEdit == true && !item.parts("e").isEmpty ? (item.editedFilename ?? item.filename) : item.filename
    }

    /// Downloads (or returns the cached) full original for photos, sharing and saving.
    func original(for item: MediaItem, role: UploadRole = .original, priority explicitPriority: Int? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        if let demo = DemoMode.fileURL(for: item) { return demo }
        let r = MediaItem.captionRole(role)
        let name = role == .pairedVideo ? (item.pairedVideoFilename ?? "video.mov")
            : role == .edited ? (item.editedFilename ?? item.filename) : item.filename
        let ext = (name as NSString).pathExtension.lowercased()
        let key = Self.originalKey(item, role: r)
        env.originalsCache.setCapacity(Prefs.mediaCacheBytes)
        // Someone is following it (viewer, saving, sharing): top priority, and they can stop it.
        let priority = explicitPriority ?? (progress != nil ? 32 : 16)
        if item.locked == true {
            return try await originals.run(key, progress: progress) { [self] report in
                try await env.waitForStorage(timeout: 30)
                let dir = try ensureLockedTempDirectory()
                let dest = dir.appendingPathComponent("\(key).\(ext.isEmpty ? "bin" : ext)")
                if FileManager.default.fileExists(atPath: dest.path) { return dest }
                let tmp = dir.appendingPathComponent(UUID().uuidString)
                do {
                    try await env.reader.download(item, role: r, to: tmp, evict: true, priority: priority, progress: report)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    return dest
                } catch {
                    try? FileManager.default.removeItem(at: tmp)
                    throw error
                }
            }
        }
        return try await originals.run(key, progress: progress) { [self] report in
            if let cached = env.originalsCache.url(for: key) { return cached }
            try await env.waitForStorage(timeout: 30)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try await env.reader.download(item, role: r, to: tmp, priority: priority, progress: report)
                return try env.originalsCache.store(file: tmp, for: key, ext: ext.isEmpty ? "bin" : ext)
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
        }
    }

    /// One stored file of an item, by caption role, as a temporary file named like the original file (Photos reads the
    /// type from the extension). The caller deletes its folder.
    /// `evict`: bulk restore writes straight to the temp file and drops TDLib's cached copy afterwards instead of
    /// filling the viewing cache and disk.
    func restoreFile(for item: MediaItem, role: String, evict: Bool = false, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let name: String = switch role {
        case "o": item.filename
        case "pv": item.pairedVideoFilename ?? "video.mov"
        case "e": item.editedFilename ?? item.filename
        default: item.roleNames?[role] ?? "\(role).bin"
        }
        if evict {
            if ["o", "pv", "e"].contains(role) {
                if let demo = DemoMode.fileURL(for: item) { return try shareableCopy(of: demo, filename: name) }
                if let cached = env.originalsCache.url(for: Self.originalKey(item, role: role)) {
                    progress?(1)
                    return try shareableCopy(of: cached, filename: name)
                }
            }
            try await env.waitForStorage(timeout: 30)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Share-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(name.sanitizedFilename)
            do {
                try await env.reader.download(item, role: role, to: dest, evict: true, priority: 32, progress: progress)
                return dest
            } catch {
                try? FileManager.default.removeItem(at: dir)
                throw error
            }
        }
        let cached: URL
        switch role {
        case "o": cached = try await original(for: item, role: .original, progress: progress)
        case "pv": cached = try await original(for: item, role: .pairedVideo)
        case "e": cached = try await original(for: item, role: .edited)
        default:
            try await env.waitForStorage(timeout: 30)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await env.reader.download(item, role: role, to: tmp, evict: true)
            return try shareableCopy(of: tmp, filename: name)
        }
        return try shareableCopy(of: cached, filename: name)
    }

    /// The screen copy of a big photo (role `d`), downloaded once and cached like originals.
    func screenCopy(for item: MediaItem, priority: Int = 32) async throws -> URL {
        let key = Self.originalKey(item, role: "d")
        if item.locked == true {
            return try await inflight.run(key) { [self] in
                try await env.waitForStorage(timeout: 30)
                let dir = try ensureLockedTempDirectory()
                let dest = dir.appendingPathComponent("\(key).jpg")
                if FileManager.default.fileExists(atPath: dest.path) { return dest }
                let tmp = dir.appendingPathComponent(UUID().uuidString)
                do {
                    try await env.reader.download(item, role: "d", to: tmp, evict: true, priority: priority)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    return dest
                } catch {
                    try? FileManager.default.removeItem(at: tmp)
                    throw error
                }
            }
        }
        return try await inflight.run(key) { [self] in
            if let cached = env.originalsCache.url(for: key) { return cached }
            try await env.waitForStorage(timeout: 30)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: tmp) }
            try await env.reader.download(item, role: "d", to: tmp, priority: priority)
            return try env.originalsCache.store(file: tmp, for: key, ext: "jpg")
        }
    }

    /// What a viewer shows first: the original when it's already here, else the screen copy when there is one (a
    /// few hundred KB instead of up to 40 MB), else the original. Zooming in, sharing and saving use the original.
    func shownFirst(for item: MediaItem, priority: Int = 32) async throws -> (url: URL, isScreenCopy: Bool) {
        if item.hasScreenCopy, !hasDisplayed(item), let copy = try? await screenCopy(for: item, priority: priority) { return (copy, true) }
        return (try await displayed(for: item, priority: priority), false)
    }

    struct LoadedPhoto {
        let image: PlatformImage
        let url: URL?
        let isScreenCopy: Bool
    }

    /// Loads and decodes the viewer's first sharp photo with minimal latency: on Google Drive, single-part encrypted
    /// files up to 8 MiB decrypt and decode straight from RAM while persisting to disk asynchronously (skipping the
    /// blocking atomic temp write + move + read-back before painting on screen). Logs exact net/decrypt/decode timing.
    func loadPhotoForViewer(_ item: MediaItem, maxPixel: CGFloat, priority: Int = 32) async throws -> LoadedPhoto? {
        let opened = Date()
        let useScreenCopy = item.hasScreenCopy && !hasDisplayed(item)
        let role = useScreenCopy ? "d" : (item.hasEdit == true && !item.parts("e").isEmpty ? "e" : "o")
        let key = Self.originalKey(item, role: role)
        let name = useScreenCopy ? "screen.jpg" : Self.displayedFilename(item)
        let ext = (name as NSString).pathExtension.lowercased()
        let providerLabel = env.library.location?.kind.rawValue ?? (env.usesTelegram ? "telegram" : "drive")

        // 1. Already cached on disk (skip network completely).
        if item.locked != true, let cachedURL = env.originalsCache.url(for: key) {
            let decStart = Date()
            let image = await Task.detached(priority: .userInitiated) {
                Self.decodeForDisplay(url: cachedURL, maxPixel: maxPixel)
            }.value
            let decodeSec = Date().timeIntervalSince(decStart)
            guard let image else { return nil }
            Self.logDetailedPhotoTiming(item, provider: providerLabel, screenCopy: useScreenCopy,
                                        total: Date().timeIntervalSince(opened), net: 0, decrypt: 0,
                                        decode: decodeSec, bytes: nil, cached: true)
            return LoadedPhoto(image: image, url: cachedURL, isScreenCopy: useScreenCopy)
        }

        // 2. Drive RAM-direct fast path (single-part encrypted <= 8 MiB): 1 HTTPS RTT -> decrypt in RAM -> decode
        // straight from RAM -> show on screen immediately; persist to originalsCache off the critical path.
        if !env.usesTelegram, DemoMode.fileURL(for: item) == nil {
            try await env.waitForStorage(timeout: 30)
            if let whole = try await env.reader.readWholeDriveEncrypted(item, role: role, priority: priority) {
                let decStart = Date()
                let plainData = whole.data
                let image = await Task.detached(priority: .userInitiated) {
                    Self.decodeForDisplay(data: plainData, maxPixel: maxPixel)
                }.value
                let decodeSec = Date().timeIntervalSince(decStart)
                guard let image else { return nil }
                if item.locked != true {
                    let cache = env.originalsCache
                    let capacity = Prefs.mediaCacheBytes
                    let safeExt = ext.isEmpty ? "bin" : ext
                    Task.detached(priority: .utility) {
                        cache.setCapacity(capacity)
                        _ = try? cache.store(data: plainData, for: key, ext: safeExt)
                    }
                }
                Self.logDetailedPhotoTiming(item, provider: providerLabel, screenCopy: useScreenCopy,
                                            total: Date().timeIntervalSince(opened), net: whole.netSeconds,
                                            decrypt: whole.decryptSeconds, decode: decodeSec,
                                            bytes: Int64(plainData.count), cached: false)
                return LoadedPhoto(image: image, url: nil, isScreenCopy: useScreenCopy)
            }
        }

        // 3. Standard file path (Telegram, DemoMode, or > 8 MiB multi-chunk Drive files).
        let fetchStart = Date()
        let first = try await shownFirst(for: item, priority: priority)
        let fetchSec = Date().timeIntervalSince(fetchStart)
        let decStart = Date()
        let image = await Task.detached(priority: .userInitiated) {
            Self.decodeForDisplay(url: first.url, maxPixel: maxPixel)
        }.value
        let decodeSec = Date().timeIntervalSince(decStart)
        guard let image else { return nil }
        let bytes = first.isScreenCopy ? item.parts("d").reduce(0) { $0 + $1.size } : item.fileSize
        Self.logDetailedPhotoTiming(item, provider: providerLabel, screenCopy: first.isScreenCopy,
                                    total: Date().timeIntervalSince(opened), net: fetchSec, decrypt: 0,
                                    decode: decodeSec, bytes: bytes, cached: false)
        return LoadedPhoto(image: image, url: first.url, isScreenCopy: first.isScreenCopy)
    }

    private static func decodeForDisplay(url: URL, maxPixel: CGFloat) -> PlatformImage? {
        #if os(iOS)
        return downsampled(url, maxPixel: maxPixel)?.preparingForDisplay()
        #else
        return downsampled(url, maxPixel: maxPixel)
        #endif
    }

    private static func decodeForDisplay(data: Data, maxPixel: CGFloat) -> PlatformImage? {
        #if os(iOS)
        return downsampled(data, maxPixel: maxPixel)?.preparingForDisplay()
        #else
        return downsampled(data, maxPixel: maxPixel)
        #endif
    }

    static func logDetailedPhotoTiming(_ item: MediaItem, provider: String, screenCopy: Bool,
                                       total: TimeInterval, net: TimeInterval, decrypt: TimeInterval,
                                       decode: TimeInterval, bytes: Int64?, cached: Bool) {
        let kind = screenCopy ? "screen copy" : "sharp"
        if cached {
            appLog(String(format: "Photo timing: %@ [%@/%@]: total=%.2fs (cached, decode=%.0fms)",
                          item.filename, provider, kind, total, decode * 1000))
        } else {
            let size = bytes ?? item.fileSize
            let rate = Format.bytes(Int64(Double(size) / max(net, 0.01)))
            appLog(String(format: "Photo timing: %@ [%@/%@]: total=%.2fs (net=%.0fms, decrypt=%.0fms, decode=%.0fms, %@, %@/s)",
                          item.filename, provider, kind, total, net * 1000, decrypt * 1000, decode * 1000, Format.bytes(size), rate))
        }
    }

    func hasCachedScreenCopy(_ item: MediaItem) -> Bool {
        guard item.locked != true else { return false }
        return env.originalsCache.url(for: Self.originalKey(item, role: "d")) != nil
    }

    /// The original (or edit) of a cloud photo if it's already in the viewing cache, for making a screen copy without
    /// downloading anything.
    func cachedDisplayed(_ item: MediaItem) -> URL? {
        guard item.locked != true else { return nil }
        let role = item.hasEdit == true && !item.parts("e").isEmpty ? "e" : "o"
        return env.originalsCache.url(for: Self.originalKey(item, role: role))
    }

    /// Neighbouring cloud photos are fetched ahead only up to this size on Wi-Fi (ProRAW and the like cost too much data).
    static let photoPrefetchLimit: Int64 = 15 << 20
    /// Smaller cap when prefetching the single next photo over cellular (only when Low Data Mode is off).
    static let cellularPhotoPrefetchLimit: Int64 = 3 << 20

    /// The full original of a cloud photo is already on this device (opening it needs no download).
    func hasDisplayed(_ item: MediaItem) -> Bool {
        guard item.locked != true else { return false }
        let role = item.hasEdit == true && !item.parts("e").isEmpty ? "e" : "o"
        return env.originalsCache.url(for: Self.originalKey(item, role: role)) != nil
    }

    /// Fetches a neighbouring cloud photo ahead of the swipe. Wi-Fi fetches up to 15 MiB; when `allowCellular` is true
    /// (used only for the single next photo in the viewer, with Low Data Mode off), fetches its `d` screen copy or an
    /// original up to 3 MiB so swiping on 4G/5G feels instant without wasting data.
    func prefetchPhoto(_ item: MediaItem, allowCellular: Bool = false) async {
        let net = NetworkStatus.shared
        guard item.kind != .video, item.isViewableFromCloud, !DemoMode.isActive, !hasDisplayed(item) else { return }
        if net.isExpensive {
            guard allowCellular, !net.isLowDataMode else { return }
        }
        // The screen copy is what the swipe shows first, and small whatever the original's size.
        if item.hasScreenCopy { _ = try? await screenCopy(for: item, priority: 16); return }
        let limit = net.isExpensive ? Self.cellularPhotoPrefetchLimit : Self.photoPrefetchLimit
        guard item.fileSize <= limit else { return }
        _ = try? await displayed(for: item, priority: 16)
    }

    /// Log line for each cloud photo opened, so slow ones can be told apart: Telegram's speed (size ÷ time ≈ the
    /// usual ~1 MB/s), or the app (much longer than the size explains).
    static func logPhotoTiming(_ item: MediaItem, opened: Date, wasCached: Bool, screenCopy: Bool = false) {
        let took = Date().timeIntervalSince(opened)
        let bytes = screenCopy ? item.parts("d").reduce(0) { $0 + $1.size } : item.fileSize
        appLog(String(format: "Photo timing: %@: %@ after %.2f s (%@, %@)", item.filename, screenCopy ? "screen copy" : "sharp", took,
                      Format.bytes(bytes),
                      wasCached ? "already on this device" : String(format: "downloaded at %@/s", Format.bytes(Int64(Double(bytes) / max(took, 0.05))))))
    }

    /// Medium-size decode used while the full image loads (progressive: thumbnail → screen-size → full).
    static func downsampled(_ url: URL, maxPixel: CGFloat) -> PlatformImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else { return nil }
        return downsampled(src, maxPixel: maxPixel)
    }

    static func downsampled(_ data: Data, maxPixel: CGFloat) -> PlatformImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else { return nil }
        return downsampled(src, maxPixel: maxPixel)
    }

    private static func downsampled(_ src: CGImageSource, maxPixel: CGFloat) -> PlatformImage? {
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions as CFDictionary) else { return nil }
        return PlatformImage(cgImage: cg)
    }

    /// First frame of a bundled demo clip (cloud videos get their thumbnail from Telegram).
    private static func demoImage(_ url: URL) async -> PlatformImage? {
        if let photo = downsampled(url, maxPixel: 400) { return photo }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 400, height: 400)
        guard let cg = try? await generator.image(at: .zero).image else { return nil }
        return PlatformImage(cgImage: cg)
    }

    /// Copies a cached original to a temp file with its real name (for sharing / saving).
    func shareableCopy(of url: URL, filename: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(filename.sanitizedFilename)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    struct CacheUsage {
        let thumbnails: Int64
        let originals: Int64
        let telegram: Int64
        let staging: Int64
        var total: Int64 { thumbnails + originals + telegram + staging }
    }

    var cacheUsage: CacheUsage {
        CacheUsage(thumbnails: env.thumbnailCache.totalSize, originals: env.originalsCache.totalSize,
                   telegram: env.td.storageUsage(), staging: env.stagingUsage())
    }

    /// Evicts locked items from in-memory thumbnail cache and wipes ephemeral locked temp files on session lock.
    func evictLockedItems(ids: Set<String>) {
        for id in ids {
            memory.removeObject(forKey: id as NSString)
        }
        try? FileManager.default.removeItem(at: lockedTempDirectory)
    }

    func clearCaches() async {
        memory.removeAllObjects()
        env.thumbnailCache.clear()
        env.originalsCache.clear()
        try? FileManager.default.removeItem(at: lockedTempDirectory)
        await env.td.clearAllFiles()
        env.clearStagingIfIdle()
        env.reader.forgetCaches()
        CopiedFiles.clear()
        let left = cacheUsage
        appLog("Cleared caches: \(Format.bytes(left.total)) left (thumbnails \(Format.bytes(left.thumbnails)), viewed \(Format.bytes(left.originals)), Telegram \(Format.bytes(left.telegram)), staging \(Format.bytes(left.staging)))")
    }

    func trimMemory() { memory.removeAllObjects() }
}

/// Coalesces concurrent requests for the same key into one download.
actor InflightRegistry {
    private var tasks: [String: Task<URL, Swift.Error>] = [:]

    func run(_ key: String, _ body: @escaping @Sendable () async throws -> URL) async throws -> URL {
        if let existing = tasks[key] { return try await existing.value }
        let task = Task { try await body() }
        tasks[key] = task
        defer { tasks[key] = nil }
        return try await task.value
    }
}
