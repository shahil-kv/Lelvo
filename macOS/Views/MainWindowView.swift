import SwiftUI
import Photos
import LelvoCore

/// Everything the sidebar can show, in Apple Photos' order.
enum SidebarItem: Hashable {
    case library, favorites, videos, livePhotos
    case notBackedUp, cloudOnly
    case smart(String)
    case album(id: String, title: String)
    case backup, recentlyDeleted, locked
    case search, map, memories, people

    var title: String {
        switch self {
        case .library: return "Library"
        case .favorites: return "Favorites"
        case .videos: return "Videos"
        case .livePhotos: return "Live Photos"
        case .notBackedUp: return "Not Backed Up"
        case .cloudOnly: return "Only in Cloud"
        case .smart(let t), .album(_, let t): return t
        case .backup: return "Backup"
        case .recentlyDeleted: return "Recently Deleted"
        case .locked: return "Locked"
        case .search: return "Search"
        case .map: return "Map"
        case .memories: return "Memories"
        case .people: return "People & Pets"
        }
    }

    /// Albums and Favorites show their dates, Play and Show on Map, like an album page on iPhone.
    var isAlbum: Bool {
        switch self {
        case .album, .favorites: true
        default: false
        }
    }

    var symbol: String {
        switch self {
        case .library: return "photo.on.rectangle"
        case .favorites: return "heart"
        case .videos: return "video"
        case .livePhotos: return "livephoto"
        case .notBackedUp: return "icloud.slash"
        case .cloudOnly: return "icloud"
        case .smart(let t): return MacLibraryIndex.smartAlbums.first { $0.title == t }?.symbol ?? "square.grid.2x2"
        case .album: return "rectangle.stack"
        case .backup: return "arrow.triangle.2.circlepath.icloud"
        case .recentlyDeleted: return "trash"
        case .locked: return "lock.fill"
        case .search: return "magnifyingglass"
        case .map: return "map"
        case .memories: return "photo.on.rectangle.angled"
        case .people: return "person.2"
        }
    }

    var tint: Color {
        switch self {
        case .favorites: return .pink
        case .people: return .purple
        case .notBackedUp: return .orange
        case .backup: return .green
        case .recentlyDeleted: return .secondary
        default: return .accentColor
        }
    }

    static let goMenu: [SidebarItem] = [.library, .favorites, .videos, .notBackedUp, .backup]

    var shortcut: KeyEquivalent {
        switch self {
        case .library: return "1"
        case .favorites: return "2"
        case .videos: return "3"
        case .notBackedUp: return "4"
        default: return "5"
        }
    }
}

/// Albums, Media Types and per-row counts for the sidebar, recomputed off the main thread when the library changes.
@MainActor
final class MacLibraryIndex: ObservableObject {
    struct Album: Identifiable, Hashable {
        let title: String
        let ids: Set<String>
        var id: String { title }
    }

    nonisolated static let smartAlbums: [(subtype: PHAssetCollectionSubtype, title: String, symbol: String)] = [
        (.smartAlbumSelfPortraits, "Selfies", "person.crop.square"),
        (.smartAlbumDepthEffect, "Portrait", "cube"),
        (.smartAlbumPanoramas, "Panoramas", "pano"),
        (.smartAlbumTimelapses, "Time-lapse", "timelapse"),
        (.smartAlbumSlomoVideos, "Slo-mo", "slowmo"),
        (.smartAlbumScreenshots, "Screenshots", "camera.viewfinder"),
        (.smartAlbumScreenRecordings, "Screen Recordings", "record.circle"),
        (.smartAlbumRAW, "RAW", "r.square")
    ]

    @Published private(set) var albumTree: [AlbumTreeNode] = []
    @Published private(set) var smartTypes: [Album] = []
    @Published private(set) var counts: [SidebarItem: Int] = [:]
    private var albumIdsByNodeId: [String: Set<String>] = [:]
    private var albumPathByNodeId: [String: String] = [:]
    private var loadedRevision = -1
    private var lastEntries: [GalleryEntry] = []
    private var rawAlbumTree: [AlbumTreeNode] = []
    private var rawSmartTypes: [Album] = []
    private var albumsStale = true
    private var observers: [NSObjectProtocol] = []

