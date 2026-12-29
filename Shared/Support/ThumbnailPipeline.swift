import Foundation
import Photos
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import LelvoCore

/// Grid thumbnails the way Photos does it: an in-memory cache so tiles that scroll back in show instantly,
/// loading ahead of the scroll (Photos' own caching manager for local photos, Telegram thumbnails for cloud
/// items), and nothing decoded on the main thread.
final class ThumbnailPipeline: @unchecked Sendable {
    static let shared = ThumbnailPipeline()

    /// Best image so far per entry, with its pixel size.
    private final class Box {
        let image: PlatformImage
        let pixels: Int
        init(image: PlatformImage, pixels: Int) { self.image = image; self.pixels = pixels }
    }

    private let memory = NSCache<NSString, Box>()
    /// The same manager the grid requests go through, so caching ahead actually serves those requests.
    private var caching: PHCachingImageManager { AppEnvironment.shared.photos.gridImages }
    private let lock = NSLock()
    private var prefetching: [String: Task<Void, Never>] = [:]
    /// While the grid flings (`ScrollLoadPolicy`), new loads wait here and start the moment it slows down.
    private var deferring = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var lastScrollSample: Double = 0
    private var watchdog: Task<Void, Never>?
    /// Item IDs that already have a persisted ThumbHash, avoiding a per-tile SQLite read while scrolling.
    private var knownThumbHashIds: Set<String>?
    /// Bumped on `clearMemory()` so an in-flight SQLite load can't repopulate stale IDs after a library switch.
    private var thumbHashGen: UInt64 = 0

    private init() {
        #if os(macOS)
        memory.countLimit = 3000
        memory.totalCostLimit = 400 * 1024 * 1024
        #else
        // Scale in-memory thumbnail cache to device RAM so 3–4 GB iPhones stay well clear of Jetsam limits
        // while keeping scrolled-back screens warm (disk LRU + PhotoKit refill evicted tiles in a few ms).
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if ramGB <= 4.5 {
            memory.countLimit = 600
            memory.totalCostLimit = 24 * 1024 * 1024
        } else if ramGB <= 6.5 {
            memory.countLimit = 1000
            memory.totalCostLimit = 40 * 1024 * 1024
        } else {
            memory.countLimit = 1600
            memory.totalCostLimit = 64 * 1024 * 1024
        }
        #endif
    }

    /// Holds back (or releases) loads that have not started yet. Safe from any thread; loads already running finish.
    #if DEBUG
    /// `-noFlingDeferral`: the scroll benchmark's "before" run, with new loads never held back.
    private static let flingDeferralOff = ProcessInfo.processInfo.arguments.contains("-noFlingDeferral")
    #endif

