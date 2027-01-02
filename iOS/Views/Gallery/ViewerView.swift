import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import AVKit
import Photos
import PhotosUI
import MapKit
import LelvoCore

/// Keeps the last few screen-sized decoded photos in RAM so fast swiping across local or cloud photos lands in 0 ms
/// instead of re-decoding HEICs from PhotoKit or disk on every swipe. Automatically evicted on memory warning.
@MainActor
private final class IOSViewerImageCache {
    static let shared = IOSViewerImageCache()
    private let cache = NSCache<NSString, UIImage>()
    private var loading = Set<String>()

    init() {
        let ramGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if ramGB <= 4.5 {
            cache.countLimit = 4
            cache.totalCostLimit = 32 * 1024 * 1024
        } else if ramGB <= 6.5 {
            cache.countLimit = 6
            cache.totalCostLimit = 48 * 1024 * 1024
        } else {
            cache.countLimit = 8
            cache.totalCostLimit = 64 * 1024 * 1024
        }
    }

    func image(for id: String) -> UIImage? { cache.object(forKey: id as NSString) }

    func store(_ image: UIImage, for id: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: id as NSString, cost: cost)
    }

    func preload(_ entry: GalleryEntry, target: CGSize, allowCellular: Bool = false) {
        guard image(for: entry.id) == nil, !entry.isVideo, !loading.contains(entry.id) else { return }
        loading.insert(entry.id)
        Task {
            defer { loading.remove(entry.id) }
            let env = AppEnvironment.shared
            var img: UIImage?
            if let asset = entry.asset {
                if let raw = await env.photos.image(for: asset, targetSize: target) {
                    img = await raw.byPreparingForDisplay() ?? raw
                }
            } else if let item = entry.item, (item.kind == .photo || item.kind == .livePhoto), item.isViewableFromCloud {
                await env.media.prefetchPhoto(item, allowCellular: allowCellular)
                let role = item.hasEdit == true && !item.parts("e").isEmpty ? "e" : "o"
                let url = env.originalsCache.url(for: CloudMediaService.originalKey(item, role: role))
                    ?? env.originalsCache.url(for: CloudMediaService.originalKey(item, role: "d"))
                if let url {
                    img = await ViewerPage.decode(url, maxPixel: max(target.width, target.height))
                }
            }
            if let img { store(img, for: entry.id) }
        }
    }
}

struct ViewerView: View {
    let entries: [GalleryEntry]
    /// Reports the item on screen, so the grid can follow and the close animation returns to it.
    var onPageChange: (String) -> Void = { _ in }
    @State private var currentId: String?
    @State private var chromeHidden = false
    /// True while an interactive swipe-down dismiss is in flight: hides top bar, filmstrip and video controls immediately
    /// (like Apple Photos / Google Photos) so only the photo itself floats back into the grid.
    @State private var dismissing = false
    @State private var zoomed = false
    @State private var showInfo = false
    /// Favorites changed here, shown at once: Photos and the index report the change a moment later.
    @State private var favoriteOverrides: [String: Bool] = [:]
    /// Entries saved to Photos or deleted from device/cloud during this viewer session (since `entries` is a snapshot).
    @State private var savedIds: Set<String> = []
    @State private var savedAssetIds: [String: String] = [:]
    @State private var deletedDeviceIds: Set<String> = []
    @State private var deletedCloudIds: Set<String> = []
    @State private var share: ShareItems?
    @State private var showCreateShareLink = false
    @State private var message: GalleryAlert?
    @State private var busy = false
    @State private var confirmDelete = false
    /// Saving or sharing can download the whole original, which can take minutes: what shows on screen, and the task
    /// so it can be cancelled.
    @State private var transfer: Transfer?
    @State private var transferTask: Task<Void, Never>?
    @StateObject private var videos = ViewerVideoSessions()
    @State private var prefetcher = NeighbourPrefetcher()
    @State private var photoPrefetchTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    /// Set when presented from UIKit (the grid); SwiftUI presentations use `dismiss`.
    var onClose: (() -> Void)?
    /// Reports zoom state to the overlay host so swipe-down dismiss stays disabled while zoomed in.
    var onZoomChange: (Bool) -> Void = { _ in }
    /// True when the overlay host draws the dimming backdrop behind the photo during interactive swipe-down.
    var transparentBackground = false

    init(entries: [GalleryEntry], startId: String, onPageChange: @escaping (String) -> Void = { _ in },
         onZoomChange: @escaping (Bool) -> Void = { _ in }, transparentBackground: Bool = false, onClose: (() -> Void)? = nil) {
        self.entries = entries
        self.onPageChange = onPageChange
        self.onZoomChange = onZoomChange
        self.transparentBackground = transparentBackground
        self.onClose = onClose
        _currentId = State(initialValue: startId)
    }