    init() {
        for name in [Notification.Name.photoLibraryChanged, .albumsChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.albumsStale = true
                    guard self.loadedRevision >= 0 else { return }
                    await self.refresh(entries: self.lastEntries, revision: self.loadedRevision)
                }
            })
        }
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func filter(for item: SidebarItem) -> GalleryFilter? {
        switch item {
        case .library, .backup, .recentlyDeleted, .search, .map, .memories, .people: return nil
        case .locked: return .locked
        case .favorites: return .favorites
        case .videos: return .videos
        case .livePhotos: return .livePhotos
        case .notBackedUp: return .notBackedUp
        case .cloudOnly: return .cloudOnly
        case .smart(let t): return .album(title: t, localIds: smartTypes.first { $0.title == t }?.ids ?? [])
        case .album(let id, let t): return .album(title: t, localIds: albumIdsByNodeId[id] ?? [], cloudKey: albumPathByNodeId[id], albumId: id)
        }
    }

    func refresh(entries: [GalleryEntry], revision: Int) async {
        guard revision != loadedRevision || albumsStale else { return }
        lastEntries = entries
        loadedRevision = revision
        let reloadAlbums = albumsStale
        albumsStale = false
        if reloadAlbums {
            let smart = Self.smartAlbums
            let (loadedTree, loadedSmart) = await Task.detached(priority: .utility) { () -> ([AlbumTreeNode], [Album]) in
                let tree = PhotoLibraryService.fetchAlbumTree()
                var types: [Album] = []
                if PhotoLibraryService.hasAccess {
                    for (subtype, title, _) in smart {
                        var ids = Set<String>()
                        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil).enumerateObjects { c, _, _ in
                            PHAsset.fetchAssets(in: c, options: nil).enumerateObjects { a, _, _ in ids.insert(a.localIdentifier) }
                        }
                        if !ids.isEmpty { types.append(Album(title: title, ids: ids)) }
                    }
                }
                return (tree, types)
            }.value
            self.rawAlbumTree = loadedTree
            self.rawSmartTypes = loadedSmart
        }

        let baseTree = self.rawAlbumTree
        let smartTypes = self.rawSmartTypes
        // Single O(N) pass over `entries` for every sidebar count (including nested folder albums).
        let (prunedTree, idsByNode, pathsByNode, counts) = await Task.detached(priority: .utility) { () -> ([AlbumTreeNode], [String: Set<String>], [String: String], [SidebarItem: Int]) in
            let cloudNames = Set(entries.compactMap(\.item).flatMap { $0.albums ?? [] })
            let mergedTree = AlbumFolderTree.mergingCloudAlbums(cloudNames, into: baseTree)
            let leaves = AlbumFolderTree.allAlbums(in: mergedTree)

            var assetToAlbums: [String: [Int]] = [:]
            var pathToAlbums: [String: [Int]] = [:]
            var idsByNode: [String: Set<String>] = [:]
            var pathsByNode: [String: String] = [:]
            idsByNode.reserveCapacity(leaves.count)
            pathsByNode.reserveCapacity(leaves.count)
            for (i, a) in leaves.enumerated() {
                idsByNode[a.id] = a.localIds
                pathsByNode[a.id] = a.path
                let normPath = MetaLog.albumName(a.path) ?? a.path
                pathToAlbums[normPath, default: []].append(i)
                for id in a.localIds { assetToAlbums[id, default: []].append(i) }
            }
            var assetToSmart: [String: [Int]] = [:]
            var titleToSmart: [String: Int] = [:]
            for (i, s) in smartTypes.enumerated() {
                titleToSmart[s.title] = i
                for id in s.ids { assetToSmart[id, default: []].append(i) }
            }
            var albumCounts = Array(repeating: 0, count: leaves.count)
            var smartCounts = Array(repeating: 0, count: smartTypes.count)
            var fav = 0, videos = 0, live = 0, notBacked = 0, cloudOnly = 0
            for e in entries {
                if e.asset?.isFavorite == true || e.item?.favorite == true { fav += 1 }
                if e.isVideo { videos += 1 }
                if e.isLive { live += 1 }
                if [.phoneOnly, .waiting, .failed].contains(e.badge) { notBacked += 1 }
                if e.isCloudOnly { cloudOnly += 1 }
                var matchedAlbums = Set<Int>()
                if let localId = e.asset?.localIdentifier, let idxs = assetToAlbums[localId] { matchedAlbums.formUnion(idxs) }
                if let itemAlbums = e.item?.albums {
                    for name in itemAlbums {
                        if let idxs = pathToAlbums[MetaLog.albumName(name) ?? name] { matchedAlbums.formUnion(idxs) }
                    }
                }
                for idx in matchedAlbums { albumCounts[idx] += 1 }
                var matchedSmart = Set<Int>()
                if let localId = e.asset?.localIdentifier, let idxs = assetToSmart[localId] { matchedSmart.formUnion(idxs) }
                if let itemAlbums = e.item?.albums {
                    for name in itemAlbums { if let idx = titleToSmart[name] { matchedSmart.insert(idx) } }
                }
                for idx in matchedSmart { smartCounts[idx] += 1 }
            }
            var out: [SidebarItem: Int] = [
                .library: entries.count,
                .favorites: fav,
                .videos: videos,
                .livePhotos: live,
                .notBackedUp: notBacked,
                .cloudOnly: cloudOnly
            ]
            var countsByAlbumId: [String: Int] = [:]
            countsByAlbumId.reserveCapacity(leaves.count)
            for (i, s) in smartTypes.enumerated() { out[.smart(s.title)] = smartCounts[i] }
            for (i, a) in leaves.enumerated() {
                countsByAlbumId[a.id] = albumCounts[i]
                out[.album(id: a.id, title: a.title)] = albumCounts[i]
            }
            let pruned = AlbumFolderTree.pruning(mergedTree, albumCounts: countsByAlbumId, keepEmptyAlbums: false)
            return (pruned, idsByNode, pathsByNode, out)
        }.value
        self.albumTree = prunedTree
        self.albumIdsByNodeId = idsByNode
        self.albumPathByNodeId = pathsByNode
        self.smartTypes = smartTypes
        self.counts = counts
    }
}