    func setDeferring(_ on: Bool) {
        #if DEBUG
        if Self.flingDeferralOff { return }
        #endif
        lock.lock()
        deferring = on
        let release = on ? [] : Array(waiters.values)
        let oldWatchdog: Task<Void, Never>?
        if !on {
            waiters.removeAll()
            oldWatchdog = watchdog
            watchdog = nil
        } else {
            oldWatchdog = nil
        }
        if on, watchdog == nil {
            // Safety net: whatever scrolled the list (a finger, the scrubber, code), loads are released shortly after the
            // scroll events stop, so a missed "scroll ended" callback can never leave tiles blank.
            watchdog = Task.detached { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard let self else { return }
                    let state = self.deferralState()
                    if !state.deferring { return }
                    if state.idle { self.setDeferring(false); return }
                }
            }
        }
        lock.unlock()
        oldWatchdog?.cancel()
        release.forEach { $0.resume() }
    }

    /// Read under the lock in plain code: the lock can't be taken inside an async closure.
    private func deferralState() -> (deferring: Bool, idle: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (deferring, CACurrentMediaTime() - lastScrollSample > 0.2)
    }

    /// Every scroll event says the list is still moving, which keeps a deferral alive.
    func noteScroll(at time: Double) {
        lock.lock()
        lastScrollSample = time
        lock.unlock()
    }

    var isDeferring: Bool {
        lock.lock()
        defer { lock.unlock() }
        return deferring
    }

    /// Returns at once unless a fling is in progress; then waits for the release (or cancellation).
    private func waitWhileDeferring() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                lock.lock()
                if deferring && !Task.isCancelled {
                    waiters[id] = cont
                    lock.unlock()
                } else {
                    lock.unlock()
                    cont.resume()
                }
            }
        } onCancel: {
            lock.lock()
            let cont = waiters.removeValue(forKey: id)
            lock.unlock()
            cont?.resume()
        }
    }

    /// Grid sizes in 64-pixel steps: zooming doesn't reload every frame, and 4-column tiles never decode oversized
    /// 384 px bitmaps when ~280 px is needed (~35–50% less decoded RAM per tile).
    static func bucket(_ pixels: CGFloat) -> Int { max(64, ((Int(pixels.rounded(.up)) + 63) / 64) * 64) }

    /// The cached image, if any (any size: a smaller one is shown until the sharp one arrives).
    func cached(_ entry: GalleryEntry) -> (image: PlatformImage, pixels: Int)? {
        memory.object(forKey: entry.id as NSString).map { ($0.image, $0.pixels) }
    }

    private func store(_ image: PlatformImage, pixels: Int, for id: String, shared: Bool = false) {
        if let existing = memory.object(forKey: id as NSString), existing.pixels > pixels { return }
        // Shared images (demo data) are counted once, not per tile.
        let cost = shared ? 1 : Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        memory.setObject(Box(image: image, pixels: pixels), forKey: id as NSString, cost: cost)
    }

    /// Low-res first, then sharp (each delivered on the main actor). Ends when the sharp image is in.
    func images(for entry: GalleryEntry, pixels: Int) -> AsyncStream<PlatformImage> {
        AsyncStream { cont in
            if let box = memory.object(forKey: entry.id as NSString), box.pixels >= pixels {
                cont.yield(box.image)
                cont.finish()
                return
            }
            let env = AppEnvironment.shared
            let task = Task.detached(priority: .userInitiated) { [self] in
                if let asset = entry.asset {
                    // Local photos render immediately even during a fast fling using Photos' local-only fast table,
                    // then upgrade to the full sharp thumbnail once the scroll slows down.
                    if isDeferring {
                        if let fast = await env.photos.fastLocalThumbnail(for: asset, pixels: CGFloat(pixels)), !Task.isCancelled {
                            let img = await Self.decoded(fast)
                            store(img, pixels: pixels / 4, for: entry.id)
                            cont.yield(img)
                        }
                        await waitWhileDeferring()
                        if Task.isCancelled { cont.finish(); return }
                    }
                    for await raw in env.photos.thumbnails(for: asset, pixels: CGFloat(pixels)) {
                        if Task.isCancelled { break }
                        let img = await Self.decoded(raw)
                        // The first delivery is Photos' quick low-res version; only the sharp one counts as full size.
                        let shortSide = min(img.size.width, img.size.height) * img.scale
                        store(img, pixels: shortSide >= CGFloat(pixels) * 0.6 ? pixels : pixels / 4, for: entry.id)
                        cont.yield(img)
                    }
                } else if let item = entry.item {
                    // Already cached in memory or on local disk: decode and show right away even during fast scroll.
                    if let cached = env.media.diskCachedThumbnail(for: item), !Task.isCancelled {
                        let img = await Self.decoded(cached)
                        store(img, pixels: Int.max, for: entry.id)
                        cont.yield(img)
                        Self.recordThumbHashIfNeeded(img, for: item.id)
                    } else {
                        // Draw a 0 ms local ThumbHash placeholder while waiting for disk/network or during a fling.
                        if let hash = env.store.thumbHash(itemId: item.id),
                           let placeholder = Self.decodeThumbHash(hash), !Task.isCancelled {
                            cont.yield(placeholder)
                        }
                        await waitWhileDeferring()
                        if Task.isCancelled { cont.finish(); return }
                        if let raw = try? await env.media.thumbnail(for: item), !Task.isCancelled {
                            let img = await Self.decoded(raw)
                            // Cloud thumbnails come from Telegram at ~320 px; that is the sharpest there is.
                            store(img, pixels: Int.max, for: entry.id)
                            cont.yield(img)
                            Self.recordThumbHashIfNeeded(img, for: item.id)
                        }
                    }
                }
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Decodes the bitmap here, in the background, so showing it on screen costs the main thread nothing.
    private static func decoded(_ image: PlatformImage) async -> PlatformImage {
        #if os(iOS)
        return await image.byPreparingForDisplay() ?? image
        #else
        // Force bitmap decompression off the main thread on macOS (NSImage is lazy and would otherwise decode
        // JPEG/PNG bytes synchronously on the main thread inside `cgImage(forProposedRect:)` while scrolling).
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return image }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return image }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: bitmapInfo) else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let ready = ctx.makeImage() else { return image }
        return NSImage(cgImage: ready, size: image.size)
        #endif
    }

    // MARK: - Local ThumbHash placeholders

    /// Computes and persists a ~25-byte local ThumbHash once per cloud item (off-main-thread, zero format change).
    private static func recordThumbHashIfNeeded(_ image: PlatformImage, for itemId: String) {
        let pipeline = ThumbnailPipeline.shared
        let (alreadyKnown, needsSeed, gen): (Bool, Bool, UInt64) = pipeline.lock.withLock {
            if let known = pipeline.knownThumbHashIds {
                return (known.contains(itemId), false, pipeline.thumbHashGen)
            }
            return (false, true, pipeline.thumbHashGen)
        }
        if alreadyKnown { return }
        let store = AppEnvironment.shared.store
        Task.detached(priority: .background) {
            if needsSeed {
                // Load IDs outside `pipeline.lock` so main-thread scrolling never waits on SQLite.
                let loaded = store.thumbHashIds()
                let known: Bool = pipeline.lock.withLock {
                    guard pipeline.thumbHashGen == gen else { return loaded.contains(itemId) }
                    if pipeline.knownThumbHashIds == nil {
                        pipeline.knownThumbHashIds = loaded
                    } else {
                        pipeline.knownThumbHashIds?.formUnion(loaded)
                    }
                    return pipeline.knownThumbHashIds?.contains(itemId) == true
                }
                if known { return }
            }
            guard let hash = Self.encodeThumbHash(image) else { return }
            store.setThumbHash(hash, for: itemId)
            pipeline.lock.withLock {
                if pipeline.thumbHashGen == gen {
                    _ = pipeline.knownThumbHashIds?.insert(itemId)
                }
            }
        }
    }

    /// Shrinks `image` to ≤ 32 px on its long side (RGBA, non-premultiplied) and encodes a ~25-byte ThumbHash.
    private static func encodeThumbHash(_ image: PlatformImage) -> Data? {
        #if os(iOS)
        guard let cg = image.cgImage else { return nil }
        #else
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        #endif
        let srcW = cg.width, srcH = cg.height
        guard srcW > 0, srcH > 0 else { return nil }
        let maxSide = 32.0
        let scale = min(1.0, maxSide / Double(max(srcW, srcH)))
        let w = max(1, Int((Double(srcW) * scale).rounded()))
        let h = max(1, Int((Double(srcH) * scale).rounded()))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        // Render premultiplied first (CGContext requirement), then un-premultiply if any pixel is translucent.
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let a = Int(rgba[i + 3])
            if a > 0 && a < 255 {
                rgba[i] = UInt8(min(255, Int(rgba[i]) * 255 / a))
                rgba[i + 1] = UInt8(min(255, Int(rgba[i + 1]) * 255 / a))
                rgba[i + 2] = UInt8(min(255, Int(rgba[i + 2]) * 255 / a))
            }
        }
        guard let bytes = ThumbHash.encode(width: w, height: h, rgba: rgba) else { return nil }
        return Data(bytes)
    }

    /// Decodes a ~25-byte ThumbHash into a tiny 32 px blurred placeholder image (< 0.1 ms).
    private static func decodeThumbHash(_ data: Data) -> PlatformImage? {
        guard let decoded = ThumbHash.decode([UInt8](data)) else { return nil }
        let w = decoded.width, h = decoded.height
        var rgba = decoded.rgba
        // Premultiply alpha for CoreGraphics.
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let a = Int(rgba[i + 3])
            if a < 255 {
                rgba[i] = UInt8((Int(rgba[i]) * a) / 255)
                rgba[i + 1] = UInt8((Int(rgba[i + 1]) * a) / 255)
                rgba[i + 2] = UInt8((Int(rgba[i + 2]) * a) / 255)
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                               space: colorSpace, bitmapInfo: bitmapInfo, provider: provider,
                               decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        #if os(iOS)
        return UIImage(cgImage: cg)
        #else
        return NSImage(cgImage: cg, size: NSSize(width: w, height: h))
        #endif
    }

    // MARK: - Loading ahead

    /// Starts loading thumbnails for items about to scroll into view.
    func prefetch(_ entries: [GalleryEntry], pixels: Int) {
        let assets = entries.compactMap(\.asset)
        if !assets.isEmpty {
            caching.startCachingImages(for: assets, targetSize: CGSize(width: pixels, height: pixels), contentMode: .aspectFill, options: Self.cachingOptions)
        }
        let env = AppEnvironment.shared
        for entry in entries where entry.asset == nil {
            guard let item = entry.item, memory.object(forKey: entry.id as NSString) == nil, env.media.cachedThumbnail(for: item) == nil else { continue }
            lock.lock()
            let running = prefetching[entry.id] != nil
            if !running {
                prefetching[entry.id] = Task.detached(priority: .utility) { [self] in
                    await waitWhileDeferring()
                    if Task.isCancelled { return }
                    if let raw = try? await env.media.thumbnail(for: item, urgent: false), !Task.isCancelled {
                        let img = await Self.decoded(raw)
                        store(img, pixels: Int.max, for: entry.id)
                    }
                    _ = lock.withLock { prefetching.removeValue(forKey: entry.id) }
                }
            }
            lock.unlock()
        }
    }

    /// Items that scrolled far away again: stop loading them.
    func cancelPrefetch(_ entries: [GalleryEntry], pixels: Int) {
        let assets = entries.compactMap(\.asset)
        if !assets.isEmpty {
            caching.stopCachingImages(for: assets, targetSize: CGSize(width: pixels, height: pixels), contentMode: .aspectFill, options: Self.cachingOptions)
        }
        // Collect under the lock, then cancel outside it: `waitWhileDeferring`'s cancellation handler takes `lock`
        // synchronously on the calling thread, so cancelling under `lock` deadlocks the main thread during fast scrolls.
        var toCancel: [Task<Void, Never>] = []
        lock.lock()
        for entry in entries {
            if let task = prefetching.removeValue(forKey: entry.id) { toCancel.append(task) }
        }
        lock.unlock()
        toCancel.forEach { $0.cancel() }
    }

    #if DEBUG
    /// Benchmarks: in-memory thumbnails for the demo library (no Photos or Telegram involved).
    func seedDemoThumbnails(ids: [String]) {
        let palette: [PlatformImage] = (0..<48).map { i in Self.demoImage(i) }
        for (i, id) in ids.enumerated() { store(palette[i % palette.count], pixels: Int.max, for: id, shared: true) }
    }

    private static func demoImage(_ i: Int) -> PlatformImage {
        let size = CGSize(width: 384, height: 384)
        let hue = CGFloat(i) / 48
        #if os(iOS)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors = [UIColor(hue: hue, saturation: 0.7, brightness: 0.9, alpha: 1).cgColor,
                          UIColor(hue: hue + 0.1, saturation: 0.8, brightness: 0.4, alpha: 1).cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil)!
            ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
        #else
        return NSImage(size: size, flipped: false) { rect in
            NSColor(hue: hue, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
            rect.fill()
            return true
        }
        #endif
    }
    #endif

    func evict(ids: Set<String>) {
        for id in ids {
            memory.removeObject(forKey: id as NSString)
        }
    }

    func clearMemory() {
        memory.removeAllObjects()
        ThumbHashImages.shared.clearMemory()
        lock.withLock {
            knownThumbHashIds = nil
            thumbHashGen &+= 1
        }
        caching.stopCachingImagesForAllAssets()
    }

    private static let cachingOptions: PHImageRequestOptions = {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = true
        return o
    }()
}