    private var current: GalleryEntry? { entries.first { $0.id == currentId } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(entries) { entry in
                        ViewerPage(entry: entry, isCurrent: entry.id == currentId, chromeHidden: chromeHidden || dismissing, zoomed: $zoomed,
                                   onToggleChrome: { withAnimation(Motion.tap) { chromeHidden.toggle() } })
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(entry.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentId)
            .scrollIndicators(.hidden)
            .scrollDisabled(zoomed)
            .background((transparentBackground ? Color.clear : Color.black).ignoresSafeArea())
            .ignoresSafeArea()
            .onChange(of: zoomed) { _, now in onZoomChange(now) }
            .onAppear {
                if let currentId { proxy.scrollTo(currentId) }
                prefetchNeighbours(of: currentId)
            }
            .onChange(of: currentId) { _, id in
                zoomed = false
                prefetchNeighbours(of: id)
                if let id { onPageChange(id) }
            }
        }
        .environmentObject(videos)
        .onReceive(NotificationCenter.default.publisher(for: .viewerWillClose)) { note in
            withAnimation(.easeOut(duration: 0.12)) { dismissing = true }
            videos.beginClose(note.object as? String ?? "close")
        }
        .onReceive(NotificationCenter.default.publisher(for: .viewerCloseCancelled)) { _ in
            withAnimation(.easeOut(duration: 0.18)) { dismissing = false }
            videos.cancelClose()
        }
        .onAppear {
            VisibleVideoPreloader.shared.setViewerOpen(true)
        }
        .onDisappear {
            prefetcher.cancel()
            photoPrefetchTask?.cancel()
            photoPrefetchTask = nil
            transferTask?.cancel()
            transferTask = nil
            videos.closeAll()
            VisibleVideoPreloader.shared.setViewerOpen(false)
        }
        .overlay(alignment: .top) { if !chromeHidden && !dismissing { topBar.transition(.opacity) } }
        .overlay(alignment: .bottom) { if !chromeHidden && !dismissing { bottomBar.transition(.opacity) } }
        .overlay { if busy { ProgressView().tint(.white).scaleEffect(1.4) } }
        // Under the top bar, where it covers neither the picture's centre nor the video controls.
        .overlay(alignment: .top) { if let transfer { transferBanner(transfer).padding(.top, 58).transition(.opacity) } }
        .statusBarHidden(chromeHidden)
        .background(CloseObserver(onSwipeUp: {
            if !zoomed && !showInfo { showInfo = true }
        }))
        .sheet(isPresented: $showInfo) {
            if let current {
                InfoSheet(entry: current, badgeOverride: effectiveBadge(for: current))
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $showCreateShareLink) {
            if let current {
                CreateShareLinkSheet(
                    entries: [current],
                    defaultTitle: current.item?.filename ?? "Shared photo"
                )
            }
        }
        .onChange(of: share?.id) { _, _ in
            guard let item = share else { return }
            share = nil
            NativeSharePresenter.present(item)
        }
        .alert(item: $message) { a in Alert(title: Text(a.title), message: Text(a.message)) }
    }

    private var topBar: some View {
        let locked = isLockedEntry(current)
        let cloudDeleted = current.map { deletedCloudIds.contains($0.id) } ?? false
        let alreadySaved = current.map { savedIds.contains($0.id) } ?? false
        return CenteredBarLayout(spacing: 10) {
            Button {
                NotificationCenter.default.post(name: .viewerWillClose, object: "close button")
                close()
            } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(.white.opacity(0.14), in: Circle())
            }
            .accessibilityLabel("Close")

            Group {
                if let current {
                    let badge = effectiveBadge(for: current)
                    VStack(spacing: 1) {
                        Text(Format.date(current.date, style: .medium, time: .none))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        HStack(spacing: 4) {
                            Text(Format.date(current.date, style: .none, time: .short))
                                .lineLimit(1)
                            Image(systemName: badge.symbol).foregroundStyle(badge.tint)
                                .accessibilityLabel(badge.label)
                        }
                        .font(.caption)
                    }
                    .foregroundStyle(.white)
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }
            }

            HStack(spacing: 10) {
                if let currentId, let session = videos.sessions[currentId] {
                    VideoQualityMenu(session: session)
                }
                if !locked, let current {
                    Menu {
                        Button("Info", systemImage: "info.circle") { showInfo = true }
                        if !current.isVideo {
                            Button("Share without location & info", systemImage: "location.slash") {
                                transferTask = Task { await shareCurrent(stripLocation: true) }
                            }
                        }
                        if PlusStore.offered && PlusReleaseFlags.encryptedSharing,
                           StorageCapabilities.forKind(AppEnvironment.shared.library.location?.kind ?? .telegram).supportsPublicShareLinks
                            || GoogleSignIn.isSignedIn {
                            Button("Create Encrypted Link", systemImage: "link.badge.plus") {
                                showCreateShareLink = true
                            }
                        }
                        Button("Copy", systemImage: "doc.on.clipboard") {
                            transferTask = Task { await copyCurrent() }
                        }
                        if current.isCloudOnly, !alreadySaved, current.item?.isViewableFromCloud == true {
                            Divider()
                            Button("Save to Photos", systemImage: "square.and.arrow.down") {
                                transferTask = Task { await saveCurrent() }
                            }
                        }
                        if let id = current.asset?.localIdentifier,
                           cloudDeleted || [.phoneOnly, .failed, .waiting].contains(current.badge) {
                            Divider()
                            Button("Back Up Now", systemImage: "icloud.and.arrow.up") { backUp(id) }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .opacity(transfer != nil ? 0.35 : 1)
                    .disabled(transfer != nil)
                    .accessibilityLabel("More")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.88), .black.opacity(0.72), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
    }

    private func isLockedEntry(_ entry: GalleryEntry?) -> Bool {
        guard let entry else { return false }
        return entry.item?.locked == true || LockedFolderStore.shared.hidesFromTimeline(entry)
    }

    private func effectiveBadge(for entry: GalleryEntry) -> BackupBadge {
        let hasDevice = (entry.asset != nil || savedIds.contains(entry.id)) && !deletedDeviceIds.contains(entry.id)
        if deletedCloudIds.contains(entry.id) { return .phoneOnly }
        guard let item = entry.item else { return .phoneOnly }
        if item.status == .backedUp {
            if item.sizeClass == .uploadOnly { return .viewNeedsV2 }
            return hasDevice ? .backedUp : .cloudOnly
        }
        return entry.badge
    }

    private var bottomBar: some View {
        let locked = isLockedEntry(current)
        let deviceDeleted = current.map { deletedDeviceIds.contains($0.id) } ?? false
        let cloudDeleted = current.map { deletedCloudIds.contains($0.id) } ?? false
        let alreadySaved = current.map { savedIds.contains($0.id) } ?? false
        let hasDeviceCopy = ((current?.asset != nil) || alreadySaved) && !deviceDeleted
        let hasCloudCopy = AppModel.shared.onboardingComplete && !cloudDeleted && current?.item?.status == .backedUp
        let canDelete = hasDeviceCopy || hasCloudCopy
        return VStack(spacing: 10) {
            if entries.count > 1 {
                ViewerFilmstrip(entries: entries, currentId: $currentId)
            }
            HStack {
                if !locked {
                    Button { transferTask = Task { await shareCurrent() } } label: {
                        Group {
                            if transfer != nil {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    }
                    .disabled(transfer != nil)
                    .accessibilityLabel(transfer != nil ? "Preparing to share" : "Share")
                    Spacer()
                }
                if !locked, let current {
                    let favorite = isFavorite(current)
                    let favoriteDisabled = current.asset == nil && (cloudDeleted || current.item?.status != .backedUp)
                    Button { toggleFavorite(current) } label: {
                        Image(systemName: favorite ? "heart.fill" : "heart")
                            .foregroundStyle(favorite ? Color.red : .white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .opacity(favoriteDisabled ? 0.35 : 1)
                    .accessibilityLabel(favorite ? "Remove from Favorites" : "Add to Favorites")
                    .disabled(favoriteDisabled)
                    Spacer()
                }
                Button { showInfo = true } label: {
                    Image(systemName: "info.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Info")
                if !locked {
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Image(systemName: "trash")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .opacity(canDelete && !busy ? 1 : 0.35)
                    .accessibilityLabel("Delete")
                    .disabled(!canDelete || busy)
                    .confirmationDialog(deleteDialogTitle(hasDevice: hasDeviceCopy, hasCloud: hasCloudCopy),
                                        isPresented: $confirmDelete, titleVisibility: .visible) {
                        if hasDeviceCopy {
                            Button(hasCloudCopy ? "Remove from iPhone Only (Keep in Cloud)" : "Remove from This iPhone", role: .destructive) {
                                Task { await deleteCurrentFromDevice(keepCloud: hasCloudCopy) }
                            }
                        }
                        if hasCloudCopy {
                            Button(hasDeviceCopy ? "Delete from Cloud Only (Keep on iPhone)" : "Delete from Cloud (30-Day Trash)", role: .destructive) {
                                Task { await deleteCurrentFromCloud(keepDevice: hasDeviceCopy) }
                            }
                        }
                        if hasDeviceCopy && hasCloudCopy {
                            Button("Delete from iPhone & Cloud", role: .destructive) {
                                Task { await deleteCurrentEverywhere() }
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(deleteDialogMessage(hasDevice: hasDeviceCopy, hasCloud: hasCloudCopy))
                    }
                }
            }
            .font(.title3)
            .foregroundStyle(.white)
            .padding(.horizontal, 28)
            .padding(.bottom, 6)
        }
        .padding(.top, 12)
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.84), .black.opacity(0.94)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
    }

    private func isFavorite(_ entry: GalleryEntry) -> Bool {
        favoriteOverrides[entry.id] ?? GalleryActions.allFavorite([entry])
    }

    /// Like the heart in Photos: on this iPhone it changes in Photos, in the cloud library on every device.
    private func toggleFavorite(_ entry: GalleryEntry) {
        let favorite = !isFavorite(entry)
        favoriteOverrides[entry.id] = favorite
        Haptics.selection()
        Task {
            do {
                try await Task.detached { try await GalleryActions.setFavorite([entry], favorite) }.value
            } catch {
                favoriteOverrides[entry.id] = !favorite
                Haptics.error()
                ToastCenter.shared.show(.failure, "Couldn't update favorite", detail: error.localizedDescription)
            }
        }
    }

    /// Fetches the first few MB of adjacent cloud videos so swiping to them starts playback instantly.
    private func close() {
        debugLog("Viewer close")
        if let onClose { onClose() } else { dismiss() }
    }

    /// Fetches the start of adjacent cloud videos and pre-decodes adjacent photos into RAM so swiping lands in 0 ms
    /// without stealing bandwidth from the item currently on screen.
    private func prefetchNeighbours(of id: String?) {
        photoPrefetchTask?.cancel()
        photoPrefetchTask = nil
        guard let id, let i = entries.firstIndex(where: { $0.id == id }) else { prefetcher.cancel(); return }
        let cur = entries[i]
        debugLog("Viewer page: \(i)/\(entries.count) kind=\(cur.isVideo ? "video" : "photo") cloudOnly=\(cur.isCloudOnly) sizeKB=\((cur.item?.fileSize ?? 0) >> 10) hasSP=\(cur.item?.hasStreamingCopy == true) hasD=\(cur.item?.hasScreenCopy == true) net=\(NetworkStatus.shared.isExpensive ? "cellular" : "wifi")")
        let screen = UIScreen.main.bounds.size
        let scale = max(UIScreen.main.scale, 2)
        let target = CGSize(width: screen.width * scale, height: screen.height * scale)
        // Wait for the current cloud photo or video to finish loading before preloading neighbour photos so 100% of
        // network bandwidth goes to what the user tapped first (instead of 3 parallel neighbour downloads competing).
        let photoNeighbours: [(entry: GalleryEntry, allowCellular: Bool)] = [i + 1, i - 1, i + 2]
            .filter { entries.indices.contains($0) && !entries[$0].isVideo }
            .map { (entries[$0], $0 == i + 1) }
        let videos = self.videos
        if !photoNeighbours.isEmpty {
            photoPrefetchTask = Task { @MainActor in
                if cur.isCloudOnly {
                    let deadline = Date().addingTimeInterval(8)
                    while Date() < deadline {
                        if Task.isCancelled { return }
                        if cur.isVideo {
                            if videos.sessions[cur.id]?.player.currentItem?.hasPlentyBuffered == true { break }
                        } else if IOSViewerImageCache.shared.image(for: cur.id) != nil {
                            break
                        }
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
                for (entry, allowCellular) in photoNeighbours {
                    if Task.isCancelled { return }
                    IOSViewerImageCache.shared.preload(entry, target: target, allowCellular: allowCellular)
                }
            }
        }
        // Cloud videos (their start): the next one first, once the active item is ready.
        let items = [i + 1, i - 1].filter(entries.indices.contains).compactMap { j -> MediaItem? in
            guard let item = entries[j].item, entries[j].isCloudOnly, item.kind == .video, item.isViewableFromCloud else { return nil }
            return item
        }
        prefetcher.schedule(items) {
            guard cur.isCloudOnly else { return true }
            if cur.isVideo { return videos.sessions[cur.id]?.player.currentItem?.hasPlentyBuffered == true }
            return IOSViewerImageCache.shared.image(for: cur.id) != nil
        }
    }

    private func backUp(_ localIdentifier: String) {
        if !AppModel.shared.onboardingComplete {
            // ViewerView is presented modally over RootView, so dismiss it before RootView opens the storage chooser sheet.
            close()
            Task { try? await Task.sleep(for: .milliseconds(350)); AppModel.shared.openStorageChooser() }
            return
        }
        Task {
            _ = await Task.detached { AppEnvironment.shared.engine.enqueue(localIdentifiers: [localIdentifier]) }.value
            Haptics.success()
            ContinuedBackup.start()
            message = GalleryAlert(title: "Backing up", message: "This item is queued; progress is on the Backup tab.")
        }
    }

    private enum LocationStripError: LocalizedError {
        case unsupportedVideo
        case failed

        var errorDescription: String? {
            switch self {
            case .unsupportedVideo:
                return "Location can't be removed from videos yet."
            case .failed:
                return "Couldn't remove location metadata from this photo. Free up a little space and try again."
            }
        }
    }

    private func shareCurrent(original: Bool = false, stripLocation: Bool = false) async {
        guard let current else { return }
        Haptics.selection()
        if stripLocation && current.isVideo {
            message = GalleryAlert(title: "Can't share without location", message: LocationStripError.unsupportedVideo.localizedDescription)
            return
        }
        let started = Transfer(verb: stripLocation ? "Removing location" : "Preparing to share", total: current.isCloudOnly ? current.item?.fileSize ?? 0 : 0)
        transfer = started
        defer { finish(started) }
        do {
            var url = try await GalleryActions.shareableFile(for: current, original: original) { p in report(p, to: started) }
            try Task.checkCancellation()
            var safeShareDir: URL?
            if stripLocation {
                let sourceURL = url
                url = try await Task.detached(priority: .userInitiated) {
                    defer { try? FileManager.default.removeItem(at: sourceURL.deletingLastPathComponent()) }
                    let dir = try HandOffFiles.makeSafeShareDirectory()
                    let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension
                    let base = sourceURL.deletingPathExtension().lastPathComponent
                    let dest = dir.appendingPathComponent("\(base)-safe.\(ext)")
                    do {
                        try SafeShareService.stripMetadata(from: sourceURL, to: dest)
                        return dest
                    } catch {
                        try? FileManager.default.removeItem(at: dir)
                        throw error
                    }
                }.value
                safeShareDir = url.deletingLastPathComponent()
            }
            try Task.checkCancellation()
            share = ShareItems(urls: [url], cleanup: safeShareDir.map { dir in
                { try? FileManager.default.removeItem(at: dir) }
            })
        } catch is CancellationError {
            // The user cancelled.
        } catch {
            if Task.isCancelled { return }
            message = GalleryAlert(title: "Can't share", message: error.localizedDescription)
        }
    }

    private nonisolated func report(_ progress: Double, to started: Transfer) {
        Task { @MainActor in if transfer?.id == started.id { transfer?.progress = progress } }
    }

    /// After a cancel, a new save can already be under way by the time the old one winds down.
    private func finish(_ started: Transfer) {
        guard transfer?.id == started.id else { return }
        transfer = nil
        transferTask = nil
    }

    /// Copy, like Photos: the photo goes on the clipboard to paste into Messages, Mail or ChatGPT. A cloud item
    /// downloads first. iOS shows its own "pasted from Lelvo" banner, so success is a tap of haptics only.
    private func copyCurrent() async {
        guard let current else { return }
        guard HandOffFiles.hasRoom() else {
            message = GalleryAlert(title: "Not enough space to copy", message: "Free up some space on this iPhone, then try again.")
            return
        }
        let started = Transfer(verb: "Preparing to copy", total: current.isCloudOnly ? current.item?.fileSize ?? 0 : 0)
        transfer = started
        defer { finish(started) }
        do {
            let url = try await GalleryActions.shareableFile(for: current) { p in report(p, to: started) }
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                throw CancellationError()
            }
            try await Self.putOnClipboard(url)
            Haptics.success()
        } catch is CancellationError {
            // The user cancelled.
        } catch {
            if Task.isCancelled { return }
            Haptics.error()
            message = GalleryAlert(title: "Couldn't copy", message: error.localizedDescription)
        }
    }

    /// A photo goes on the clipboard as the picture itself (its own bytes, plus a JPEG for HEIC), like Photos: it
    /// pastes anywhere and stays in clipboard history after Lelvo quits, and the temporary file goes at once. A video
    /// or a very big file goes as a file kept in Lelvo's Copied folder (capped, see `CopiedFiles`).
    private nonisolated static func putOnClipboard(_ url: URL) async throws {
        let pictures = ClipboardImage.representations(of: url)
        if !pictures.isEmpty {
            var item: [String: Any] = [:]
            for picture in pictures { item[picture.type.identifier] = picture.data }
            let copy = item
            await MainActor.run { UIPasteboard.general.setItems([copy]) }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return
        }
        guard let kept = CopiedFiles.keep([url]).first else { throw CocoaError(.fileReadUnknown) }
        let made = await MainActor.run { () -> Bool in
            guard let provider = NSItemProvider(contentsOf: kept) else { return false }
            UIPasteboard.general.setItemProviders([provider], localOnly: false, expirationDate: nil)
            return true
        }
        guard made else { throw CocoaError(.fileReadUnknown) }
    }

    private func saveCurrent() async {
        guard let entry = current, let item = entry.item else { return }
        let entryId = entry.id
        let started = Transfer(verb: "Saving original", total: item.fileSize)
        transfer = started
        defer { finish(started) }
        do {
            let newId = try await GalleryActions.saveToPhotos(item) { p in report(p, to: started) }
            savedIds.insert(entryId)
            deletedDeviceIds.remove(entryId)
            if let newId {
                savedAssetIds[entryId] = newId
                onPageChange(newId)
            }
            Haptics.success()
            message = GalleryAlert(title: "Saved", message: "Saved to your photo library.")
        } catch is CancellationError {
            // The user cancelled.
        } catch {
            if Task.isCancelled { return }
            Haptics.error()
            message = GalleryAlert(title: "Couldn't save", message: error.localizedDescription)
        }
    }


    private func deleteDialogTitle(hasDevice: Bool, hasCloud: Bool) -> String {
        switch (hasDevice, hasCloud) {
        case (true, true): return "Delete Photo or Video?"
        case (true, false): return "Remove from This iPhone?"
        case (false, true): return "Delete from Your Backup?"
        case (false, false): return "Delete?"
        }
    }

    private func deleteDialogMessage(hasDevice: Bool, hasCloud: Bool) -> String {
        switch (hasDevice, hasCloud) {
        case (true, true):
            return "Choose whether to remove it from Apple Photos on this iPhone, from \(StorageWords.current.yourLibrary) (kept in Recently Deleted for 30 days), or both."
        case (true, false):
            return "It isn't backed up yet. Removing it moves it to Recently Deleted in Apple Photos for 30 days."
        case (false, true):
            return "It moves to Recently Deleted in Lelvo and is removed from \(StorageWords.current.yourLibrary) after 30 days."
        case (false, false):
            return ""
        }
    }

    private func deleteCurrentFromDevice(keepCloud: Bool) async {
        guard let entry = current, let localId = entry.asset?.localIdentifier ?? savedAssetIds[entry.id] else { return }
        let entryId = entry.id
        busy = true
        defer { busy = false }
        do {
            try await AppEnvironment.shared.photos.deleteAssets([localId])
            deletedDeviceIds.insert(entryId)
            savedIds.remove(entryId)
            savedAssetIds.removeValue(forKey: entryId)
            Haptics.success()
            if !keepCloud { close() }
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            // Cancelled in iOS's own confirmation: nothing happened.
        } catch {
            Haptics.error()
            message = GalleryAlert(title: "Couldn't remove", message: "Photos couldn't delete it. Try again from the Photos app.")
        }
    }

    private func deleteCurrentFromCloud(keepDevice: Bool) async {
        guard let entry = current, let item = entry.item else { return }
        let entryId = entry.id
        busy = true
        defer { busy = false }
        do {
            try await GalleryActions.deleteFromCloud([item])
            deletedCloudIds.insert(entryId)
            Haptics.success()
            if !keepDevice { close() }
        } catch {
            Haptics.error()
            message = GalleryAlert(title: "Couldn't delete", message: error.localizedDescription)
        }
    }

    private func deleteCurrentEverywhere() async {
        guard let entry = current else { return }
        let entryId = entry.id
        busy = true
        defer { busy = false }
        do {
            if let localId = entry.asset?.localIdentifier ?? savedAssetIds[entryId], !deletedDeviceIds.contains(entryId) {
                try await AppEnvironment.shared.photos.deleteAssets([localId])
                // Record immediately so a subsequent cloud failure never leaves the UI offering "Keep on iPhone".
                deletedDeviceIds.insert(entryId)
                savedIds.remove(entryId)
                savedAssetIds.removeValue(forKey: entryId)
            }
            if let item = entry.item, item.status == .backedUp, !deletedCloudIds.contains(entryId) {
                try await GalleryActions.deleteFromCloud([item])
                deletedCloudIds.insert(entryId)
            }
            Haptics.success()
            close()
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            // Cancelled in iOS's own confirmation: nothing happened.
        } catch {
            Haptics.error()
            message = GalleryAlert(title: "Couldn't delete", message: error.localizedDescription)
        }
    }

    /// The original downloads from Telegram (it can be large): a slim bar showing how far it is, with a way to stop it.
    /// Until the first progress arrives it spins, so the tap is answered at once.
    private func transferBanner(_ transfer: Transfer) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                if transfer.progress == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle").font(.subheadline.weight(.semibold))
                }
                Text(transfer.progress.map { "\(transfer.verb) \(Int($0 * 100))%" } ?? transfer.verb)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                if let progress = transfer.progress, transfer.total > 0 {
                    Text("\(Format.bytes(Int64(Double(transfer.total) * progress))) / \(Format.bytes(transfer.total))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button {
                    appLog("Viewer: cancelled \(transfer.verb) at \(Int((transfer.progress ?? 0) * 100))%")
                    transferTask?.cancel()
                    self.transfer = nil
                    transferTask = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.hierarchical)
                }
                .accessibilityLabel("Cancel")
            }
            if let progress = transfer.progress { ProgressView(value: progress).tint(.white) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 16)
    }

    private struct Transfer {
        let id = UUID()
        let verb: String
        let total: Int64
        var progress: Double?
    }
}

/// Loads and shows one item: zoomable photo, Live Photo or video, from the phone or from Telegram.
struct ViewerPage: View {
    let entry: GalleryEntry
    let isCurrent: Bool
    let chromeHidden: Bool
    @Binding var zoomed: Bool
    var onToggleChrome: () -> Void = {}

    enum Content {
        case loading(UIImage?)
        case image(UIImage)
        case live(PHLivePhoto)
        case video(AVPlayer)
        case unavailable(String, UIImage?)
    }

    @State private var content: Content = .loading(nil)
    /// The photo is shown at screen resolution; zooming in loads more detail once (see `loadFullDetail`).
    @State private var fullDetailLoaded = false
    @State private var loadingFullDetail = false
    /// A cloud video's player and quality (original or fast version).
    @State private var session: CloudVideoSession?
    @EnvironmentObject private var videos: ViewerVideoSessions
    /// Shown over a video until its first frame is on screen (instead of a black page).
    @State private var poster: UIImage?
    @State private var videoReady = false
    @State private var trace: VideoTrace?
    /// A failed video is opened once more on its own; a second failure shows "Try again" instead of looping.
    @State private var reopenedAfterFailure = false
    /// The side last double-tapped to skip (-1 back, 1 forward), shown for a moment.
    @State private var skipShown: (side: Int, id: UUID)?
    /// Delayed 350 ms so fast/cached photos never flash an indicator (Apple Photos pattern).
    @State private var showLoadingIndicator = false
    /// Tracks an in-flight local video load so swiping back and forth cancels any earlier load instead of leaking a second AVPlayer.
    @State private var localVideoTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            switch content {
            case .loading(let placeholder):
                ZStack {
                    Color.clear
                    if let placeholder { Image(uiImage: placeholder).resizable().scaledToFit() }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggleChrome)
                .overlay(alignment: .bottomTrailing) {
                    if showLoadingIndicator {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(.trailing, 16)
                            .padding(.bottom, 108)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }
                }
                .task(id: entry.id) {
                    showLoadingIndicator = false
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    if case .loading = content {
                        withAnimation(.easeIn(duration: 0.2)) { showLoadingIndicator = true }
                    }
                }
            case .image(let image):
                ZoomableImageView(image: image, entry: entry, zoomed: $zoomed, onSingleTap: onToggleChrome)
            case .live(let live):
                LivePhotoView(livePhoto: live, chromeHidden: chromeHidden)
                    .onTapGesture(perform: onToggleChrome)
            case .video(let player):
                PlayerView(player: player, zoomed: $zoomed, onReadyForDisplay: { videoReady = true; trace?.firstFrame() },
                           onSkip: { side in showSkip(side) }, onSingleTap: onToggleChrome)
                    .overlay {
                        if !videoReady {
                            ZStack {
                                Color.black
                                if let poster { Image(uiImage: poster).resizable().scaledToFit() }
                                VideoLoadingRing(player: player)
                            }
                            .allowsHitTesting(false)
                        } else if !(session?.switching ?? false) {
                            // Mid-play stall: ring over the last frame (no black cover).
                            VideoLoadingRing(player: player, onlyWhileWaiting: true)
                        }
                    }
                    .overlay { if let session { VideoSwitchingOverlay(session: session) } }
                    .overlay { if let skipShown { SkipFeedback(side: skipShown.side).id(skipShown.id).allowsHitTesting(false) } }
                    .overlay(alignment: .bottom) {
                        // Keep VideoControls mounted when chrome hides so PlaybackState holds the screen awake and
                        // keeps playback speed and the extracted frame strip intact across show/hide taps.
                        VideoControls(player: player)
                            .padding(.bottom, 154)
                            .opacity(chromeHidden ? 0 : 1)
                            .allowsHitTesting(!chromeHidden)
                            .animation(.easeOut(duration: 0.2), value: chromeHidden)
                    }
                    .onChange(of: session?.quality) { _, q in
                        // A new item after a quality switch: trace it like the first.
                        if let q, let item = player.currentItem, let name = entry.item?.filename {
                            trace = VideoTrace(item: item, name: name, source: q == .original ? "cloud original" : "cloud fast version")
                            trace?.onFailure = { videoFailed($0) }
                        }
                    }
                    .onAppear { if isCurrent, !videos.closing { player.play() } }
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { note in
                        // "Loop videos" in Settings: start again instead of stopping on the last frame.
                        guard Prefs.loopVideos, isCurrent, let ended = note.object as? AVPlayerItem, ended === player.currentItem else { return }
                        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                            if finished { Task { @MainActor in player.play() } }
                        }
                    }
                    .onChange(of: isCurrent) { _, now in if now, !videos.closing { player.play() } else { player.pause() } }
                    .onDisappear {
                        rememberPosition(player)
                        player.pause()
                        if session != nil { videos.close(entry.id) }
                        if entry.asset != nil {
                            // Scrolled away: let the player go, like Photos. Every phone video opened in one visit kept
                            // its player and decoders until the viewer closed. `.task` loads it again on the way back.
                            trace = nil
                            videoReady = false
                            content = .loading(poster)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .viewerWillClose)) { _ in
                        rememberPosition(player)
                        player.pause()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .viewerCloseCancelled)) { _ in if isCurrent { player.play() } }
                    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
                        // Pause when headphones/AirPods disconnect so audio doesn't suddenly play through the speaker.
                        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                              raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                        player.pause()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
                        // Phone call, Siri or another app taking audio: pause cleanly so state stays in sync.
                        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                              raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                        player.pause()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                        // Pause before iOS tears down the display surface on lock, avoiding a 1 s decoder jerk on unlock.
                        rememberPosition(player)
                        player.pause()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                        rememberPosition(player)
                        player.pause()
                    }
            case .unavailable(let reason, let placeholder):
                VStack(spacing: 16) {
                    if let placeholder { Image(uiImage: placeholder).resizable().scaledToFit().frame(maxHeight: 280) }
                    Label(reason, systemImage: "icloud.slash").foregroundStyle(.white).multilineTextAlignment(.center).padding()
                    Button("Try again") { reopenedAfterFailure = false; Task { await load() } }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
            }
        }
        .task(id: entry.id) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
            restartVideoAfterReset()
        }
        .onChange(of: zoomed) { _, now in
            guard now, isCurrent, !fullDetailLoaded, !loadingFullDetail, case .image = content else { return }
            Task { await loadFullDetail() }
        }
        .onChange(of: isCurrent) { _, now in
            if let asset = entry.asset, asset.mediaType == .video {
                if now {
                    if case .loading = content {
                        localVideoTask?.cancel()
                        localVideoTask = Task { await load() }
                    }
                } else {
                    localVideoTask?.cancel()
                    localVideoTask = nil
                    if case .video(let player) = content {
                        rememberPosition(player)
                        player.pause()
                        trace = nil
                        videoReady = false
                        content = .loading(poster)
                    }
                }
                return
            }
            guard entry.asset == nil, let item = entry.item, item.kind == .video, item.isViewableFromCloud else { return }
            if now, session == nil {
                startCloudVideo(item)
            } else if !now, session != nil {
                // Swiped away: stop it and its download.
                videos.close(entry.id)
                session = nil
                videoReady = false
                content = .loading(poster)
            }
        }
    }

    private func load() async {
        if let ready = IOSViewerImageCache.shared.image(for: entry.id) {
            content = .image(ready)
            return
        }
        let env = AppEnvironment.shared
        let (screen, scale) = await MainActor.run { (UIScreen.main.bounds.size, max(UIScreen.main.scale, 2)) }
        let target = CGSize(width: screen.width * scale, height: screen.height * scale)

        if let asset = entry.asset {
            if let cached = ThumbnailPipeline.shared.cached(entry)?.image {
                poster = cached
                content = .loading(cached)
            } else {
                let preview = await env.photos.image(for: asset, targetSize: CGSize(width: 400, height: 400), mode: .fastFormat, allowNetwork: false)
                poster = preview
                content = .loading(preview)
            }
            if asset.mediaType == .video {
                // Offscreen neighbor page: keep the poster ready and wait until `isCurrent` becomes true to allocate AVPlayer.
                guard isCurrent else { return }
                if let item = await Self.playerItem(for: asset) {
                    // Photos can take seconds to hand over an iCloud video. If the viewer closed or the page scrolled
                    // away meanwhile, a player made now would play with nothing on screen.
                    guard !Task.isCancelled, !videos.closing, isCurrent else { return }
                    if case .video(let existing) = content { existing.pause() }
                    trace = VideoTrace(item: item, name: entry.item?.filename ?? "local video", source: "iPhone")
                    trace?.onFailure = { videoFailed($0) }
                    let player = AVPlayer(playerItem: item)
                    videos.register(player)
                    resume(player)
                    content = .video(player)
                }
                else { content = .unavailable("Couldn't load this video.", nil) }
            } else if asset.mediaSubtypes.contains(.photoLive), let live = await Self.livePhoto(for: asset, size: target) {
                content = .live(live)
            } else {
                var raw = await env.photos.image(for: asset, targetSize: target, allowNetwork: false)
                if raw == nil, NetworkStatus.shared.isOnline {
                    raw = await env.photos.image(for: asset, targetSize: target, allowNetwork: true)
                }
                if let raw {
                    let image = await raw.byPreparingForDisplay() ?? raw
                    IOSViewerImageCache.shared.store(image, for: entry.id)
                    content = .image(image)
                } else if let poster {
                    content = .image(poster)
                } else {
                    content = .unavailable("Couldn't load this photo.", nil)
                }
            }
            return
        }

        guard let item = entry.item else { return }
        // Never show a black screen on swipe: check RAM, then the 300 MB disk thumbnail cache, then instant ThumbHash.
        var thumb = ThumbnailPipeline.shared.cached(entry)?.image ?? env.media.cachedThumbnail(for: item)
        if thumb == nil {
            thumb = await Task.detached(priority: .userInitiated) { env.media.diskCachedThumbnail(for: item) }.value
        }
        let placeholder: UIImage?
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
        if let placeholder { poster = placeholder }
        debugLog("Viewer load: kind=\(item.kind.rawValue) sizeKB=\(item.fileSize >> 10) placeholder=\(thumb != nil ? "thumb" : (placeholder != nil ? "thumbhash" : "none")) hasD=\(item.hasScreenCopy) hasSP=\(item.hasStreamingCopy)")
        // Swiped to while loading: the video already started from the `isCurrent` change; keep that player alive.
        if session != nil { return }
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
                // Only the page on screen gets a player: a paused player keeps downloading, and the pages next to it
                // would take bandwidth from the video being watched. Their start is prefetched instead.
                if isCurrent { startCloudVideo(item) }
            case .livePhoto:
                // The screen copy shows at once; the Live Photo itself needs the original still and its video.
                if item.hasScreenCopy, let first = try? await env.media.shownFirst(for: item, priority: 32), first.isScreenCopy,
                   let image = await Self.decode(first.url, maxPixel: max(target.width, target.height)) {
                    IOSViewerImageCache.shared.store(image, for: entry.id)
                    content = .image(image)
                }
                let url = try await env.media.displayed(for: item, priority: 32)
                if let image = await Self.decode(url, maxPixel: max(target.width, target.height)) {
                    IOSViewerImageCache.shared.store(image, for: entry.id)
                    content = .image(image)
                }
                if let video = try? await env.media.original(for: item, role: .pairedVideo, priority: 32),
                   let live = await Self.livePhoto(urls: [url, video]) {
                    zoomed = false
                    content = .live(live)
                }
                if case .loading = content {
                    content = .unavailable("This file format can't be previewed. Use Share to open it in another app.", thumb)
                }
            case .photo:
                // Progressive: thumbnail → RAM-direct decode (Drive <= 8 MiB) or screen copy/file → full detail on zoom.
                if let loaded = try await env.media.loadPhotoForViewer(item, maxPixel: max(target.width, target.height), priority: 32) {
                    IOSViewerImageCache.shared.store(loaded.image, for: entry.id)
                    content = .image(loaded.image)
                    if !loaded.isScreenCopy, let url = loaded.url { env.engine.healScreenCopyIfNeeded(for: item, source: url) }
                } else {
                    content = .unavailable("This file format can't be previewed. Use Share to open it in another app.", thumb)
                }
            }
        } catch {
            content = .unavailable(error.localizedDescription, thumb)
        }
    }

    /// iOS restarts its media services now and then (after a while in the background, under memory pressure), and every
    /// player made before that fails with -11819 ("Cannot Complete Action"): the video on screen stayed black until the
    /// viewer was closed. Make a new player for it.
    private func restartVideoAfterReset() {
        reopenVideo("Media services were reset; reopening the video on screen")
    }

    /// A player that failed for any other reason used to leave a black screen and one line in the log. Try the other
    /// cloud version first when available, else reopen once; if that fails too, show "Try again" instead of looping.
    private func videoFailed(_ error: NSError?) {
        guard case .video = content, error?.code != -11819 else { return }
        if entry.asset == nil && !NetworkStatus.shared.isOnline {
            videos.close(entry.id)
            session = nil
            trace = nil
            videoReady = false
            content = .unavailable("You're offline. Connect to the internet to play this video.", poster)
            return
        }
        if !reopenedAfterFailure, let session, session.fallbackAfterFailure() {
            reopenedAfterFailure = true
            return
        }
        if reopenedAfterFailure {
            if entry.asset == nil { videos.close(entry.id); session = nil }
            trace = nil
            videoReady = false
            content = .unavailable("This video can't play right now. Check your connection and try again.", poster)
            return
        }
        reopenedAfterFailure = true
        reopenVideo("Video failed; opening it once more")
    }

    private func reopenVideo(_ why: String) {
        guard case .video = content else { return }
        appLog(why)
        trace = nil
        videoReady = false
        if entry.asset != nil {
            content = .loading(poster)
            Task { await load() }
        } else if let item = entry.item, session != nil {
            videos.close(entry.id)
            session = nil
            content = .loading(poster)
            if isCurrent { startCloudVideo(item) }
        }
    }

    /// Streams a cloud video from Telegram (no full download): the fast version when the connection can't carry the
    /// original (Settings → Video quality), and the edit rather than the original when it was edited in Photos.
    private func startCloudVideo(_ item: MediaItem) {
        guard !videos.closing else { return }
        let s = videos.open(entry.id, item: item, reader: AppEnvironment.shared.reader)
        session = s
        if let playerItem = s.player.currentItem {
            trace = VideoTrace(item: playerItem, name: item.filename,
                               source: s.quality == .original ? "cloud \(Format.bytes(item.fileSize))" : "cloud fast version")
            trace?.onFailure = { videoFailed($0) }
        }
        resume(s.player)
        content = .video(s.player)
    }

    // MARK: - Skip and resume (#17)

    private var videoDuration: Double {
        entry.duration ?? 0
    }

    /// A long video opens where it was left (`VideoNavigation`), like Photos.
    private func resume(_ player: AVPlayer) {
        guard let start = VideoNavigation.resumePosition(saved: PlaybackPositions.position(for: entry.id), duration: videoDuration) else { return }
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600), toleranceAfter: .zero)
        appLog("Video resume: \(entry.item?.filename ?? "video") from \(VideoControls.time(start))")
    }

    private func rememberPosition(_ player: AVPlayer) {
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds > 0 else { return }
        PlaybackPositions.record(seconds, duration: videoDuration, for: entry.id)
    }

    private func showSkip(_ side: Int) {
        let id = UUID()
        skipShown = (side, id)
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if skipShown?.id == id { skipShown = nil }
        }
    }

    /// Zoomed in: replace the screen-size image with up to 4800 px of the original (all of a 12 MP photo; enough of a
    /// 48 MP one to zoom into, at ~70 MB instead of ~195 MB decoded), like Photos. The zoom and position stay.
    private func loadFullDetail() async {
        guard !loadingFullDetail, !fullDetailLoaded else { return }
        loadingFullDetail = true
        defer { loadingFullDetail = false }
        let env = AppEnvironment.shared
        let started = Date()
        let image: UIImage?
        if let asset = entry.asset {
            guard asset.mediaType == .image, !asset.mediaSubtypes.contains(.photoLive) else { fullDetailLoaded = true; return }
            image = await env.photos.image(for: asset, targetSize: CGSize(width: 4800, height: 4800))
        } else if let item = entry.item, item.kind == .photo, let url = try? await env.media.displayed(for: item) {
            let long = CGFloat(max(item.pixelWidth, item.pixelHeight))
            image = await Self.decode(url, maxPixel: long > 0 ? min(4800, long) : 4800)
        } else {
            // Download failed or was cancelled: leave `fullDetailLoaded` false so zooming again retries.
            return
        }
        guard let image else { return }
        fullDetailLoaded = true
        guard case .image(let current) = content, image.size.width * image.scale > current.size.width * current.scale else { return }
        IOSViewerImageCache.shared.store(image, for: entry.id)
        content = .image(image)
        appLog(String(format: "Photo detail: %@ at %.0f px after %.2f s", entry.item?.filename ?? "photo", max(image.size.width, image.size.height) * image.scale, Date().timeIntervalSince(started)))
    }

    static func decode(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            CloudMediaService.downsampled(url, maxPixel: maxPixel)?.preparingForDisplay()
        }.value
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