struct MainWindowView: View {
    @EnvironmentObject private var navigation: MacNavigation
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var activity: BackupActivity
    /// Telegram was picked in the chooser; its sign-in opens once the chooser sheet has gone.
    @State private var signInAfterChooser = false
    @StateObject private var gallery = GalleryModel()
    @StateObject private var index = MacLibraryIndex()
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @StateObject private var memories = MemoriesModel()
    @StateObject private var search = SearchModel()
    @AppStorage("backupCardDismissed") private var backupCardDismissed = false
    @ObservedObject private var updater = MacUpdateChecker.shared

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacSidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if let available = updater.bannerUpdate {
                    MacUpdateBanner(
                        update: available,
                        phase: updater.installPhase,
                        onUpdate: { updater.installUpdate() },
                        onCancel: { updater.cancelInstall() },
                        onManualDownload: { updater.openDownload() },
                        onDismiss: { updater.dismissBanner() }
                    )
                    Divider()
                }
                detail
            }
        }
        .environmentObject(gallery)
        .environmentObject(index)
        .environmentObject(search)
        .frame(minWidth: 900, minHeight: 600)
        .task {
            if !gallery.loaded { await gallery.reload() }
            await updater.checkIfDue()
        }
        .onChange(of: navigation.selection, initial: true) { _, sel in
            gallery.setTimelineVisible(sel != .backup)
        }
        .onChange(of: activity.isRunning || activity.isStarting, initial: true) { _, busy in
            gallery.setBackupActive(busy)
        }
        .onChange(of: gallery.lockedRevision) { _, _ in
            guard gallery.loaded else { return }
            let entries = gallery.entries, rev = gallery.revision
            search.update(entries: entries)
            Task {
                async let idx: Void = index.refresh(entries: entries, revision: rev)
                async let mem: Void = memories.refresh(entries: entries, revision: rev)
                _ = await (idx, mem)
            }
        }
        .task(id: MacDerivedRefreshKey(revision: gallery.revision, selection: navigation.selection, backupActive: activity.isRunning || activity.isStarting)) {
            let entries = gallery.entries, rev = gallery.revision
            let busy = activity.isRunning || activity.isStarting
            let selection = navigation.selection
            let refreshIndex = !busy || selection != .backup
            // Only build Search's inverted index on Search, and Memories on Memories (matching iOS RootView)
            // so scrolling the main Library never competes with background index/memory rebuilds.
            let refreshSearch = gallery.loaded && selection == .search
            let refreshMemories = gallery.loaded && selection == .memories
            if refreshSearch { search.update(entries: entries) }
            async let idx: Void = refreshIndex ? index.refresh(entries: entries, revision: rev) : ()
            async let mem: Void = refreshMemories ? memories.refresh(entries: entries, revision: rev) : ()
            _ = await (idx, mem)
        }
        .sheet(isPresented: $model.showStorageChooser, onDismiss: {
            if signInAfterChooser { signInAfterChooser = false; model.turningOnBackup = true }
        }) {
            StorageChooserSheet { kind in
                model.chosenStorage = kind
                signInAfterChooser = kind == .telegram || kind == .drive
                model.showStorageChooser = false
            }
        }
        .sheet(isPresented: $model.turningOnBackup) {
            OnboardingView(signInOnly: true) { model.turningOnBackup = false }
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 640)
        }
    }

    private struct MacDerivedRefreshKey: Equatable {
        let revision: Int
        let selection: SidebarItem?
        let backupActive: Bool
    }

    @ViewBuilder private var detail: some View {
        switch navigation.selection ?? .library {
        case .backup:
            NavigationStack {
                if model.onboardingComplete { MacBackupView() } else { MacNoStorageBackupView() }
            }
            .toastHost()
        case .recentlyDeleted:
            NavigationStack { RecentlyDeletedView() }
        case .locked:
            NavigationStack {
                LockedFolderGate {
                    MacGalleryView(item: .locked, filter: .locked)
                }
            }
        case .search:
            MacSearchView()
        case .map:
            NavigationStack { PhotoMapView { filter in MacGalleryView(item: .map, filter: filter) } }
        case .memories:
            NavigationStack { MemoriesView(model: memories) { filter in MacGalleryView(item: .memories, filter: filter) } }
        case .people:
            NavigationStack { PeopleView() }
        case let item:
            // Above the grid, not an inset: the grid is an AppKit collection view and would scroll under it.
            VStack(spacing: 0) {
                if !model.onboardingComplete && !backupCardDismissed && item == .library {
                    TurnOnBackupCard(onDismiss: { withAnimation { backupCardDismissed = true } }) {
                        model.showStorageChooser = true
                    }
                    .padding(.horizontal, DS.Spacing.md)
                    .padding(.vertical, DS.Spacing.sm)
                    Divider()
                }
                MacGalleryView(item: item, filter: index.filter(for: item))
                    .id(item)
            }
        }
    }
}