/// Turns scroll offsets into points per second and feeds `ScrollLoadPolicy`. Main thread only; no allocation per call.
struct ScrollSpeedMeter {
    private var policy = ScrollLoadPolicy()
    private var lastOffset: Double?
    private var lastTime: Double = 0
    private(set) var speed: Double = 0

    /// Call on every scroll event. Pushes the decision to the pipeline only when it changes.
    mutating func sample(offset: Double, time: Double) {
        defer { lastOffset = offset; lastTime = time }
        ThumbnailPipeline.shared.noteScroll(at: time)
        guard let last = lastOffset, time - lastTime > 0.001 else { return }
        // Smooth a little so one big frame delta does not trip the threshold.
        speed = speed * 0.5 + abs(offset - last) / (time - lastTime) * 0.5
        apply()
    }

    /// The scroll stopped (no more events): speed is zero, release everything held back.
    mutating func stop() {
        speed = 0
        lastOffset = nil
        apply()
    }

    private mutating func apply() {
        policy.update(speedPointsPerSecond: speed)
        // Compared with the pipeline itself, not the last answer: its watchdog may have released the loads already.
        if policy.isDeferring != ThumbnailPipeline.shared.isDeferring { ThumbnailPipeline.shared.setDeferring(policy.isDeferring) }
    }
}