/// UIScrollView-backed zoom: pinch, and double-tap to zoom in/out.
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    /// What dragging the photo out carries: touch and hold, then move it into Messages, Mail, Files or another app.
    let entry: GalleryEntry
    @Binding var zoomed: Bool
    var onSingleTap: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(zoomed: $zoomed, onSingleTap: onSingleTap) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.maximumZoomScale = 6
        scroll.minimumZoomScale = 1
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear
        // At 1x zoom, disable the scroll view's pan so fast swipe-down dismiss and horizontal paging never fight it.
        scroll.panGestureRecognizer.isEnabled = false
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = "Photo"
        scroll.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])
        context.coordinator.imageView = imageView
        context.coordinator.entry = entry
        // Off by default on iPhone; Photos lets a photo be dragged into another app, and so does Lelvo.
        imageView.isUserInteractionEnabled = true
        let drag = UIDragInteraction(delegate: context.coordinator)
        drag.isEnabled = true
        imageView.addInteraction(drag)
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTapped(_:)))
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        if context.coordinator.imageView?.image !== image { context.coordinator.imageView?.image = image }
        context.coordinator.entry = entry
        context.coordinator.onSingleTap = onSingleTap
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIDragInteractionDelegate {
        var imageView: UIImageView?
        var entry: GalleryEntry?

        /// The file is made only when another app takes the drop (a cloud photo downloads then), not when the drag starts.
        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            guard let entry, entry.item?.locked != true, !LockedFolderStore.shared.hidesFromTimeline(entry) else { return [] }
            // Only the latest drag's file is kept; the one before was dropped already.
            HandOffFiles.shared.replace(.drag, with: [])
            let name = Self.filename(for: entry)
            let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .image
            let provider = NSItemProvider()
            provider.suggestedName = (name as NSString).deletingPathExtension
            provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
                let progress = Progress(totalUnitCount: 1)
                Task {
                    do {
                        let url = try await GalleryActions.shareableFile(for: entry)
                        HandOffFiles.shared.add(.drag, url)
                        completion(url, false, nil)
                    } catch {
                        completion(nil, false, error)
                    }
                    progress.completedUnitCount = 1
                }
                return progress
            }
            let item = UIDragItem(itemProvider: provider)
            item.localObject = entry.id
            return [item]
        }

        private static func filename(for entry: GalleryEntry) -> String {
            if let asset = entry.asset {
                let resources = PHAssetResource.assetResources(for: asset)
                return (resources.first { $0.type == .fullSizePhoto } ?? resources.first)?.originalFilename ?? "Photo.jpg"
            }
            return entry.item.map(CloudMediaService.displayedFilename) ?? "Photo.jpg"
        }
        let zoomed: Binding<Bool>
        var onSingleTap: () -> Void
        init(zoomed: Binding<Bool>, onSingleTap: @escaping () -> Void) {
            self.zoomed = zoomed
            self.onSingleTap = onSingleTap
        }

        @objc func singleTapped(_ g: UITapGestureRecognizer) { onSingleTap() }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let isZoomed = scrollView.zoomScale > 1.01
            scrollView.panGestureRecognizer.isEnabled = isZoomed
            if zoomed.wrappedValue != isZoomed { zoomed.wrappedValue = isZoomed }
        }

        @objc func doubleTapped(_ g: UITapGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = g.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}

