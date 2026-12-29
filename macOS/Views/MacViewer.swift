import SwiftUI
import AVKit
import Photos
import PhotosUI
import LelvoCore

/// Where a tile is on screen and what it shows, so the viewer can zoom out of it and back into it.
@MainActor
final class TileRegistry {
    static let shared = TileRegistry()
    /// Set by the grid: a tile's rect in window (SwiftUI global) coordinates, nil when it's off screen.
    var frameProvider: ((String) -> CGRect?)?

    func frame(for id: String) -> CGRect? { frameProvider?(id) }
    func image(for entry: GalleryEntry) -> PlatformImage? { ThumbnailPipeline.shared.cached(entry)?.image }
}

/// Decoded full-size images of the items around the one on screen, so ← → shows them instantly.
@MainActor
final class ViewerImageCache {
    static let shared = ViewerImageCache()
    private let cache = NSCache<NSString, PlatformImage>()
    private var loading = Set<String>()

    init() { cache.countLimit = 12 }

    func image(for id: String) -> PlatformImage? { cache.object(forKey: id as NSString) }
    func store(_ image: PlatformImage, for id: String) { cache.setObject(image, forKey: id as NSString) }

    /// Local photos and cloud photos whose original is already cached (never starts big downloads).
    func preload(_ entry: GalleryEntry, target: CGSize) {
        guard image(for: entry.id) == nil, !entry.isVideo, !entry.isLive, !loading.contains(entry.id) else { return }
        loading.insert(entry.id)
        Task {
            defer { loading.remove(entry.id) }
            let env = AppEnvironment.shared
            var img: PlatformImage?
            if let asset = entry.asset {
                img = await env.photos.image(for: asset, targetSize: target)
            } else if let item = entry.item, item.kind == .photo, item.isViewableFromCloud {
                // Not downloaded yet: fetch it ahead of the arrow key (Wi-Fi, not huge files).
                await env.media.prefetchPhoto(item)
                let role = item.hasEdit == true && !item.parts("e").isEmpty ? "e" : "o"
                let url = env.originalsCache.url(for: CloudMediaService.originalKey(item, role: role))
                    ?? env.originalsCache.url(for: CloudMediaService.originalKey(item, role: "d"))
                if let url {
                    img = await MacViewerPage.decode(url, maxPixel: max(target.width, target.height))
                }
            }
            if let img { store(img, for: entry.id) }
        }
    }
}

/// Full-window viewer: zooms out of the tile, ← → or a two-finger swipe between items, pinch / double-click
/// to zoom, Space to play, Esc to zoom back into the grid. Cloud videos stream from Telegram.
struct MacViewer: View {
    let entries: [GalleryEntry]
    @Binding var currentId: String?
    let onClose: () -> Void
    /// Right-click actions for the item on screen (same set as the grid, without Open).
    var menu: (GalleryEntry) -> [GridMenuItem] = { _ in [] }

    @State private var zoomed = false
    @State private var hoverEdge: HorizontalEdge?
    @State private var forward = true
    @State private var hero: Hero?
    @State private var expanded = false
    @State private var contentVisible = false
    @State private var closing = false
    @State private var swipeMonitor: Any?
    @State private var swipeAccumulated: CGFloat = 0
    @State private var swipeConsumed = false
    @State private var viewerWidth: CGFloat = 0
    @StateObject private var videos = ViewerVideoSessions()
    @State private var prefetcher = NeighbourPrefetcher()
    @State private var photoPrefetchTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    struct Hero {
        let image: PlatformImage
        let source: CGRect
        let aspect: CGFloat
    }

    private var index: Int? { currentId.flatMap { id in entries.firstIndex { $0.id == id } } }
    private var current: GalleryEntry? { index.map { entries[$0] } }