// MARK: - Sidebar

struct MacSidebar: View {
    @EnvironmentObject private var navigation: MacNavigation
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var index: MacLibraryIndex
    @EnvironmentObject private var activity: BackupActivity
    @ObservedObject private var plus = PlusStore.shared
    @AppStorage(Prefs.Key.hideLockedFolderEntry) private var hideLockedFolderEntry = false
    @State private var albumsExpanded = true
    @State private var typesExpanded = true

    var body: some View {
        List(selection: $navigation.selection) {
            Section("Photos") {
                row(.library)
                row(.memories)
                row(.search)
                row(.map)
                if PlusStore.offered && PlusReleaseFlags.people { row(.people) }
                row(.favorites)
                row(.videos)
                row(.livePhotos)
            }
            Section(StorageWords.current.kind.map { "\(StorageWords(kind: $0).name) Backup" } ?? "Backup") {
                row(.notBackedUp)
                row(.cloudOnly)
                row(.backup)
                if PlusStore.offered && model.onboardingComplete && !hideLockedFolderEntry { row(.locked) }
                row(.recentlyDeleted)
            }
            if !index.smartTypes.isEmpty {
                Section("Media Types", isExpanded: $typesExpanded) {
                    ForEach(index.smartTypes) { row(.smart($0.title)) }
                }
            }
            if !index.albumTree.isEmpty {
                Section(isExpanded: $albumsExpanded) {
                    MacAlbumTreeRows(nodes: index.albumTree, row: row)
                } header: {
                    Text("Albums")
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarBackupCard()
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
    }

    private func row(_ item: SidebarItem) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(item.title).lineLimit(1)
                if (item == .locked || item == .people) && !plus.isPlus { PlusBadge() }
            }
        } icon: {
            Image(systemName: item.symbol).foregroundStyle(item.tint)
        }
        .badge(badge(for: item))
        .tag(item)
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .backup: return activity.isRunning ? activity.remaining : 0
        case .notBackedUp, .cloudOnly, .favorites: return index.counts[item] ?? 0
        case .locked: return 0
        default: return 0
        }
    }
}