/// PHLivePhotoView: press and hold to play, plus an explicit play button.
struct LivePhotoView: UIViewRepresentable {
    let livePhoto: PHLivePhoto
    var chromeHidden: Bool = false

    /// PHLivePhotoView reports the live photo's pixel size as its intrinsic size, so SwiftUI laid it out
    /// several screens wide (photos opened zoomed in). A plain container has no intrinsic size and fills the page.
    final class Container: UIView {
        let live = PHLivePhotoView()
        var badge: UIButton?
    }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        container.backgroundColor = .clear
        let view = container.live
        view.contentMode = .scaleAspectFit
        view.livePhoto = livePhoto
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Live Photo. Touch and hold to play."
        container.addSubview(view)
        var style = UIButton.Configuration.plain()
        style.image = UIImage(systemName: "livephoto.play")
        style.title = "LIVE"
        style.imagePadding = 4
        style.baseForegroundColor = .white
        style.background.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        style.background.cornerRadius = 12
        style.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        let badge = UIButton(configuration: style)
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.alpha = chromeHidden ? 0 : 1
        badge.addAction(UIAction { [weak view] _ in view?.startPlayback(with: .full) }, for: .touchUpInside)
        container.addSubview(badge)
        container.badge = badge
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            badge.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 64)
        ])
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        if container.live.livePhoto !== livePhoto { container.live.livePhoto = livePhoto }
        let targetAlpha: CGFloat = chromeHidden ? 0 : 1
        if let badge = container.badge, badge.alpha != targetAlpha {
            UIView.animate(withDuration: 0.12) { badge.alpha = targetAlpha }
        }
    }

    /// Always exactly the space offered (the page), never the photo's own size.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Container, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct InfoSheet: View {
    let entry: GalleryEntry
    var badgeOverride: BackupBadge? = nil
    @State private var showEditMetadata = false

    private var displayBadge: BackupBadge { badgeOverride ?? entry.badge }

    private var coordinate: CLLocationCoordinate2D? {
        if let loc = entry.asset?.location { return loc.coordinate }
        if let lat = entry.item?.latitude, let lon = entry.item?.longitude { return CLLocationCoordinate2D(latitude: lat, longitude: lon) }
        return nil
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Date", Format.date(entry.date, style: .full, time: .short))
                    if let item = entry.item {
                        row("File name", item.filename)
                        row("Size", Format.bytes(item.fileSize + (item.pairedVideoSize ?? 0)))
                    }
                    let w = entry.asset?.pixelWidth ?? entry.item?.pixelWidth ?? 0
                    let h = entry.asset?.pixelHeight ?? entry.item?.pixelHeight ?? 0
                    if w > 0 { row("Dimensions", "\(w) × \(h)") }
                    if entry.isVideo, let d = entry.duration { row("Duration", Duration.seconds(d).formatted(.time(pattern: .minuteSecond))) }
                    if let codec = entry.item?.codec { row("Codec", codec.uppercased()) }
                    if let hdr = entry.item?.hdr, hdr > 0 { row("Dynamic range", hdr == 2 ? "Dolby Vision" : "HDR") }
                }
                Section("Backup") {
                    HStack(alignment: .top, spacing: 12) {
                        BadgeView(badge: displayBadge)
                            .scaleEffect(1.2)
                            .frame(width: 26, height: 26)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(displayBadge.label)
                                .font(.subheadline.weight(.semibold))
                            Text(displayBadge.explanation)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                    if let item = entry.item {
                        if item.status == .backedUp {
                            Label("Verified in \(StorageWords.current.yourLibrary) (size & checksum)", systemImage: "checkmark.shield.fill")
                                .foregroundStyle(DS.ColorToken.verified)
                                .font(.subheadline)
                        }
                        if let up = item.uploadedAt { row("Uploaded", Format.date(up)) }
                        if item.encrypted { Label("End-to-end encrypted", systemImage: "lock.fill") }
                        if let v = item.verifiedAt { row("Last checked", Format.relative(v)) }
                        if let e = item.lastError { Text(e).font(.footnote).foregroundStyle(.orange) }
                    }
                }
                if let coordinate {
                    Section("Location") {
                        Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 2000, longitudinalMeters: 2000))) {
                            Marker("", coordinate: coordinate)
                        }
                        .frame(height: 200)
                        .listRowInsets(EdgeInsets())
                        row("Coordinates", String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude))
                        // Like Photos, and Android's Info: the place opens in the Maps app.
                        Button("Open in Maps") {
                            MKMapItem(placemark: MKPlacemark(coordinate: coordinate)).openInMaps()
                        }
                    }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if PlusStore.offered && PlusReleaseFlags.metadataEditor && !LockedFolderStore.shared.hidesFromTimeline(entry) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Edit") { showEditMetadata = true }
                    }
                }
            }
            .sheet(isPresented: $showEditMetadata) {
                EditMetadataSheet(entry: entry)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value)
    }
}