    var body: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size)
            ZStack {
                Color.black.opacity(expanded ? 1 : 0)
                if let current {
                    MacViewerPage(entry: current, isCurrent: true, zoomed: $zoomed, menu: { menu(current) })
                        .environmentObject(videos)
                        .id(current.id)
                        .transition(.asymmetric(
                            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                        .opacity(contentVisible ? 1 : 0)
                }
                if let hero, !contentVisible {
                    let target = expanded ? Self.fit(aspect: hero.aspect, in: bounds) : hero.source
                    Image(platformImage: hero.image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: target.width, height: target.height)
                        .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : 3, style: .continuous))
                        .position(x: target.midX, y: target.midY)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .onAppear { open(in: geo.frame(in: .global)) }
            .onChange(of: geo.size.width, initial: true) { _, w in viewerWidth = w }
        }
        .overlay(alignment: .leading) {
            if contentVisible, hoverEdge == .leading, let i = index, i > 0 { edgeButton("chevron.left") { step(-1) } }
        }
        .overlay(alignment: .trailing) {
            if contentVisible, hoverEdge == .trailing, let i = index, i < entries.count - 1 { edgeButton("chevron.right") { step(1) } }
        }
        // Tracked on the whole viewer, arrows included: the arrow stays while the pointer is on it.
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                let edge: HorizontalEdge? = p.x < 140 ? .leading : (p.x > viewerWidth - 140 ? .trailing : nil)
                if edge != hoverEdge { withAnimation(.easeOut(duration: 0.15)) { hoverEdge = edge } }
            case .ended:
                withAnimation(.easeOut(duration: 0.2)) { hoverEdge = nil }
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        // ⌥← / ⌥→ skip 10 s in a video, like QuickTime's J/L; plain arrows move between items.
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let delta = press.key == .leftArrow ? -1 : 1
            if press.modifiers.contains(.option), current?.isVideo == true {
                NotificationCenter.default.post(name: .macViewerSkip, object: currentId, userInfo: ["side": delta])
            } else {
                step(delta)
            }
            return .handled
        }
        .onKeyPress(.escape) { close(); return .handled }
        // ⌘C copies the photo itself (downloaded first when it's only in the cloud), to paste into any app.
        .onCopyCommand {
            if let current, !LockedFolderStore.shared.hidesFromTimeline(current) {
                Task { await MacActions.copy([current], toast: ToastCenter.shared) }
            }
            return []
        }
        .onKeyPress(.space) {
            if current?.isVideo == true {
                NotificationCenter.default.post(name: .macViewerTogglePlay, object: currentId)
            } else {
                close()
            }
            return .handled
        }
        .onReceive(NotificationCenter.default.publisher(for: .macViewerClose)) { _ in close() }
        .onChange(of: currentId) { _, _ in prefetchNeighbours() }
        .onAppear {
            focused = true
            installSwipeMonitor()
        }
        .onDisappear {
            prefetcher.cancel()
            photoPrefetchTask?.cancel()
            photoPrefetchTask = nil
            removeSwipeMonitor()
            videos.closeAll()
            VisibleVideoPreloader.shared.setViewerOpen(false)
        }
    }

    // MARK: - Open / close

    /// Hero zoom from the tile (like Photos), then the real page fades in underneath.
    private func open(in container: CGRect) {
        VisibleVideoPreloader.shared.setViewerOpen(true)
        // Start fetching a cloud video during the zoom animation instead of after it.
        if let entry = current, entry.isCloudOnly, let item = entry.item, item.kind == .video, item.isViewableFromCloud {
            let role = VideoPlayback.role(VideoPlayback.initialQuality(for: item), for: item)
            Task { await AppEnvironment.shared.reader.prefetch(item, role: role, bytes: role == "sp" ? VisibleVideoPreloader.bytes : 2 << 20) }
        }
        prefetchNeighbours()
        guard let entry = current, let source = TileRegistry.shared.frame(for: entry.id),
              let image = TileRegistry.shared.image(for: entry) else {
            withAnimation(.easeOut(duration: 0.2)) { expanded = true; contentVisible = true }
            return
        }
        heroOrigin = CGPoint(x: -container.minX, y: -container.minY)
        hero = Hero(image: image, source: source.offsetBy(dx: heroOrigin.x, dy: heroOrigin.y), aspect: Self.aspect(of: entry, image: image))
        withAnimation(.spring(duration: 0.36, bounce: 0.08)) {
            expanded = true
        } completion: {
            withAnimation(.easeOut(duration: 0.12)) { contentVisible = true }
        }
    }

    private func close() {
        guard !closing else { return }
        closing = true
        removeSwipeMonitor()
        guard let entry = current, !zoomed, let source = TileRegistry.shared.frame(for: entry.id),
              let image = TileRegistry.shared.image(for: entry) else {
            withAnimation(.easeIn(duration: 0.16)) { expanded = false; contentVisible = false } completion: { onClose() }
            return
        }
        // Zoom back into the tile of the item on screen (it may differ from the one that was opened).
        hero = Hero(image: ViewerImageCache.shared.image(for: entry.id) ?? image,
                    source: source.offsetBy(dx: heroOrigin.x, dy: heroOrigin.y),
                    aspect: Self.aspect(of: entry, image: image))
        contentVisible = false
        withAnimation(.spring(duration: 0.32, bounce: 0)) {
            expanded = false
        } completion: {
            onClose()
        }
    }

    /// The container origin in gallery coordinates, captured on open (tile frames are in gallery space).
    @State private var heroOrigin: CGPoint = .zero

    static func aspect(of entry: GalleryEntry, image: PlatformImage) -> CGFloat {
        let w = CGFloat(entry.asset?.pixelWidth ?? entry.item?.pixelWidth ?? 0)
        let h = CGFloat(entry.asset?.pixelHeight ?? entry.item?.pixelHeight ?? 0)
        if w > 0, h > 0 { return w / h }
        return image.size.height > 0 ? image.size.width / image.size.height : 1
    }

    static func fit(aspect: CGFloat, in bounds: CGRect) -> CGRect {
        guard aspect > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        var size = CGSize(width: bounds.width, height: bounds.width / aspect)
        if size.height > bounds.height { size = CGSize(width: bounds.height * aspect, height: bounds.height) }
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: - Navigation

    private func edgeButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
                .environment(\.colorScheme, .dark)
                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DS.Spacing.lg)
        .transition(.opacity)
    }

    private func step(_ delta: Int) {
        guard !zoomed, !closing, let i = index else { return }
        let j = i + delta
        guard entries.indices.contains(j) else { return }
        forward = delta > 0
        withAnimation(.spring(duration: 0.32, bounce: 0.05)) { currentId = entries[j].id }
    }

    /// Two-finger horizontal swipes on the trackpad (and Magic Mouse) move between items, like Photos.
    private func installSwipeMonitor() {
        guard swipeMonitor == nil else { return }
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard !zoomed, !closing, event.hasPreciseScrollingDeltas else { return event }
            if event.phase == .began { swipeAccumulated = 0; swipeConsumed = false }
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || swipeAccumulated != 0 else { return event }
            if event.phase == .changed || event.phase == .began {
                swipeAccumulated += event.scrollingDeltaX
                if !swipeConsumed && abs(swipeAccumulated) > 60 {
                    swipeConsumed = true
                    step(swipeAccumulated > 0 ? -1 : 1)
                }
            }
            if event.phase == .ended || event.phase == .cancelled { swipeAccumulated = 0 }
            return nil
        }
    }

    private func removeSwipeMonitor() {
        if let swipeMonitor { NSEvent.removeMonitor(swipeMonitor) }
        swipeMonitor = nil
    }

    /// Decodes the neighbours' full images, and fetches the start of adjacent cloud videos once the item on screen
    /// is ready (so neighbours never steal bandwidth from the photo or video the user just opened).
    private func prefetchNeighbours() {
        photoPrefetchTask?.cancel()
        photoPrefetchTask = nil
        guard let i = index else { prefetcher.cancel(); return }
        let screen = NSScreen.main.map { CGSize(width: $0.frame.width * $0.backingScaleFactor * 1.5, height: $0.frame.height * $0.backingScaleFactor * 1.5) }
            ?? CGSize(width: 4096, height: 4096)
        let cur = entries[i]
        let videos = self.videos
        var photoNeighbours: [GalleryEntry] = []
        var videoItems: [MediaItem] = []
        for j in [i + 1, i - 1, i + 2] where entries.indices.contains(j) {
            let e = entries[j]
            if e.isVideo {
                if let item = e.item, e.isCloudOnly, item.isViewableFromCloud { videoItems.append(item) }
            } else {
                photoNeighbours.append(e)
            }
        }
        if !photoNeighbours.isEmpty {
            photoPrefetchTask = Task { @MainActor in
                if cur.isCloudOnly {
                    let deadline = Date().addingTimeInterval(8)
                    while Date() < deadline {
                        if Task.isCancelled { return }
                        if cur.isVideo {
                            if videos.sessions[cur.id]?.player.currentItem?.hasPlentyBuffered == true { break }
                        } else if ViewerImageCache.shared.image(for: cur.id) != nil {
                            break
                        }
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
                for e in photoNeighbours {
                    if Task.isCancelled { return }
                    ViewerImageCache.shared.preload(e, target: screen)
                }
            }
        }
        prefetcher.schedule(videoItems) {
            guard cur.isCloudOnly else { return true }
            if cur.isVideo { return videos.sessions[cur.id]?.player.currentItem?.hasPlentyBuffered == true }
            return ViewerImageCache.shared.image(for: cur.id) != nil
        }
    }
}

extension Notification.Name {
    static let macViewerTogglePlay = Notification.Name("Lelvo.macViewerTogglePlay")
    /// ⌥← / ⌥→ on a video; `userInfo["side"]` is -1 or 1.
    static let macViewerSkip = Notification.Name("Lelvo.macViewerSkip")
    static let macViewerClose = Notification.Name("Lelvo.macViewerClose")
}

/// One item: zoomable photo, Live Photo or video, from Photos or from Telegram.
struct MacViewerPage: View {
    let entry: GalleryEntry
    let isCurrent: Bool
    @Binding var zoomed: Bool
    var menu: () -> [GridMenuItem] = { [] }

    enum Content {
        case loading(PlatformImage?)
        case image(PlatformImage)
        case live(PHLivePhoto, still: PlatformImage?)
        case video(AVPlayer)
        case unavailable(String, PlatformImage?)
    }

    @State private var content: Content
    /// A cloud video's player and quality (original or fast version).
    @State private var session: CloudVideoSession?
    @EnvironmentObject private var videos: ViewerVideoSessions
    @State private var poster: PlatformImage?
    /// A failed video is opened once more on its own; a second failure shows "Try again" instead of looping.
    @State private var reopenedAfterFailure = false
    @State private var failureWatch: VideoFailureWatch?
    @State private var videoReady = false
    @State private var liveControl = LiveControl()
    @State private var showSpinner = false

    init(entry: GalleryEntry, isCurrent: Bool, zoomed: Binding<Bool>, menu: @escaping () -> [GridMenuItem] = { [] }) {
        self.entry = entry
        self.isCurrent = isCurrent
        self.menu = menu
        _zoomed = zoomed
        // Start from the grid tile's image, so the page is never black while the full image loads.
        let tile = ThumbnailPipeline.shared.cached(entry)?.image
        _content = State(initialValue: .loading(tile))
        _poster = State(initialValue: tile)
    }

    var body: some View {
        ZStack {
            switch content {
            case .loading(let placeholder):
                if let placeholder { Image(platformImage: placeholder).resizable().scaledToFit() }
                if showSpinner {
                    ProgressView()
                        .controlSize(.small)
                        .colorScheme(.dark)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.45), in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(20)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            case .image(let image):
                ZoomableImage(image: image, entry: entry, zoomed: isCurrent ? $zoomed : .constant(false), menu: menu)
            case .live(let live, _):
                MacLivePhotoView(livePhoto: live, control: liveControl, menu: menu)
                    .overlay(alignment: .topLeading) { LiveBadge(control: liveControl).padding(16) }
            case .video(let player):
                MacPlayerView(player: player, menu: menu) { videoReady = true }
                    .overlay {
                        if !videoReady {
                            ZStack {
                                Color.black
                                if let poster { Image(platformImage: poster).resizable().scaledToFit() }
                                VideoLoadingRing(player: player)
                            }
                            .allowsHitTesting(false)
                        } else if !(session?.switching ?? false) {
                            // Mid-play stall: ring over the last frame, as on iPhone.
                            VideoLoadingRing(player: player, onlyWhileWaiting: true)
                        }
                    }
                    .overlay { if let session { VideoSwitchingOverlay(session: session) } }
                    .overlay(alignment: .topTrailing) {
                        if let session { VideoQualityMenu(session: session).padding(16) }
                    }
                    .onAppear { if isCurrent { player.play() } }
                    .onChange(of: session?.quality) { _, _ in
                        if let playing = player.currentItem { failureWatch = VideoFailureWatch(item: playing) { videoFailed($0) } }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
                        // "Loop videos" in Settings: start again instead of stopping on the last frame.
                        guard Prefs.loopVideos, isCurrent, let ended = note.object as? AVPlayerItem, ended === player.currentItem else { return }
                        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                            if finished { Task { @MainActor in player.play() } }
                        }
                    }
                    .onChange(of: isCurrent) { _, now in if now { player.play() } else { player.pause() } }
                    .onDisappear {
                        rememberPosition(player)
                        player.pause()
                        if session != nil { videos.close(entry.id) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .macViewerTogglePlay)) { note in
                        guard isCurrent else { return }
                        if player.timeControlStatus == .playing {
                            player.pause()
                        } else {
                            let d = player.currentItem?.duration.seconds ?? 0
                            if d.isFinite, d > 0, player.currentTime().seconds >= d - 0.15 {
                                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                                    if finished { Task { @MainActor in player.play() } }
                                }
                            } else {
                                player.play()
                            }
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .macViewerSkip)) { note in
                        guard isCurrent, let side = note.userInfo?["side"] as? Int, let item = player.currentItem else { return }
                        let target = VideoNavigation.skipTarget(current: player.currentTime().seconds, duration: item.duration.seconds,
                                                                by: Double(side) * VideoNavigation.skip)
                        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                    toleranceBefore: CMTime(seconds: 0.25, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.25, preferredTimescale: 600))
                    }
            case .unavailable(let reason, let placeholder):
                VStack(spacing: 16) {
                    if let placeholder { Image(platformImage: placeholder).resizable().scaledToFit().frame(maxHeight: 320).opacity(0.6) }
                    Label(reason, systemImage: "icloud.slash")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding()
                    Button("Try again") { reopenedAfterFailure = false; Task { await load() } }
                        .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Fallback for loading / unavailable; AppKit photo and video views supply their own menu(for:).
        .contextMenu {
            ForEach(Array(menu().enumerated()), id: \.offset) { _, item in
                if item.isSeparator {
                    Divider()
                } else {
                    Button {
                        item.action()
                    } label: {
                        if let symbol = item.symbol {
                            Label(item.title, systemImage: symbol)
                        } else {
                            Text(item.title)
                        }
                    }
                    .disabled(!item.enabled)
                }
            }
        }
        .task(id: entry.id) { await load() }
        .task(id: entry.id) {
            // Only slow loads get a spinner; fast ones would just flicker.
            try? await Task.sleep(nanoseconds: 450_000_000)
            withAnimation(.easeIn(duration: 0.2)) { showSpinner = true }
        }
    }

    /// A long video opens where it was left (`VideoNavigation`), as on iPhone.
    private func resume(_ player: AVPlayer) {
        guard let start = VideoNavigation.resumePosition(saved: PlaybackPositions.position(for: entry.id), duration: entry.duration ?? 0) else { return }
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600), toleranceAfter: .zero)
        appLog("Video resume: \(entry.item?.filename ?? "video") from \(Int(start)) s")
    }

    private func rememberPosition(_ player: AVPlayer) {
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds > 0 else { return }
        PlaybackPositions.record(seconds, duration: entry.duration ?? 0, for: entry.id)
    }

    private var spinner: some View {
        ProgressView().controlSize(.large).tint(.white)
            .padding(18)
            .background(.black.opacity(0.35), in: Circle())
    }

    /// Tries the other cloud version first when available, else opens once more, then offers "Try again" (iPhone does the same in `ViewerView`).
    private func videoFailed(_ error: NSError?) {
        guard case .video = content else { return }
        if !reopenedAfterFailure, let session, session.fallbackAfterFailure() {
            reopenedAfterFailure = true
            return
        }
        failureWatch = nil
        if session != nil { videos.close(entry.id); session = nil }
        if reopenedAfterFailure {
            content = .unavailable("This video can't play right now. Check your connection and try again.", poster)
            return
        }
        reopenedAfterFailure = true
        appLog("Video failed; opening it once more")
        content = .loading(poster)
        Task { await load() }
    }

    private func load() async {
        let env = AppEnvironment.shared
        let screen = await MainActor.run { () -> CGSize in
            let s = NSScreen.main ?? NSScreen.screens.first
            let scale = s?.backingScaleFactor ?? 2
            let size = s?.frame.size ?? CGSize(width: 1728, height: 1117)
            return CGSize(width: size.width * scale, height: size.height * scale)
        }
        let target = CGSize(width: screen.width * 1.5, height: screen.height * 1.5)
        if !entry.isVideo, !entry.isLive, let ready = ViewerImageCache.shared.image(for: entry.id) {
            content = .image(ready)
            return
        }

        if let asset = entry.asset {
            let preview = await env.photos.image(for: asset, targetSize: CGSize(width: 600, height: 600), mode: .fastFormat) ?? poster
            poster = preview
            content = .loading(preview)
            if asset.mediaType == .video {
                if let item = await Self.playerItem(for: asset) {
                    // Closed or moved on while Photos fetched it: don't make a player nothing will stop.
                    guard !Task.isCancelled else { return }
                    let player = AVPlayer(playerItem: item)
                    failureWatch = VideoFailureWatch(item: item) { videoFailed($0) }
                    resume(player)
                    content = .video(player)
                } else {
                    content = .unavailable("Couldn't load this video.", preview)
                }
            } else if asset.mediaSubtypes.contains(.photoLive), let live = await Self.livePhoto(for: asset, size: target) {
                content = .live(live, still: preview)
            } else if let image = await env.photos.image(for: asset, targetSize: target) {
                content = .image(image)
                ViewerImageCache.shared.store(image, for: entry.id)
            } else {
                content = .unavailable("Couldn't load this photo.", preview)
            }
            return
        }

        guard let item = entry.item else { return }
        #if DEBUG
        appLog("Viewer: \(item.filename) kind \(item.kind) \(item.pixelWidth)x\(item.pixelHeight)")
        #endif
        // Never show a black frame on swipe: check RAM, then disk thumbnail cache, then instant ThumbHash.
        var thumb = poster ?? env.media.cachedThumbnail(for: item)
        if thumb == nil {
            thumb = await Task.detached(priority: .userInitiated) { env.media.diskCachedThumbnail(for: item) }.value
        }
        let placeholder: PlatformImage?
        if let thumb {
            placeholder = thumb
        } else if let hash = entry.placeholderHash {
            if let cached = ThumbHashImages.shared.cached(hash) {
                placeholder = cached
            } else {
                placeholder = await ThumbHashImages.shared.image(for: hash)
            }
        } else {
            placeholder = nil
        }
        poster = placeholder
        content = .loading(placeholder)
        if thumb == nil {
            Task {
                if let fetched = try? await env.media.thumbnail(for: item), !Task.isCancelled {
                    poster = fetched
                    if case .loading = content { content = .loading(fetched) }
                }
            }
        }
        guard item.isViewableFromCloud else {
            content = .unavailable("This item isn't fully in \(StorageWords.current.yourLibrary) yet.", thumb)
            return
        }
        do {
            switch item.kind {
            case .video:
                // Stream byte ranges straight from Telegram; play the edit when there is one, like Photos, or the
                // fast version on a slow or metered connection (Settings → Video quality).
                let s = videos.open(entry.id, item: item, reader: env.reader)
                session = s
                if let playing = s.player.currentItem { failureWatch = VideoFailureWatch(item: playing) { videoFailed($0) } }
                resume(s.player)
                content = .video(s.player)
            case .livePhoto:
                // The screen copy shows at once; the Live Photo itself needs the original still and its video.
                if item.hasScreenCopy, let first = try? await env.media.shownFirst(for: item, priority: 32), first.isScreenCopy,
                   let image = await Self.decode(first.url, maxPixel: max(target.width, target.height)) {
                    ViewerImageCache.shared.store(image, for: entry.id)
                    content = .image(image)
                }
                let url = try await env.media.displayed(for: item, priority: 32)
                if let image = await Self.decode(url, maxPixel: max(target.width, target.height)) {
                    ViewerImageCache.shared.store(image, for: entry.id)
                    content = .image(image)
                }
                if let video = try? await env.media.original(for: item, role: .pairedVideo, priority: 32),
                   let live = await Self.livePhoto(urls: [url, video]) {
                    zoomed = false
                    content = .live(live, still: nil)
                }
                if case .loading = content {
                    content = .unavailable("This file format can't be previewed. Use Export to open it in another app.", thumb)
                }
            case .photo:
                if let loaded = try await env.media.loadPhotoForViewer(item, maxPixel: max(target.width, target.height), priority: 32) {
                    content = .image(loaded.image)
                    if !loaded.isScreenCopy, let url = loaded.url { env.engine.healScreenCopyIfNeeded(for: item, source: url) }
                    // Showing the screen copy: the original follows in the background, so zooming in on a Mac stays sharp.
                    if loaded.isScreenCopy {
                        ViewerImageCache.shared.store(loaded.image, for: entry.id)
                        let url = try await env.media.displayed(for: item)
                        guard !Task.isCancelled, let full = await Self.decode(url, maxPixel: max(target.width, target.height)) else { return }
                        content = .image(full)
                        ViewerImageCache.shared.store(full, for: entry.id)
                    } else {
                        ViewerImageCache.shared.store(loaded.image, for: entry.id)
                    }
                } else {
                    content = .unavailable("This file format can't be previewed. Use Export to open it in another app.", thumb)
                }
            }
        } catch {
            content = .unavailable(error.localizedDescription, thumb)
        }
    }

    static func decode(_ url: URL, maxPixel: CGFloat) async -> PlatformImage? {
        await Task.detached(priority: .userInitiated) { CloudMediaService.downsampled(url, maxPixel: maxPixel) }.value
    }

    static func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        let resumeLock = NSLock()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                var resumed = false
                let id = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { cont.resume(returning: item) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }

    static func livePhoto(for asset: PHAsset, size: CGSize) async -> PHLivePhoto? {
        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        let resumeLock = NSLock()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                var resumed = false
                let id = PHImageManager.default().requestLivePhoto(for: asset, targetSize: size, contentMode: .aspectFit, options: options) { live, info in
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let terminal = info?[PHImageCancelledKey] != nil || info?[PHImageErrorKey] != nil
                    if degraded && !terminal { return }
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { cont.resume(returning: live) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }

    static func livePhoto(urls: [URL]) async -> PHLivePhoto? {
        let requestBox = PhotoRequestBox<PHLivePhotoRequestID> { PHLivePhoto.cancelRequest(withRequestID: $0) }
        let resumeLock = NSLock()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                var resumed = false
                let id = PHLivePhoto.request(withResourceFileURLs: urls, placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit) { live, info in
                    let degraded = (info[PHLivePhotoInfoIsDegradedKey] as? Bool) ?? false
                    let failed = info[PHLivePhotoInfoErrorKey] != nil || info[PHLivePhotoInfoCancelledKey] != nil
                    if degraded && !failed { return }
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { cont.resume(returning: failed ? nil : live) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }
}

// MARK: - Zoomable image

/// NSScrollView magnification: trackpad pinch, ⌘-scroll, double-click to zoom in at the pointer and back.
struct ZoomableImage: NSViewRepresentable {
    let image: NSImage
    /// What a drag out of the photo carries (the original, or the edit when there is one).
    let entry: GalleryEntry
    @Binding var zoomed: Bool
    var menu: () -> [GridMenuItem] = { [] }

    func makeCoordinator() -> Coordinator { Coordinator(zoomed: $zoomed) }

    func makeNSView(context: Context) -> ZoomScrollView {
        let scroll = ZoomScrollView()
        scroll.allowsMagnification = true
        scroll.minMagnification = 1
        scroll.maxMagnification = 8
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        // SwiftUI already lays the page out below the toolbar; AppKit's own inset would push the photo down again.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.contentView = CenteringClipView()
        scroll.contentView.drawsBackground = false
        let imageView = DraggableImageView()
        imageView.entry = entry
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.setAccessibilityLabel("Photo")
        imageView.menuBuilder = menu
        scroll.documentView = imageView
        let doubleClick = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleClicked(_:)))
        doubleClick.numberOfClicksRequired = 2
        scroll.addGestureRecognizer(doubleClick)
        scroll.onMagnify = { [weak coordinator = context.coordinator] m in coordinator?.update(m) }
        return scroll
    }

    func updateNSView(_ scroll: ZoomScrollView, context: Context) {
        if let iv = scroll.documentView as? NSImageView, iv.image !== image { iv.image = image }
        let drag = scroll.documentView as? DraggableImageView
        drag?.entry = entry
        drag?.menuBuilder = menu
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ZoomScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Coordinator: NSObject {
        let zoomed: Binding<Bool>
        init(zoomed: Binding<Bool>) { self.zoomed = zoomed }

        func update(_ magnification: CGFloat) {
            let isZoomed = magnification > 1.01
            if zoomed.wrappedValue != isZoomed { zoomed.wrappedValue = isZoomed }
        }

        @objc func doubleClicked(_ g: NSClickGestureRecognizer) {
            guard let scroll = g.view as? NSScrollView, let doc = scroll.documentView else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.allowsImplicitAnimation = true
                if scroll.magnification > 1.01 {
                    scroll.animator().magnification = 1
                } else {
                    scroll.animator().setMagnification(2.5, centeredAt: g.location(in: doc))
                }
            }
            update(scroll.magnification > 1.01 ? 1 : 2.5)
        }
    }
}

/// Keeps the document the size of the visible area at 1×, and hands horizontal swipes to the pager when not zoomed.
/// The viewer's photo: drag it into Finder, Mail, Messages, ChatGPT or a browser, like a photo in Preview.
final class DraggableImageView: NSImageView {
    var entry: GalleryEntry?
    /// Right-click menu from the gallery (Share, Download, Delete…).
    var menuBuilder: (() -> [GridMenuItem])?
    private var downEvent: NSEvent?
    private var dragging = false

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let items = menuBuilder?(), !items.isEmpty else { return super.menu(for: event) }
        return items.makeNSMenu()
    }

    override func mouseDown(with event: NSEvent) {
        downEvent = event
        dragging = false
        if let entry { PhotoDragSource.shared.pressed([entry]) }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let down = downEvent, let entry, let image else { return super.mouseDragged(with: event) }
        let dx = event.locationInWindow.x - down.locationInWindow.x, dy = event.locationInWindow.y - down.locationInWindow.y
        guard dx * dx + dy * dy > 16 else { return }
        dragging = true
        // The drag image is a small copy of the photo under the pointer, like dragging out of Preview.
        let size = Self.dragSize(for: image.size)
        let point = convert(down.locationInWindow, from: nil)
        let frame = NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        PhotoDragSource.shared.beginDrag([entry], from: self, event: down, image: image, frame: frame)
    }

    override func mouseUp(with event: NSEvent) {
        if !dragging { PhotoDragSource.shared.released() }
        downEvent = nil
        super.mouseUp(with: event)
    }

    private static func dragSize(for size: NSSize) -> NSSize {
        let side: CGFloat = 160
        guard size.width > 0, size.height > 0 else { return NSSize(width: side, height: side) }
        let scale = side / max(size.width, size.height)
        return NSSize(width: size.width * scale, height: size.height * scale)
    }
}