/// Renders Apple Photos' nested folder and album hierarchy inside the macOS sidebar using native disclosure rows.
private struct MacAlbumTreeRows<RowContent: View>: View {
    let nodes: [AlbumTreeNode]
    let row: (SidebarItem) -> RowContent

    var body: some View {
        ForEach(nodes) { node in
            switch node {
            case .folder(_, let title, let children):
                DisclosureGroup {
                    MacAlbumTreeRows(nodes: children, row: row)
                } label: {
                    Label {
                        Text(title).lineLimit(1)
                    } icon: {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                    }
                }
            case .album(let id, let title, _):
                row(.album(id: id, title: title))
            }
        }
    }
}

/// Always-visible backup status at the bottom of the sidebar, like Google Drive's and Photos' sync footer.
struct SidebarBackupCard: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var activity: BackupActivity
    @EnvironmentObject private var navigation: MacNavigation
    @EnvironmentObject private var index: MacLibraryIndex
    @AppStorage(Prefs.Key.backupPaused) private var paused = false
    @State private var hovering = false

    private var notBackedUp: Int { index.counts[.notBackedUp] ?? 0 }

    var body: some View {
        Button { navigation.selection = .backup } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 3)
                    if activity.isRunning {
                        Circle()
                            .trim(from: 0, to: activity.total > 0 ? CGFloat(activity.done) / CGFloat(activity.total) : 0.05)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.easeInOut, value: activity.done)
                    }
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                        .symbolEffect(.pulse, isActive: activity.isRunning)
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .fill(hovering ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .quaternarySystemFill).opacity(0.8))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .motion(Motion.tap, value: hovering)
        .help("Open Backup")
    }

    private var icon: String {
        if !model.onboardingComplete { return "icloud.slash" }
        if activity.isRunning { return "arrow.up" }
        if paused && notBackedUp > 0 { return "pause.fill" }
        return notBackedUp > 0 ? "icloud.slash" : "checkmark"
    }

    private var tint: Color {
        if !model.onboardingComplete { return .secondary }
        if activity.isRunning { return .accentColor }
        if activity.lastSummary?.error != nil { return .orange }
        return notBackedUp > 0 ? .orange : .green
    }

    private var title: String {
        if !model.onboardingComplete { return "Backup off" }
        if activity.isRunning { return "Backing up" }
        if activity.lastSummary?.error != nil { return "Backup stopped" }
        if paused && notBackedUp > 0 { return "Backup paused" }
        return notBackedUp > 0 ? "\(notBackedUp.formatted()) not backed up" : "Backup complete"
    }

    private var subtitle: String {
        if !model.onboardingComplete { return OnboardingCopy.current.backupCardButton }
        if activity.isRunning {
            if let notice = activity.notice { return notice }
            return activity.total > 0 ? "\(activity.remaining.formatted()) left" : "Preparing…"
        }
        if let error = activity.lastSummary?.error { return error }
        if let last = UserDefaults.standard.object(forKey: Prefs.Key.lastBackupAt) as? Date {
            return "Last upload \(Format.relative(last))"
        }
        return "To \(StorageWords.current.yourLibrary)"
    }
}

/// The Backup page while no storage is connected: the one step that starts backup.
struct MacNoStorageBackupView: View {
    @EnvironmentObject private var model: AppModel
    private let copy = OnboardingCopy.current

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                SurfaceCard(padding: DS.Spacing.xl, radius: DS.Radius.xl) {
                    VStack(alignment: .leading, spacing: DS.Spacing.md) {
                        HStack(spacing: DS.Spacing.md) {
                            CatchingMark(status: .idle, width: 64)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(copy.backupCardTitle)
                                    .font(.title2.weight(.semibold))
                                Text(copy.backupCardBody)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: DS.Spacing.md)
                            Button { model.showStorageChooser = true } label: {
                                Text(copy.backupCardButton)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, DS.Spacing.lg)
                                    .padding(.vertical, 8)
                                    .background(DS.ColorToken.brand, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("turnOnBackup")
                        }
                        Divider()
                        Text(copy.noStorageBackupBody)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: 780)
            .padding(DS.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Backup")
    }
}