/// Bare AVPlayerLayer: no system controls to collide with ours.
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    /// Pinch/double-tap zoom like Photos; paging is disabled while zoomed.
    var zoomed: Binding<Bool> = .constant(false)
    var onReadyForDisplay: () -> Void = {}
    /// A double-tap near the left or right edge skips back or forward (`VideoNavigation.skip`); the middle zooms.
    var onSkip: (Int) -> Void = { _ in }
    var onSingleTap: () -> Void = {}

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var readyObservation: NSKeyValueObservation?
        var layerView: LayerView?
        var zoomed: Binding<Bool>
        weak var player: AVPlayer?
        var onSkip: (Int) -> Void = { _ in }
        var onSingleTap: () -> Void = {}
        init(zoomed: Binding<Bool>, onSingleTap: @escaping () -> Void) {
            self.zoomed = zoomed
            self.onSingleTap = onSingleTap
        }

        @objc func singleTapped(_ g: UITapGestureRecognizer) { onSingleTap() }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { layerView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let isZoomed = scrollView.zoomScale > 1.01
            scrollView.panGestureRecognizer.isEnabled = isZoomed
            if zoomed.wrappedValue != isZoomed { zoomed.wrappedValue = isZoomed }
        }

        @objc func doubleTapped(_ g: UITapGestureRecognizer) {
            guard let scroll = g.view as? UIScrollView else { return }
            let x = g.location(in: scroll).x - scroll.contentOffset.x
            let side = x < scroll.bounds.width * 0.3 ? -1 : (x > scroll.bounds.width * 0.7 ? 1 : 0)
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else if side != 0, let player, let item = player.currentItem {
                let target = VideoNavigation.skipTarget(current: player.currentTime().seconds, duration: item.duration.seconds,
                                                        by: Double(side) * VideoNavigation.skip)
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                            toleranceBefore: CMTime(seconds: 0.25, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.25, preferredTimescale: 600))
                onSkip(side)
                Haptics.selection()
            } else {
                let point = g.location(in: layerView)
                let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
                scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(zoomed: zoomed, onSingleTap: onSingleTap) }

    func makeUIView(context: Context) -> UIScrollView {
        Task.detached(priority: .userInitiated) {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.maximumZoomScale = 5
        scroll.minimumZoomScale = 1
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .black
        // At 1x zoom, disable the scroll view's pan so fast swipe-down dismiss and horizontal paging never fight it.
        scroll.panGestureRecognizer.isEnabled = false

        let view = LayerView()
        view.backgroundColor = .black
        view.playerLayer?.player = player
        view.playerLayer?.videoGravity = .resizeAspect
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            view.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            view.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])
        context.coordinator.layerView = view
        context.coordinator.player = player
        context.coordinator.onSkip = onSkip
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTapped(_:)))
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)

        player.allowsExternalPlayback = true
        let ready = onReadyForDisplay
        context.coordinator.readyObservation = view.playerLayer?.observe(\.isReadyForDisplay, options: [.initial, .new]) { layer, _ in
            if layer.isReadyForDisplay {
                DispatchQueue.main.async {
                    ready()
                    Self.logGeometry(layer)
                }
            }
        }
        return scroll
    }

    /// Where a video lands on screen and how the file says it is turned: a picture that shows sideways or lower than
    /// centre leaves no other trace.
    @MainActor private static func logGeometry(_ layer: AVPlayerLayer) {
        guard let item = layer.player?.currentItem else { return }
        let bounds = layer.bounds, shown = layer.videoRect, size = item.presentationSize
        let host = layer.superlayer.map { String(format: "%.0fx%.0f at %.0f,%.0f", $0.bounds.width, $0.bounds.height, $0.frame.minX, $0.frame.minY) } ?? "none"
        Task { @MainActor in
            var turned = "no tracks"
            if let tracks = try? await item.asset.load(.tracks) {
                var parts: [String] = []
                for track in tracks {
                    let kind = track.mediaType.rawValue
                    if track.mediaType == .video, let n = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                        parts.append(String(format: "video %.0fx%.0f [%.0f %.0f %.0f %.0f]", n.width, n.height, t.a, t.b, t.c, t.d))
                    } else { parts.append(kind) }
                }
                turned = "tracks: " + parts.joined(separator: ", ")
            }
            appLog(String(format: "Video layout: layer %.0fx%.0f, picture %.0fx%.0f at %.0f,%.0f, item %.0fx%.0f, view %@, %@, composition %@",
                          bounds.width, bounds.height, shown.width, shown.height, shown.minX, shown.minY, size.width, size.height, host, turned,
                          item.videoComposition == nil ? "none" : "set"))
        }
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.zoomed = zoomed
        context.coordinator.player = player
        context.coordinator.onSkip = onSkip
        context.coordinator.onSingleTap = onSingleTap
        if let layer = context.coordinator.layerView?.playerLayer, layer.player !== player {
            layer.player?.pause()
            layer.player = player
        }
    }
}