final class ZoomScrollView: NSScrollView {
    var onMagnify: (CGFloat) -> Void = { _ in }

    override var magnification: CGFloat {
        didSet { onMagnify(magnification) }
    }

    override func layout() {
        super.layout()
        if let doc = documentView, doc.frame.size != contentSize, magnification <= 1.01 {
            doc.setFrameSize(contentSize)
        }
    }

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        onMagnify(magnification)
    }

    override func endGesture(with event: NSEvent) {
        super.endGesture(with: event)
        onMagnify(magnification)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let factor = 1 + event.scrollingDeltaY * 0.01
            setMagnification(min(maxMagnification, max(minMagnification, magnification * factor)),
                             centeredAt: documentView?.convert(event.locationInWindow, from: nil) ?? .zero)
            onMagnify(magnification)
        } else if magnification <= 1.01 {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// Centres the image while it's smaller than the visible area.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width { rect.origin.x = (doc.frame.width - rect.width) / 2 }
        if rect.height > doc.frame.height { rect.origin.y = (doc.frame.height - rect.height) / 2 }
        return rect
    }
}

// MARK: - Video

/// AVPlayerView with the floating QuickTime controls: scrubbing, AirPlay, speed.
struct MacPlayerView: NSViewRepresentable {
    let player: AVPlayer
    var menu: () -> [GridMenuItem] = { [] }
    var onReadyForDisplay: () -> Void = {}

    final class Coordinator {
        var observation: NSKeyValueObservation?
    }

    /// Right-click must land on this subclass; AVPlayerView's own menu would otherwise win.
    final class MenuPlayerView: AVPlayerView {
        var menuBuilder: (() -> [GridMenuItem])?
        override func menu(for event: NSEvent) -> NSMenu? {
            guard let items = menuBuilder?(), !items.isEmpty else { return super.menu(for: event) }
            return items.makeNSMenu()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MenuPlayerView {
        let view = MenuPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = false
        view.showsFullScreenToggleButton = true
        view.allowsMagnification = true
        view.updatesNowPlayingInfoCenter = true
        view.menuBuilder = menu
        let ready = onReadyForDisplay
        context.coordinator.observation = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { v, _ in
            if v.isReadyForDisplay { DispatchQueue.main.async { ready() } }
        }
        return view
    }

    func updateNSView(_ view: MenuPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        view.menuBuilder = menu
    }

    /// AVPlayerView reports the video's pixel size as its intrinsic size; always take exactly the page instead.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MenuPlayerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ view: MenuPlayerView, coordinator: Coordinator) {
        coordinator.observation = nil
        view.player?.pause()
    }
}

// MARK: - Live Photo

/// Lets the SwiftUI LIVE badge start and stop playback of the AppKit view.
final class LiveControl {
    weak var view: PHLivePhotoView?
    func play() { view?.startPlayback(with: .full) }
    func stop() { view?.stopPlayback() }
}

struct MacLivePhotoView: NSViewRepresentable {
    let livePhoto: PHLivePhoto
    let control: LiveControl
    var menu: () -> [GridMenuItem] = { [] }