/// Hidden system AirPlay picker, opened from the ⋯ menu.
private struct AirPlayPicker: UIViewRepresentable {
    let trigger: Int

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = true
        v.alpha = 0.011
        return v
    }

    func updateUIView(_ v: AVRoutePickerView, context: Context) {
        guard trigger != context.coordinator.last else { return }
        context.coordinator.last = trigger
        (v.subviews.first { $0 is UIButton } as? UIButton)?.sendActions(for: .touchUpInside)
    }

    final class Coordinator { var last = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

/// Play/pause, scrubber with elapsed and remaining time, and mute, styled like the Photos video bar.
struct VideoControls: View {
    let player: AVPlayer
    @StateObject private var state = PlaybackState()
    @State private var speed: Float = 1
    @State private var airPlayTrigger = 0

    private static let speeds: [Float] = [0.5, 1, 1.25, 1.5, 2]
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    /// Keeps the thumb and clock pinned at the dropped time until the final async seek finishes (no snap-back).
    @State private var seekingTo: Double?
    @StateObject private var strip = FrameStrip()

    var body: some View {
        VStack(spacing: 10) {
            if scrubbing, !strip.frames.isEmpty {
                FrameStripView(frames: strip.frames, position: state.duration > 0 ? scrubValue / state.duration : 0)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
            }
            bar
        }
        .animation(.easeOut(duration: 0.15), value: scrubbing)
        .onChange(of: scrubbing) { _, now in
            if now { strip.load(player) } else { strip.cancel() }
        }
    }

    private var bar: some View {
        HStack(spacing: 12) {
            Button {
                if state.showsPauseIcon {
                    player.pause()
                } else if state.duration > 0, state.current >= state.duration - 0.15 {
                    player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                        if finished { Task { @MainActor in player.play() } }
                    }
                } else {
                    player.play()
                }
            } label: {
                ZStack {
                    if state.isBuffering && !scrubbing {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: state.showsPauseIcon ? "pause.fill" : "play.fill").font(.title3)
                    }
                }
                .frame(width: 28, height: 28)
            }
            .accessibilityLabel(state.showsPauseIcon ? "Pause" : "Play")
            let shownTime = scrubbing ? scrubValue : (seekingTo ?? state.current)
            let maxTime = max(state.duration, 0.1)
            Text(Self.time(shownTime)).font(.caption.monospacedDigit())
            VideoScrubber(
                value: min(max(shownTime, 0), maxTime),
                total: maxTime,
                buffered: state.bufferProgress ?? 0,
                dragging: scrubbing,
                onBegin: { target in
                    scrubbing = true
                    seekingTo = nil
                    scrubValue = target
                    state.beginScrub()
                },
                onChange: { target in
                    scrubValue = target
                    state.scrub(to: target)
                },
                onEnd: { target in
                    scrubbing = false
                    scrubValue = target
                    seekingTo = target
                    state.endScrub(at: target) {
                        if seekingTo == target { seekingTo = nil }
                    }
                }
            )
            Text("-" + Self.time(max(0, state.duration - shownTime))).font(.caption.monospacedDigit())
            Button { player.isMuted.toggle(); state.isMuted = player.isMuted } label: {
                Image(systemName: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.body).frame(width: 28)
            }
            .accessibilityLabel(state.isMuted ? "Unmute" : "Mute")
            Menu {
                Menu {
                    ForEach(Self.speeds, id: \.self) { s in
                        Button { setSpeed(s) } label: {
                            if s == speed { Label(Self.speedLabel(s), systemImage: "checkmark") } else { Text(Self.speedLabel(s)) }
                        }
                    }
                } label: { Label("Playback Speed · \(Self.speedLabel(speed))", systemImage: "gauge.with.dots.needle.67percent") }
                Button { airPlayTrigger += 1 } label: { Label("AirPlay", systemImage: "airplayvideo") }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel("More options")
            .background(AirPlayPicker(trigger: airPlayTrigger).frame(width: 1, height: 1))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 16)
        .onAppear {
            state.attach(player)
            if player.defaultRate > 0 { speed = player.defaultRate }
        }
        .onChange(of: ObjectIdentifier(player)) { _, _ in
            state.attach(player)
            if player.defaultRate > 0 { speed = player.defaultRate }
        }
        .onDisappear { state.detach() }
    }

    /// Where the scrubber was let go. Landing up to half a second early on a keyframe shows the picture at once; an
    /// exact frame would first need everything from the keyframe before it, which may still be downloading.
    static func seek(_ player: AVPlayer, to seconds: Double, completion: ((Bool) -> Void)? = nil) {
        let started = Date()
        let name = (player.currentItem?.asset as? AVURLAsset)?.url.pathComponents.dropLast().last ?? "video"
        let before = seconds <= 0.05 ? CMTime.zero : CMTime(seconds: 0.5, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: before, toleranceAfter: .zero) { finished in
            if finished {
                appLog(String(format: "Video timing: seek in %@ to %.1f s shown after %.2f s", String(name.prefix(8)), seconds, Date().timeIntervalSince(started)))
            }
            completion?(finished)
        }
    }

    private func setSpeed(_ s: Float) {
        speed = s
        player.defaultRate = s
        if state.isPlaying { player.rate = s }
    }

    static func speedLabel(_ s: Float) -> String {
        s == 1 ? "Normal" : (s.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(s))×" : "\(s)×")
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Frames along the timeline, shown above the scrubber while it's dragged. Made once per video, small and at the nearest
/// keyframe, so a cloud video only fetches a little around each one.
@MainActor
final class FrameStrip: ObservableObject {
    @Published private(set) var frames: [UIImage] = []
    private weak var loadedItem: AVPlayerItem?
    private var task: Task<Void, Never>?
    static let count = 8

    func load(_ player: AVPlayer) {
        guard let item = player.currentItem, item !== loadedItem else { return }
        // Only local files: 8 random-access frame fetches on a cgstream:// cloud video jump TDLib's single download
        // window 8 times across the file and stall the user's actual seek target.
        guard let url = (item.asset as? AVURLAsset)?.url, url.isFileURL else { return }
        let times = VideoNavigation.stripTimes(duration: item.duration.seconds, count: Self.count)
        guard !times.isEmpty else { return }
        loadedItem = item
        frames = []
        task?.cancel()
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let started = Date()
        task = Task { [weak self] in
            var made: [UIImage] = []
            for await result in generator.images(for: times.map { CMTime(seconds: $0, preferredTimescale: 600) }) {
                if Task.isCancelled { return }
                if let image = try? result.image { made.append(UIImage(cgImage: image)) }
            }
            guard let self, !Task.isCancelled else { return }
            self.frames = made
            appLog(String(format: "Video frame strip: %d of %d frames in %.1f s", made.count, times.count, Date().timeIntervalSince(started)))
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

private struct FrameStripView: View {
    let frames: [UIImage]
    /// 0…1 along the video.
    let position: Double

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(frames.indices, id: \.self) { i in
                    Image(uiImage: frames[i]).resizable().scaledToFill()
                        .frame(width: geo.size.width / CGFloat(frames.count), height: geo.size.height)
                        .clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 3, height: geo.size.height + 6)
                    .shadow(radius: 2)
                    .offset(x: max(0, min(geo.size.width - 3, geo.size.width * position - 1.5)))
            }
        }
        .frame(height: 44)
        .accessibilityHidden(true)
    }
}

/// "10 s back / forward" over the side that was double-tapped.
private struct SkipFeedback: View {
    let side: Int

    var body: some View {
        HStack {
            if side > 0 { Spacer() }
            Image(systemName: side < 0 ? "gobackward.10" : "goforward.10")
                .font(.title.weight(.semibold))
                .foregroundStyle(.white)
                .padding(18)
                .background(.black.opacity(0.35), in: Circle())
                .padding(.horizontal, 40)
                .accessibilityLabel(side < 0 ? "Back 10 seconds" : "Forward 10 seconds")
            if side < 0 { Spacer() }
        }
        .transition(.opacity)
    }
}

@MainActor
final class PlaybackState: ObservableObject {
    @Published var current: Double = 0
    @Published var duration: Double = 0
    @Published var isPlaying = false
    /// Waiting for data (slow network): shown as a spinner instead of the play/pause icon.
    @Published var isBuffering = false
    /// How much of the file is loaded (0…1), when the duration is known.
    @Published var bufferProgress: Double?
    @Published var isMuted = false
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private weak var player: AVPlayer?
    /// Custom AVPlayerLayer doesn't keep the screen awake like AVPlayerViewController; track our own hold so we never
    /// clear another screen's hold (e.g. Save All / Takeout Import).
    private var keptAwake = false
    private var seekInProgress = false
    private var pendingScrubTime: Double?
    private var lastScrubTime: Double?
    @Published private(set) var isScrubbing = false
    @Published private(set) var resumeAfterScrub = false

    /// Keeps the play/pause button showing Pause while scrubbing a playing video, so it never flickers to Play and back.
    var showsPauseIcon: Bool { isPlaying || (isScrubbing && resumeAfterScrub) }

    /// Pauses playback during a scrub so audio and frames never fight the slider thumb.
    func beginScrub() {
        guard let player else { return }
        if !isScrubbing {
            resumeAfterScrub = player.timeControlStatus != .paused
            isScrubbing = true
        }
        player.pause()
        lastScrubTime = nil
        pendingScrubTime = nil
    }

    /// Coalesced live preview seek while dragging: at most one seek in flight at a time, skipping tiny jitters
    /// (especially at 0 s) so the player never jerks or stutters.
    func scrub(to seconds: Double) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        if let last = lastScrubTime, abs(clamped - last) < 0.03 { return }
        pendingScrubTime = clamped
        guard !seekInProgress else { return }
        drainScrubSeek()
    }

    private func drainScrubSeek() {
        guard let player, let target = pendingScrubTime else { seekInProgress = false; return }
        pendingScrubTime = nil
        lastScrubTime = target
        seekInProgress = true
        let tol = target <= 0.05 ? CMTime.zero : CMTime(seconds: 0.25, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seekInProgress = false
                if self.pendingScrubTime != nil { self.drainScrubSeek() }
            }
        }
    }

    /// Commits the final scrub position and resumes playback only when this seek completes (not if another scrub started).
    func endScrub(at seconds: Double, onDone: @escaping () -> Void) {
        pendingScrubTime = nil
        lastScrubTime = nil
        let target = max(0, min(seconds, duration > 0 ? duration : seconds))
        let shouldResume = resumeAfterScrub
        guard let player else {
            isScrubbing = false
            resumeAfterScrub = false
            onDone()
            return
        }
        current = target
        VideoControls.seek(player, to: target) { [weak self] finished in
            Task { @MainActor in
                guard let self else { return }
                if finished {
                    self.current = target
                    if shouldResume { player.play() }
                }
                self.isScrubbing = false
                self.resumeAfterScrub = false
                onDone()
            }
        }
    }

    private func setAwake(_ on: Bool) {
        guard keptAwake != on else { return }
        keptAwake = on
        IdleTimerHold.set("videoViewer", on)
    }

    func attach(_ player: AVPlayer) {
        detach()
        self.player = player
        isMuted = player.isMuted
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self, weak player] t in
            MainActor.assumeIsolated {
                guard let self, let player else { return }
                // While waiting for data the player can report an invalid time; keep the last position
                // instead of snapping the clock and slider back to 0:00.
                guard t.isValid, t.isNumeric, t.seconds.isFinite, t.seconds >= 0 else { return }
                self.current = t.seconds
                if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
                self.bufferProgress = player.bufferProgress
            }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
            let playing = p.timeControlStatus != .paused
            let buffering = p.timeControlStatus == .waitingToPlayAtSpecifiedRate
            let progress = p.bufferProgress
            Task { @MainActor in
                self?.isPlaying = playing
                self?.isBuffering = buffering
                self?.bufferProgress = progress
                self?.setAwake(playing)
            }
        }
    }

    func detach() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation = nil
        seekInProgress = false
        pendingScrubTime = nil
        lastScrubTime = nil
        isScrubbing = false
        resumeAfterScrub = false
        setAwake(false)
    }
}