    /// PHLivePhotoView reports the photo's pixel size as its intrinsic size; a plain container fills the page instead.
    final class Container: NSView {
        let live = MenuLivePhotoView()
        var menuBuilder: (() -> [GridMenuItem])? {
            get { live.menuBuilder }
            set { live.menuBuilder = newValue }
        }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
        override func menu(for event: NSEvent) -> NSMenu? {
            live.menu(for: event) ?? super.menu(for: event)
        }
    }

    final class MenuLivePhotoView: PHLivePhotoView {
        var menuBuilder: (() -> [GridMenuItem])?
        override func menu(for event: NSEvent) -> NSMenu? {
            guard let items = menuBuilder?(), !items.isEmpty else { return super.menu(for: event) }
            return items.makeNSMenu()
        }
    }

    func makeNSView(context: Context) -> Container {
        let container = Container()
        container.live.livePhoto = livePhoto
        container.live.contentMode = .aspectFit
        container.live.frame = container.bounds
        container.live.autoresizingMask = [.width, .height]
        container.live.setAccessibilityLabel("Live Photo. Point at LIVE to play.")
        container.menuBuilder = menu
        container.addSubview(container.live)
        control.view = container.live
        return container
    }

    func updateNSView(_ container: Container, context: Context) {
        if container.live.livePhoto !== livePhoto { container.live.livePhoto = livePhoto }
        container.menuBuilder = menu
        control.view = container.live
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Container, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// Apple Photos on the Mac plays a Live Photo while the pointer is over its LIVE badge.
struct LiveBadge: View {
    let control: LiveControl
    @State private var hovering = false

    var body: some View {
        Label("LIVE", systemImage: "livephoto")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(hovering ? 0.6 : 0.4), in: Capsule())
            .contentShape(Capsule())
            .onHover { inside in
                hovering = inside
                if inside { control.play() } else { control.stop() }
            }
            .onTapGesture { control.play() }
            .help("Point here to play the Live Photo")
    }
}