/// Custom video scrubber track with buffer bar and direct drag/tap seeking. Avoids iOS 26 UISlider's edge rubber-band
/// bounce, which fired a second editing-ended event ~350 ms after releasing at 0 s and made the start echo twice.
private struct VideoScrubber: View {
    let value: Double
    let total: Double
    let buffered: Double
    let dragging: Bool
    let onBegin: (Double) -> Void
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void

    @State private var active = false

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let playedFrac = total > 0 ? min(max(value / total, 0), 1) : 0
            let bufFrac = min(max(buffered, playedFrac), 1)
            let trackH: CGFloat = dragging ? 6 : 4
            let thumbSize: CGFloat = dragging ? 16 : 12

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.25))
                    .frame(height: trackH)
                if bufFrac > 0 {
                    Capsule()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: w * bufFrac, height: trackH)
                }
                Capsule()
                    .fill(Color.white)
                    .frame(width: w * playedFrac, height: trackH)
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(x: min(max(w * playedFrac - thumbSize / 2, 0), max(0, w - thumbSize)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: dragging)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let frac = min(max(g.location.x / w, 0), 1)
                        let target = frac * total
                        if !active {
                            active = true
                            onBegin(target)
                        }
                        onChange(target)
                    }
                    .onEnded { g in
                        let frac = min(max(g.location.x / w, 0), 1)
                        let target = frac * total
                        if active {
                            active = false
                            onEnd(target)
                        }
                    }
            )
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(VideoControls.time(value)) of \(VideoControls.time(total))")
        .accessibilityAdjustableAction { dir in
            let step = max(total * 0.05, 5)
            let target = min(max(value + (dir == .increment ? step : -step), 0), total)
            onBegin(target)
            onEnd(target)
        }
    }
}

extension Notification.Name {
    /// The viewer is closing (✕, or a swipe down that went through): stop sound right away, not after the animation.
    static let viewerWillClose = Notification.Name("ViewerWillClose")
    /// An interactive close was cancelled; the viewer stays.
    static let viewerCloseCancelled = Notification.Name("ViewerCloseCancelled")
    /// The photo grid is on screen (it preloads the cloud videos it shows).
    static let galleryDidAppear = Notification.Name("GalleryDidAppear")
}

/// UIKit tells the presented screen `viewWillDisappear` as soon as a dismissal starts (including the
/// interactive swipe-down), and `viewDidAppear` again if the swipe is cancelled.
private struct CloseObserver: UIViewControllerRepresentable {
    var onSwipeUp: () -> Void = {}
    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private var closing = false
        private weak var attachedHost: UIView?
        private var swipeUp: UISwipeGestureRecognizer?
        var onSwipeUp: () -> Void = {}
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            debugLog("Viewer lifecycle: viewWillAppear")
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            debugLog("Viewer lifecycle: viewWillDisappear (isBeingDismissed=\(parent?.isBeingDismissed ?? isBeingDismissed))")
            // Sound stops the moment a close starts, swipe down included. Waiting for the swipe to go through left a
            // second or two of sound on an iPhone; a swipe that's let go plays on (`viewDidAppear`).
            willClose()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            debugLog("Viewer lifecycle: viewDidAppear (wasClosing=\(closing))")
            if closing { NotificationCenter.default.post(name: .viewerCloseCancelled, object: nil) }
            closing = false
            attachSwipeUpIfNeeded()
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            debugLog("Viewer lifecycle: viewDidDisappear (closing=\(closing))")
            guard closing else { return }
            if let swipeUp, let attachedHost { attachedHost.removeGestureRecognizer(swipeUp) }
            self.swipeUp = nil
            self.attachedHost = nil
            // Hand the sound back to Music or a podcast that the video interrupted, as Photos does. Blocks briefly.
            Task.detached(priority: .utility) {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        private func attachSwipeUpIfNeeded() {
            guard swipeUp == nil, let host = parent?.view else { return }
            let g = UISwipeGestureRecognizer(target: self, action: #selector(swipedUp))
            g.direction = .up
            g.cancelsTouchesInView = false
            g.delegate = self
            host.addGestureRecognizer(g)
            swipeUp = g
            attachedHost = host
        }
        @objc private func swipedUp() {
            debugLog("Viewer gesture: swipedUp")
            onSwipeUp()
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        private func willClose() {
            closing = true
            NotificationCenter.default.post(name: .viewerWillClose, object: "screen closing")
        }
    }
    func makeUIViewController(context: Context) -> Controller {
        let vc = Controller()
        vc.onSwipeUp = onSwipeUp
        return vc
    }
    func updateUIViewController(_ vc: Controller, context: Context) {
        vc.onSwipeUp = onSwipeUp
    }
}

/// Logs what each opened video does: time to first frame, stalls, and AVPlayer's own errors, which are
/// otherwise silent (a black screen with no log line).
final class VideoTrace {
    private let name: String
    private let source: String
    private let opened = Date()
    private var logged = false
    private var statusObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    /// Called on the main queue when the item fails to play (not for stalls).
    var onFailure: ((NSError?) -> Void)?

    init(item: AVPlayerItem, name: String, source: String) {
        self.name = name
        self.source = source
        appLog("Video open: \(name) (\(source))")
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self, item.status == .failed else { return }
            let e = item.error as NSError?
            AppLog.shared.error("Video failed: \(self.name) after \(self.elapsed): \(e?.localizedDescription ?? "unknown") [\(e?.domain ?? "") \(e?.code ?? 0)] \(e?.userInfo[NSUnderlyingErrorKey] ?? "")")
            DispatchQueue.main.async { self.onFailure?(e) }
        }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { [weak self] _ in
            guard let self else { return }
            AppLog.shared.warn("Video stalled: \(self.name) at \(String(format: "%.1f", item.currentTime().seconds)) s, buffered \(String(format: "%.1f", Self.buffered(item))) s")
        })
        observers.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
            guard let self else { return }
            let e = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            AppLog.shared.error("Video stopped early: \(self.name): \(e?.localizedDescription ?? "unknown") [\(e?.domain ?? "") \(e?.code ?? 0)]")
            self.onFailure?(e)
        })
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    private var elapsed: String { String(format: "%.1f s", Date().timeIntervalSince(opened)) }

    func firstFrame() {
        guard !logged else { return }
        logged = true
        appLog("Video first frame: \(name) after \(elapsed)")
    }

    private static func buffered(_ item: AVPlayerItem) -> Double {
        let now = item.currentTime()
        for r in item.loadedTimeRanges.map(\.timeRangeValue) where r.containsTime(now) {
            return (r.end - now).seconds
        }
        return 0
    }
}

/// Stable Apple Photos / Ente-style bottom thumbnail scrubber for photos.
/// Fixed tile slot widths prevent layout shifting during scroll inertia; only updates `currentId` on genuine
/// user interaction (tap or drag) so it never hijacks the viewer on appear, layout, or cloud video switches.
private struct ViewerFilmstrip: View {
    let entries: [GalleryEntry]
    @Binding var currentId: String?
    @State private var stripId: String?
    @State private var anchorIndex = 0
    @State private var userInteracting = false
    @State private var lastHapticAt: TimeInterval = 0
    @State private var suppressStripUpdatesUntil: TimeInterval = 0

    private static let halfWindow = 120
    private static let recenterEdge = 30

    private var windowEntries: [GalleryEntry] {
        guard !entries.isEmpty else { return [] }
        let clamped = min(max(0, anchorIndex), entries.count - 1)
        let lo = max(0, clamped - Self.halfWindow)
        let hi = min(entries.count - 1, clamped + Self.halfWindow)
        return Array(entries[lo...hi])
    }

    private func indexOf(_ id: String?) -> Int? {
        guard let id else { return nil }
        return entries.firstIndex { $0.id == id }
    }

    private func maybeRecenter(for index: Int) {
        let lo = max(0, anchorIndex - Self.halfWindow)
        let hi = min(entries.count - 1, anchorIndex + Self.halfWindow)
        let nearStart = lo > 0 && (index - lo) < Self.recenterEdge
        let nearEnd = hi < entries.count - 1 && (hi - index) < Self.recenterEdge
        if nearStart || nearEnd || index < lo || index > hi {
            suppressStripUpdatesUntil = CACurrentMediaTime() + 0.25
            anchorIndex = index
        }
    }

    private func fireLightHaptic() {
        let now = CACurrentMediaTime()
        guard now - lastHapticAt >= 0.16 else { return }
        lastHapticAt = now
        Haptics.selection()
    }

    var body: some View {
        GeometryReader { geo in
            let centerInset = max(16, (geo.size.width - 34) / 2)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(windowEntries) { entry in
                        let selected = entry.id == currentId
                        FilmstripTile(entry: entry, selected: selected)
                            .zIndex(selected ? 1 : 0)
                            .id(entry.id)
                            .onTapGesture {
                                guard currentId != entry.id else { return }
                                Haptics.selection()
                                suppressStripUpdatesUntil = CACurrentMediaTime() + 0.3
                                if let idx = indexOf(entry.id) { maybeRecenter(for: idx) }
                                withAnimation(.snappy(duration: 0.2)) {
                                    currentId = entry.id
                                    stripId = entry.id
                                }
                            }
                    }
                }
                .scrollTargetLayout()
                .frame(height: 48)
            }
            .contentMargins(.horizontal, centerInset, for: .scrollContent)
            .scrollPosition(id: $stripId, anchor: .center)
            .simultaneousGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in userInteracting = true }
                    .onEnded { _ in
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            userInteracting = false
                        }
                    }
            )
            .onAppear {
                suppressStripUpdatesUntil = CACurrentMediaTime() + 0.3
                if let idx = indexOf(currentId) { anchorIndex = idx }
                stripId = currentId
            }
            .onChange(of: stripId) { _, newId in
                guard userInteracting,
                      CACurrentMediaTime() >= suppressStripUpdatesUntil,
                      let newId,
                      newId != currentId else { return }
                fireLightHaptic()
                currentId = newId
                if let idx = indexOf(newId) { maybeRecenter(for: idx) }
            }
            .onChange(of: currentId) { _, newId in
                guard !userInteracting, let newId, newId != stripId else { return }
                suppressStripUpdatesUntil = CACurrentMediaTime() + 0.3
                if let idx = indexOf(newId) { maybeRecenter(for: idx) }
                withAnimation(.snappy(duration: 0.2)) {
                    stripId = newId
                }
            }
        }
        .frame(height: 48)
    }
}

private struct FilmstripTile: View {
    let entry: GalleryEntry
    let selected: Bool
    @State private var image: PlatformImage?

    var body: some View {
        // Constant 34×40 layout slot so scrolling inertia never shifts neighbors; active tile scales cleanly in place.
        Color.white.opacity(0.12)
            .frame(width: 34, height: 40)
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill()
                }
            }
            .overlay {
                if entry.isVideo {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.65), radius: 2)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: selected ? 6 : 4, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: selected ? 6 : 4, style: .continuous)
                    .strokeBorder(selected ? Color.white : Color.clear, lineWidth: 1.8)
            )
            .scaleEffect(selected ? 1.15 : 1.0)
            .animation(.easeOut(duration: 0.14), value: selected)
            .task(id: entry.id) {
                for await img in ThumbnailPipeline.shared.images(for: entry, pixels: 100) {
                    image = img
                }
            }
    }
}

/// Places a bar's middle view at the exact horizontal center whenever it fits between the leading and trailing views,
/// and nudges it inward only if a narrow screen or large Dynamic Type would otherwise cause an overlap.
private struct CenteredBarLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else {
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        let left = subviews[0].sizeThatFits(.unspecified)
        let right = subviews[2].sizeThatFits(.unspecified)
        let totalWidth = proposal.width ?? (left.width + right.width + spacing * 2)
        let centerMax = max(0, totalWidth - left.width - right.width - spacing * 2)
        let center = subviews[1].sizeThatFits(ProposedViewSize(width: centerMax, height: proposal.height))
        let height = max(left.height, max(center.height, right.height))
        return CGSize(width: proposal.width ?? (left.width + center.width + right.width + spacing * 2), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let leftSize = subviews[0].sizeThatFits(.unspecified)
        let rightSize = subviews[2].sizeThatFits(.unspecified)
        let centerMax = max(0, bounds.width - leftSize.width - rightSize.width - spacing * 2)
        let centerSize = subviews[1].sizeThatFits(ProposedViewSize(width: centerMax, height: bounds.height))

        let midY = bounds.midY
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: midY),
            anchor: .leading,
            proposal: ProposedViewSize(leftSize)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.maxX, y: midY),
            anchor: .trailing,
            proposal: ProposedViewSize(rightSize)
        )

        let minCenterX = bounds.minX + leftSize.width + spacing + centerSize.width / 2
        let maxCenterX = bounds.maxX - rightSize.width - spacing - centerSize.width / 2
        let centerX = minCenterX <= maxCenterX
            ? min(max(bounds.midX, minCenterX), maxCenterX)
            : (minCenterX + maxCenterX) / 2
        subviews[1].place(
            at: CGPoint(x: centerX, y: midY),
            anchor: .center,
            proposal: ProposedViewSize(width: centerMax, height: centerSize.height)
        )
    }
}
