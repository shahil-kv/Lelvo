import SwiftUI
import Photos
import MapKit
import LelvoCore

/// Pre-computed sections for the Collections tab, owned by `RootView` so switching to Collections never pops in
/// sections after the tab appears.
@MainActor
final class CollectionsModel: ObservableObject {
    @Published private(set) var content = AlbumsView.Content()
    private var albumTree: [AlbumTreeNode] = []
    private var smartTypes: [(title: String, symbol: String, ids: Set<String>)] = []
    /// PhotoKit `.smartAlbumRecentlyAdded` localIdentifiers in newest-saved-first order (AirDrop, downloads, saves).
    private var recentlySavedIds: [String] = []
    private var albumsStale = true
    private var revision = -1
    private var wanted = -1
    private var building = false
    private var forceAgain = false
    private var lastEntries: [GalleryEntry] = []
    private var observers: [NSObjectProtocol] = []

    private static let smartAlbums: [(PHAssetCollectionSubtype, String, String)] = [
        (.smartAlbumSelfPortraits, "Selfies", "person.crop.square"),
        (.smartAlbumDepthEffect, "Portrait", "cube"),
        (.smartAlbumPanoramas, "Panoramas", "pano"),
        (.smartAlbumTimelapses, "Time-lapse", "timelapse"),
        (.smartAlbumSlomoVideos, "Slo-mo", "slowmo"),
        (.smartAlbumBursts, "Bursts", "square.stack.3d.down.right"),
        (.smartAlbumScreenshots, "Screenshots", "camera.viewfinder"),
        (.smartAlbumScreenRecordings, "Screen Recordings", "record.circle"),
        (.smartAlbumAnimated, "Animated", "square.stack.3d.forward.dottedline"),
        (.smartAlbumRAW, "RAW", "r.square")
    ]

    init() {
        for name in [Notification.Name.photoLibraryChanged, .albumsChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.albumsStale = true
                    guard self.revision >= 0 else { return }
                    await self.refresh(entries: self.lastEntries, revision: self.wanted, force: true)
                }
            })
        }
        // Documents and Receipts comes from search's photo facts; refresh as newly restored photos are read.
        observers.append(NotificationCenter.default.addObserver(forName: SearchService.didIndex, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.revision >= 0 else { return }
                await self.refresh(entries: self.lastEntries, revision: self.wanted, force: true)
            }
        })
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func refresh(entries: [GalleryEntry], revision: Int, force: Bool = false) async {
        guard force || revision != self.revision || albumsStale else { return }
        lastEntries = entries
        wanted = revision
        if force { forceAgain = true }
        guard !building else { return }
        building = true
        defer { building = false }
        while true {
            let rev = wanted
            let entries = lastEntries
            let reloadAlbums = albumsStale
            albumsStale = false
            forceAgain = false
            if reloadAlbums {
                let types = Self.smartAlbums
                let (loadedTree, smart, recentIds) = await Task.detached(priority: .utility) { () -> ([AlbumTreeNode], [(title: String, symbol: String, ids: Set<String>)], [String]) in
                    let tree = PhotoLibraryService.fetchAlbumTree()
                    var smart: [(title: String, symbol: String, ids: Set<String>)] = []
                    var recentIds: [String] = []
                    if PhotoLibraryService.hasAccess {
                        for (subtype, title, symbol) in types {
                            var ids = Set<String>()
                            PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil).enumerateObjects { c, _, _ in
                                PHAsset.fetchAssets(in: c, options: nil).enumerateObjects { a, _, _ in ids.insert(a.localIdentifier) }
                            }
                            if !ids.isEmpty { smart.append((title, symbol, ids)) }
                        }
                        // PhotoKit returns Recently Added oldest-saved → newest-saved; reverse so newest AirDropped/saved is first.
                        var ascending: [String] = []
                        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRecentlyAdded, options: nil).enumerateObjects { c, _, _ in
                            PHAsset.fetchAssets(in: c, options: nil).enumerateObjects { a, _, _ in ascending.append(a.localIdentifier) }
                        }
                        recentIds = ascending.reversed()
                    }
                    return (tree, smart, recentIds)
                }.value
                self.albumTree = loadedTree
                self.smartTypes = smart
                self.recentlySavedIds = recentIds
            }
            let albumTree = self.albumTree, smartTypes = self.smartTypes, recentIds = self.recentlySavedIds
            let savedOrder = Prefs.albumOrder
            let savedCovers = Prefs.albumCovers
            let store = AppEnvironment.shared.store
            let computed = await Task.detached(priority: .utility) {
                Self.compute(entries: entries, albumTree: albumTree, smartTypes: smartTypes, recentlySavedIds: recentIds,
                             savedOrder: savedOrder, savedCovers: savedCovers, store: store)
            }.value
            self.revision = rev
            self.content = computed
            guard forceAgain || albumsStale || wanted != rev else { return }
        }
    }

    nonisolated private static func compute(
        entries: [GalleryEntry],
        albumTree: [AlbumTreeNode],
        smartTypes: [(title: String, symbol: String, ids: Set<String>)],
        recentlySavedIds: [String],
        savedOrder: [String],
        savedCovers: [String: String],
        store: LibraryStore
    ) -> AlbumsView.Content {
        var c = AlbumsView.Content()
        // Every album and folder, as Photos shows them: also empty ones (just made) and ones that so far hold only
        // items in the Telegram/Drive library. Normalized via `MetaLog.albumName` so trailing spaces don't duplicate.
        let cloudNames = Set(entries.compactMap(\.item).flatMap { $0.albums ?? [] })
        let mergedTree = AlbumFolderTree.mergingCloudAlbums(cloudNames, into: albumTree)
        let all = AlbumFolderTree.allAlbums(in: mergedTree)

        // Reverse indexes so every album (including nested folder albums), smart album and media type is counted in
        // one O(N) pass over `entries`.
        var assetToAlbums: [String: [Int]] = [:]
        var pathToAlbums: [String: [Int]] = [:]
        for (i, album) in all.enumerated() {
            let normPath = MetaLog.albumName(album.path) ?? album.path
            pathToAlbums[normPath, default: []].append(i)
            for id in album.localIds { assetToAlbums[id, default: []].append(i) }
        }
        var assetToSmart: [String: [Int]] = [:]
        var titleToSmart: [String: Int] = [:]
        for (i, s) in smartTypes.enumerated() {
            titleToSmart[s.title] = i
            for id in s.ids { assetToSmart[id, default: []].append(i) }
        }
        let documents = Set(((try? store.photoFacts()) ?? [:]).filter(\.value.utility).keys)

        var albumCounts = Array(repeating: 0, count: all.count)
        var albumCovers = Array<GalleryEntry?>(repeating: nil, count: all.count)
        var customAlbumCovers = Array<GalleryEntry?>(repeating: nil, count: all.count)
        let wantedAlbumCovers: [String?] = all.map {
            savedCovers["\(AlbumsView.userAlbumSymbol)|\($0.title)|\($0.id)"]
                ?? savedCovers["\(AlbumsView.userAlbumSymbol)|\($0.title)"]
        }
        var smartCounts = Array(repeating: 0, count: smartTypes.count)
        var smartCovers = Array<GalleryEntry?>(repeating: nil, count: smartTypes.count)
        var customSmartCovers = Array<GalleryEntry?>(repeating: nil, count: smartTypes.count)
        let wantedSmartCovers: [String?] = smartTypes.map { savedCovers["\($0.symbol)|\($0.title)"] }
        var favCount = 0, videoCount = 0, liveCount = 0, inCloudCount = 0, cloudCount = 0, notBackedCount = 0, docCount = 0
        var favCover: GalleryEntry?, customFavCover: GalleryEntry?, videoCover: GalleryEntry?, liveCover: GalleryEntry?, inCloudCover: GalleryEntry?, cloudCover: GalleryEntry?, notBackedCover: GalleryEntry?, docCover: GalleryEntry?
        let wantedFavCover = savedCovers["heart|\(GalleryFilter.favorites.title)"]
        var notInAlbumIds = Set<String>()
        var notInAlbumCover: GalleryEntry?

        func matchesCover(_ entry: GalleryEntry, _ wanted: String) -> Bool {
            entry.id == wanted || entry.item?.id == wanted || entry.asset?.localIdentifier == wanted
        }

        let calendar = Calendar.current
        var days: [(Date, [GalleryEntry])] = []
        var daysDone = false

        for e in entries {
            if !daysDone, let d = e.date {
                let day = calendar.startOfDay(for: d)
                if let last = days.last, last.0 == day {
                    days[days.count - 1].1.append(e)
                } else if days.count < 10 {
                    days.append((day, [e]))
                } else {
                    daysDone = true
                }
            }
            if e.asset?.isFavorite == true || e.item?.favorite == true {
                favCount += 1; if favCover == nil { favCover = e }
                if let wantedFavCover, customFavCover == nil, matchesCover(e, wantedFavCover) { customFavCover = e }
            }
            if e.isVideo {
                videoCount += 1; if videoCover == nil { videoCover = e }
            }
            if e.isLive {
                liveCount += 1; if liveCover == nil { liveCover = e }
            }
            if e.badge == .backedUp || e.badge == .cloudOnly {
                inCloudCount += 1; if inCloudCover == nil { inCloudCover = e }
            }
            if e.isCloudOnly {
                cloudCount += 1; if cloudCover == nil { cloudCover = e }
            }
            if [.phoneOnly, .waiting, .failed].contains(e.badge) {
                notBackedCount += 1; if notBackedCover == nil { notBackedCover = e }
            }
            if documents.contains(e.id) {
                docCount += 1; if docCover == nil { docCover = e }
            }
            // Newest first, so this stops at the first photo with a place; 0,0 is a missing location.
            if c.mapCenter == nil {
                if let l = e.asset?.location?.coordinate, l.latitude != 0 || l.longitude != 0 {
                    c.mapCenter = (l.latitude, l.longitude)
                } else if let item = e.item, let lat = item.latitude, let lon = item.longitude, lat != 0 || lon != 0 {
                    c.mapCenter = (lat, lon)
                }
            }
            var matchedAlbums = Set<Int>()
            if let localId = e.asset?.localIdentifier, let idxs = assetToAlbums[localId] {
                matchedAlbums.formUnion(idxs)
            }
            if let itemAlbums = e.item?.albums {
                for name in itemAlbums {
                    if let idxs = pathToAlbums[MetaLog.albumName(name) ?? name] { matchedAlbums.formUnion(idxs) }
                }
            }
            for idx in matchedAlbums {
                albumCounts[idx] += 1; if albumCovers[idx] == nil { albumCovers[idx] = e }
                if let wanted = wantedAlbumCovers[idx], customAlbumCovers[idx] == nil, matchesCover(e, wanted) {
                    customAlbumCovers[idx] = e
                }
            }
            if matchedAlbums.isEmpty {
                notInAlbumIds.insert(e.id)
                if notInAlbumCover == nil { notInAlbumCover = e }
            }
            var matchedSmart = Set<Int>()
            if let localId = e.asset?.localIdentifier, let idxs = assetToSmart[localId] {
                matchedSmart.formUnion(idxs)
            }
            if let itemAlbums = e.item?.albums {
                for name in itemAlbums {
                    if let idx = titleToSmart[name] { matchedSmart.insert(idx) }
                }
            }
            for idx in matchedSmart {
                smartCounts[idx] += 1; if smartCovers[idx] == nil { smartCovers[idx] = e }
                if let wanted = wantedSmartCovers[idx], customSmartCovers[idx] == nil, matchesCover(e, wanted) {
                    customSmartCovers[idx] = e
                }
            }
        }

        let dayTitle = DateFormatter()
        dayTitle.setLocalizedDateFormatFromTemplate("EEEdMMM")
        c.days = days.map { day, list in
            let title = calendar.isDateInToday(day) ? "Today" : (calendar.isDateInYesterday(day) ? "Yesterday" : dayTitle.string(from: day))
            return .init(filter: .matching(title: title, ids: Set(list.map(\.id))), symbol: "calendar", count: list.count, cover: list.first)
        }
        func makeRow(_ f: GalleryFilter, _ symbol: String, count: Int, cover: GalleryEntry?) -> AlbumsView.Content.Row? {
            count == 0 ? nil : .init(filter: f, symbol: symbol, count: count, cover: cover)
        }
        // Like Photos: Favorites and Screenshots first, then every album, including the ones apps make (WhatsApp,
        // Instagram, Snapchat…). Custom order (if set) overrides the default ordering.
        let pinned = ["Screenshots"]
        var albumRows: [AlbumsView.Content.Row?] = [makeRow(.favorites, "heart", count: favCount, cover: customFavCover ?? favCover)]
        for (i, s) in smartTypes.enumerated() where pinned.contains(s.title) {
            albumRows.append(makeRow(.album(title: s.title, localIds: s.ids), s.symbol, count: smartCounts[i], cover: customSmartCovers[i] ?? smartCovers[i]))
        }
        var albumRowById: [String: AlbumsView.Content.Row] = [:]
        var coverByAlbumId: [String: GalleryEntry] = [:]
        albumRowById.reserveCapacity(all.count)
        for (i, album) in all.enumerated() {
            let filter = GalleryFilter.album(title: album.title, localIds: album.localIds, cloudKey: album.path, albumId: album.id)
            let cover = customAlbumCovers[i] ?? albumCovers[i]
            if let cover { coverByAlbumId[album.id] = cover }
            albumRowById[album.id] = .init(filter: filter, symbol: AlbumsView.userAlbumSymbol, count: albumCounts[i], cover: cover, nodeId: album.id, cloudKey: album.path)
        }

        func buildRows(from nodes: [AlbumTreeNode]) -> [AlbumsView.Content.Row] {
            nodes.compactMap { node in
                switch node {
                case .album(let id, _, _):
                    return albumRowById[id]
                case .folder(let id, let title, let children):
                    let childRows = buildRows(from: children)
                    guard !childRows.isEmpty else { return nil }
                    let nestedCount = AlbumFolderTree.albumCount(in: children)
                    let cover = AlbumFolderTree.firstCover(in: children, coversByAlbumId: coverByAlbumId)
                    return .init(filter: .album(title: title, localIds: []), symbol: AlbumsView.folderSymbol,
                                 count: nestedCount, cover: cover, nodeId: id, folderChildren: childRows)
                }
            }
        }
        albumRows += buildRows(from: mergedTree)
        let defaultAlbums = albumRows.compactMap { $0 }
        if savedOrder.isEmpty {
            c.albums = defaultAlbums
        } else {
            let byId = Dictionary(uniqueKeysWithValues: defaultAlbums.map { ($0.id, $0) })
            var ordered = savedOrder.compactMap { byId[$0] }
            let placed = Set(ordered.map(\.id))
            ordered += defaultAlbums.filter { !placed.contains($0.id) }
            c.albums = ordered
        }
        var media: [AlbumsView.Content.Row?] = [
            makeRow(.videos, "video", count: videoCount, cover: videoCover),
            makeRow(.livePhotos, "livephoto", count: liveCount, cover: liveCover)
        ]
        for (i, s) in smartTypes.enumerated() where !pinned.contains(s.title) {
            media.append(makeRow(.album(title: s.title, localIds: s.ids), s.symbol, count: smartCounts[i], cover: smartCovers[i]))
        }
        c.cloud = [
            makeRow(.inCloud, "checkmark.icloud", count: inCloudCount, cover: inCloudCover),
            makeRow(.cloudOnly, "icloud", count: cloudCount, cover: cloudCover),
            makeRow(.notBackedUp, "icloud.slash", count: notBackedCount, cover: notBackedCover)
        ].compactMap { $0 }
        c.media = media.compactMap { $0 }
        c.documents = makeRow(.matching(title: "Documents and Receipts", ids: documents), "doc.text", count: docCount, cover: docCover)
        c.notInAlbum = makeRow(.matching(title: "Not in an album", ids: notInAlbumIds), "rectangle.stack.badge.minus", count: notInAlbumIds.count, cover: notInAlbumCover)
        if !recentlySavedIds.isEmpty {
            var entryByLocalId: [String: GalleryEntry] = [:]
            entryByLocalId.reserveCapacity(entries.count)
            for e in entries {
                if let localId = e.asset?.localIdentifier { entryByLocalId[localId] = e }
            }
            let ordered = recentlySavedIds.filter { entryByLocalId[$0] != nil }
            if let firstId = ordered.first {
                c.recentlySaved = AlbumsView.Content.Row(
                    filter: .recentlySaved(localIds: ordered),
                    symbol: "square.and.arrow.down.fill",
                    count: ordered.count,
                    cover: entryByLocalId[firstId]
                )
            }
        }
        c.trashed = GalleryActions.trashedItems().count
        return c
    }
}

/// The Collections tab, laid out like Photos' Collections in iOS 18: pinned shortcuts, Memories (trips included) as large
/// cards, Recent Days as a row of covers, then albums, a map of places, media types and utilities. Long sections show
/// their first few with See All. Everything shown is counted once per library change, off the main thread, never while
/// drawing; albums are read from Photos once, then again only when its library changes.
struct AlbumsView: View {
    nonisolated static let userAlbumSymbol = "photo.on.rectangle"
    nonisolated static let folderSymbol = "folder"
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var memories: MemoriesModel
    @EnvironmentObject private var collections: CollectionsModel
    @State private var playing: MemoriesModel.Card?
    @State private var showingAll: MemoriesModel.Card?
    @State private var reorderingAlbums = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Each section shows this many first; Show More or See All opens the rest.
    private static let shown = 4
    private static let shownMemories = 6

    private var content: Content { collections.content }

    /// What the sections show, computed together.
    struct Content {
        struct Row: Identifiable {
            let filter: GalleryFilter
            let symbol: String
            let count: Int
            let cover: GalleryEntry?
            var nodeId: String? = nil
            var cloudKey: String? = nil
            /// Non-nil for Apple Photos folders containing nested folders/albums.
            var folderChildren: [Row]? = nil
            /// Kind and title (plus PhotoKit id for folders/albums when titles collide across folders).
            var id: String { "\(symbol)|\(filter.title)\(nodeId.map { "|\($0)" } ?? "")" }
            /// Legacy cover key (`symbol|title`) kept as a read fallback for covers saved before 1.5.3.
            var legacyCoverKey: String { "\(symbol)|\(filter.title)" }
            var isFolder: Bool { folderChildren != nil }
        }
        var cloud: [Row] = []
        var days: [Row] = []
        var albums: [Row] = []
        var media: [Row] = []
        var documents: Row?
        var notInAlbum: Row?
        var recentlySaved: Row?
        var trashed = 0
        /// The newest photo with a location, for the map preview: (latitude, longitude).
        var mapCenter: (Double, Double)?
        var videos: Row? { media.first { $0.filter == .videos } }
        var favorites: Row? { albums.first { $0.filter == .favorites } }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    pinnedRow
                    if !memories.cards.isEmpty { memoriesRow }
                    if !content.days.isEmpty { coverRow("Recent Days", rows: content.days) }
                    if !content.albums.isEmpty { albumsSection }
                    placesSection
                    if !content.media.isEmpty { mediaSection }
                    if app.onboardingComplete || ProStore.offered || content.documents != nil || content.notInAlbum != nil {
                        groupedSection("Utilities") {
                            if ProStore.offered {
                                if app.onboardingComplete {
                                    linkRow("Locked Folder", symbol: "lock.fill", pro: true) {
                                        LockedFolderView()
                                    }
                                    Divider().padding(.leading, 52)
                                }
                                linkRow("Smart Cleanup", symbol: "wand.and.stars", pro: true) { DuplicatesView() }
                            }
                            if let notInAlbum = content.notInAlbum {
                                if ProStore.offered { Divider().padding(.leading, 52) }
                                linkRow(notInAlbum.filter.title, symbol: notInAlbum.symbol, count: notInAlbum.count) {
                                    GalleryView(filter: notInAlbum.filter, embedInNavigation: false)
                                }
                            }
                            if let docs = content.documents {
                                if ProStore.offered || content.notInAlbum != nil { Divider().padding(.leading, 52) }
                                linkRow(docs.filter.title, symbol: docs.symbol, count: docs.count) { GalleryView(filter: docs.filter, embedInNavigation: false) }
                            }
                            if app.onboardingComplete {
                                if ProStore.offered || content.notInAlbum != nil || content.documents != nil { Divider().padding(.leading, 52) }
                                linkRow("Largest files", symbol: "internaldrive") { LargestFilesView() }
                                Divider().padding(.leading, 52)
                                linkRow("Recently Deleted", symbol: "trash", count: content.trashed) { RecentlyDeletedView() }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .navigationTitle("Collections")
            .settingsButton()
            .fullScreenCover(item: $playing) { card in
                MemoryStoryView(
                    cards: memories.cards,
                    start: memories.cards.firstIndex(of: card) ?? 0,
                    entriesFor: { c in c.memory.ids.compactMap { memories.entries[$0] } },
                    onClose: { playing = nil },
                    showAll: { current in
                        playing = nil
                        showingAll = current
                    }
                )
            }
            .navigationDestination(item: $showingAll) { card in
                GalleryView(filter: .matching(title: card.title, ids: Set(card.memory.allIds)), embedInNavigation: false, showsAlbumHeader: true)
            }
            .sheet(isPresented: $reorderingAlbums) {
                ReorderAlbumsSheet(albums: content.albums)
            }
        }
    }

    // MARK: - Sections

    private func sectionHeader<Destination: View>(_ title: String, seeAll: (() -> Destination)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            if let seeAll { NavigationLink("See All", destination: seeAll) }
        }
    }

    /// Shortcuts to what people open most, like Photos' pinned collections: Favorites, Recently Saved, Videos and
    /// Recently Deleted, each one tap away. (Map sits directly in the full-width Places card below.)
    private var pinnedRow: some View {
        let count = app.onboardingComplete ? 4 : 3
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 2 : count)
        return LazyVGrid(columns: columns, spacing: 12) {
            pinnedTile("Favorites", symbol: "heart.fill", cover: content.favorites?.cover) {
                GalleryView(filter: .favorites, embedInNavigation: false, showsAlbumHeader: true)
            }
            pinnedTile("Recently Saved", symbol: "square.and.arrow.down.fill", cover: content.recentlySaved?.cover) {
                GalleryView(filter: content.recentlySaved?.filter ?? .recentlySaved(localIds: []), embedInNavigation: false)
            }
            pinnedTile("Videos", symbol: "play.fill", cover: content.videos?.cover) {
                GalleryView(filter: .videos, embedInNavigation: false)
            }
            if app.onboardingComplete {
                pinnedTile("Recently Deleted", symbol: "trash.fill", cover: nil) { RecentlyDeletedView() }
            }
        }
    }

    private func pinnedTile<Destination: View>(_ title: String, symbol: String, cover: GalleryEntry?,
                                               @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            VStack(spacing: 6) {
                SuggestionCover(entry: cover, symbol: symbol, points: 90)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        // On a photo the symbol sits on a soft shade; without one it is the tile's own icon.
                        if cover != nil {
                            Color.black.opacity(0.22)
                            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(.white)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TilePressStyle())
        .accessibilityLabel(title)
    }

    /// Memories as large cards that snap into place, the next one peeking in, like Photos and Google Photos; tap plays,
    /// See All lists them.
    private var memoriesRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Memories") { MemoriesView(model: memories) { f in GalleryView(filter: f, embedInNavigation: false) } }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(memories.cards.prefix(Self.shownMemories)) { card in
                        Button { playing = card } label: {
                            MemoryCover(card: card, cover: memories.entries[card.memory.cover], large: true)
                                .overlay(alignment: .topTrailing) {
                                    Image(systemName: "play.fill")
                                        .font(.footnote.weight(.bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 32, height: 32)
                                        .background(.black.opacity(0.35), in: Circle())
                                        .padding(12)
                                        .accessibilityHidden(true)
                                }
                        }
                        .buttonStyle(TilePressStyle())
                        .containerRelativeFrame(.horizontal) { width, _ in (width * 0.8).rounded() }
                        .frame(height: 230)
                        .accessibilityLabel("\(card.title), \(card.subtitle)")
                        .accessibilityHint("Plays the memory")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .padding(.horizontal, -16)
        }
    }

    /// Recent Days, like Photos: a cover per day that opens its photos.
    private func coverRow(_ title: String, rows: [Content.Row]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(title, seeAll: rows.count > Self.shown ? { AllDaysView(rows: rows) } : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(rows.prefix(Self.shown)) { row in
                        NavigationLink { GalleryView(filter: row.filter, embedInNavigation: false) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                AlbumCover(entry: row.cover, symbol: row.symbol).frame(width: 130)
                                Text(row.filter.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                Text(row.count.formatted()).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                            }
                            .frame(width: 130)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(row.filter.title), \(row.count) \(row.count == 1 ? "item" : "items")")
                    }
                }
            }
        }
    }

    /// The first four albums (Favorites and Screenshots first, or custom order); See All opens every one.
    private var albumsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Albums").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if content.albums.count > 1 {
                    Button("Reorder") { reorderingAlbums = true }
                        .font(.subheadline)
                }
                if content.albums.count > Self.shown {
                    NavigationLink("See All") { AllAlbumsView() }
                        .padding(.leading, 8)
                }
            }
            AlbumGrid(albums: Array(content.albums.prefix(Self.shown)), allAlbums: content.albums, onReorder: { reorderingAlbums = true })
        }
    }

    /// The map, as a preview around the newest photo with a place, instead of a plain row.
    private var placesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Places").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            NavigationLink { PhotoMapView { filter in GalleryView(filter: filter, embedInNavigation: false) } } label: {
                MapPreview(center: content.mapCenter)
            }
            .buttonStyle(TilePressStyle())
            .accessibilityLabel("Map")
            .accessibilityHint("Shows your photos on a map")
        }
    }

    /// Cloud backup status right at the top of Collections so users can immediately see what's only in the cloud
    /// (safe on their library, not taking space on this iPhone) and what still needs backing up.
    private var cloudSection: some View {
        groupedSection("Cloud Library") {
            ForEach(Array(content.cloud.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider().padding(.leading, 52) }
                linkRow(row.filter.title, symbol: row.symbol, count: row.count) {
                    GalleryView(filter: row.filter, embedInNavigation: false)
                }
            }
        }
    }

    /// Media types as tiles two across, with title above count so long names and large numbers never wrap or break.
    private var mediaSection: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Media Types").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(content.media) { row in
                    NavigationLink { GalleryView(filter: row.filter, embedInNavigation: false) } label: {
                        HStack(spacing: 9) {
                            Image(systemName: row.symbol)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.tint)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.filter.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                Text(row.count.formatted())
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    }
                    .buttonStyle(TilePressStyle())
                    .accessibilityLabel("\(row.filter.title), \(row.count) \(row.count == 1 ? "item" : "items")")
                }
            }
        }
    }

    private func groupedSection(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content() }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func linkRow<Destination: View>(_ title: String, symbol: String, count: Int? = nil, pro: Bool = false,
                                            @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.body).foregroundStyle(.tint).frame(width: 24)
                Text(title).foregroundStyle(.primary).lineLimit(1)
                if pro { ProBadge() }
                Spacer(minLength: 8)
                if let count {
                    Text(count.formatted())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count.map { "\(title)\(pro ? ", Pro" : ""), \($0) \($0 == 1 ? "item" : "items")" } ?? "\(title)\(pro ? ", Pro" : "")")
    }
}

/// A map snapshot around the newest photo with a place, made by MapKit off the main thread and kept for the session, so
/// coming back to Collections doesn't draw it again.
private struct MapPreview: View {
    let center: (Double, Double)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 8
        c.totalCostLimit = 12 * 1024 * 1024
        return c
    }()
    private static let size = CGSize(width: 400, height: 150)

    private var key: String {
        guard let center else { return "" }
        // A ~10 km step: a new photo nearby keeps the same map.
        return String(format: "%.1f,%.1f,%@", center.0, center.1, scheme == .dark ? "d" : "l")
    }

    var body: some View {
        Color.cardBackground
            .frame(height: Self.size.height)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .overlay {
                            Image(systemName: "mappin.circle.fill")
                                .font(.title)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.brandAccent)
                                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        }
                } else {
                    Image(systemName: "map").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .topTrailing) {
                Label("Map", systemImage: "map")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .task(id: key) { await load() }
    }

    private func load() async {
        guard let center else { image = nil; return }
        if let cached = Self.cache.object(forKey: key as NSString) { image = cached; return }
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: center.0, longitude: center.1),
                                            latitudinalMeters: 60_000, longitudinalMeters: 160_000)
        options.size = Self.size
        options.scale = scale
        options.traitCollection = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        options.pointOfInterestFilter = .excludingAll
        guard let snapshot = try? await MKMapSnapshotter(options: options).start(), !Task.isCancelled else { return }
        Self.cache.setObject(snapshot.image, forKey: key as NSString)
        image = snapshot.image
    }
}

/// Album covers two across, like Photos.
private struct AlbumGrid: View {
    let albums: [AlbumsView.Content.Row]
    let allAlbums: [AlbumsView.Content.Row]
    var onReorder: () -> Void
    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    @State private var deleting: AlbumsView.Content.Row?
    /// Hidden at once after a delete, before the album list is read again.
    @State private var deleted = Set<String>()
    @State private var failure: String?
    @State private var pickingCoverFor: AlbumsView.Content.Row?

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
            ForEach(albums.filter { !deleted.contains($0.id) }) { row in
                NavigationLink {
                    if let children = row.folderChildren {
                        AlbumFolderView(title: row.filter.title, items: children)
                    } else {
                        GalleryView(filter: row.filter, embedInNavigation: false, showsAlbumHeader: true)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        AlbumCover(entry: row.cover, symbol: row.symbol)
                            .overlay(alignment: .topLeading) {
                                if row.isFolder {
                                    Image(systemName: "folder.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .padding(6)
                                        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .padding(8)
                                        .accessibilityHidden(true)
                                }
                            }
                        Text(row.filter.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).padding(.top, 4)
                        Text(row.isFolder ? "\(row.count.formatted()) \(row.count == 1 ? "album" : "albums")" : row.count.formatted())
                            .font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isFolder
                                    ? "\(row.filter.title) folder, \(row.count) \(row.count == 1 ? "album" : "albums")"
                                    : "\(row.filter.title), \(row.count) \(row.count == 1 ? "item" : "items")")
                .contextMenu {
                    if allAlbums.first?.id != row.id {
                        Button { moveToTop(row) } label: { Label("Move to Top", systemImage: "arrow.up.to.line") }
                    }
                    if allAlbums.count > 1 {
                        Button { onReorder() } label: { Label("Reorder Albums", systemImage: "arrow.up.arrow.down") }
                    }
                    if !row.isFolder && row.count > 0 {
                        Button { pickingCoverFor = row } label: { Label("Change Cover", systemImage: "photo.artframe") }
                    }
                    if !row.isFolder && (Prefs.albumCover(for: row.id) != nil || Prefs.albumCover(for: row.legacyCoverKey) != nil) {
                        Button {
                            Prefs.setAlbumCover(nil, for: row.id)
                            Prefs.setAlbumCover(nil, for: row.legacyCoverKey)
                            NotificationCenter.default.post(name: .albumsChanged, object: nil)
                            Haptics.selection()
                        } label: {
                            Label("Reset Cover", systemImage: "arrow.counterclockwise")
                        }
                    }
                    // Only albums people make: not Favorites, folders, or the ones Photos keeps (Screenshots).
                    if row.symbol == AlbumsView.userAlbumSymbol {
                        Divider()
                        Button(role: .destructive) { deleting = row } label: { Label("Delete Album", systemImage: "trash") }
                    }
                }
            }
        }
        .sheet(item: $pickingCoverFor) { row in
            AlbumCoverPickerSheet(row: row)
        }
        .alert("Delete “\(deleting?.filter.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Album", role: .destructive) {
                guard let row = deleting else { return }
                Task { await delete(row) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The album is removed from Photos on this iPhone and from Lelvo on your other devices. The photos stay in your library and \(StorageWords.current.yourLibrary).")
        }
        // A list read again after a delete no longer has the album; one made again with that name must show.
        .onChange(of: albums.map(\.id)) { _, _ in deleted.removeAll() }
        .alert("Couldn't delete the album", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func moveToTop(_ row: AlbumsView.Content.Row) {
        var ids = allAlbums.map(\.id)
        ids.removeAll { $0 == row.id }
        ids.insert(row.id, at: 0)
        Prefs.albumOrder = ids
        NotificationCenter.default.post(name: .albumsChanged, object: nil)
        Haptics.success()
    }

    private func delete(_ row: AlbumsView.Content.Row) async {
        do {
            try await Task.detached {
                try await GalleryActions.deleteAlbum(row.filter.title, localAlbumId: row.nodeId, cloudKey: row.cloudKey)
            }.value
            Haptics.success()
            deleted.insert(row.id)
            Prefs.setAlbumCover(nil, for: row.id)
            if !Prefs.albumOrder.isEmpty {
                Prefs.albumOrder = Prefs.albumOrder.filter { $0 != row.id }
            }
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            // Cancelled in iOS's own confirmation: nothing changed.
        } catch PhotoLibraryError.albumNotDeletable {
            Haptics.error()
            failure = PhotoLibraryError.albumNotDeletable.localizedDescription
        } catch {
            Haptics.error()
            failure = "Photos didn't allow it. Check that Lelvo has full access to your photos, then try again."
        }
    }
}

/// Nested folder contents (an Apple Photos folder containing subfolders and albums).
private struct AlbumFolderView: View {
    let title: String
    let items: [AlbumsView.Content.Row]

    var body: some View {
        ScrollView {
            AlbumGrid(albums: items, allAlbums: [], onReorder: {})
                .padding(16)
        }
        .navigationTitle(title)
    }
}

/// Every album (Collections → Albums → See All).
private struct AllAlbumsView: View {
    @EnvironmentObject private var collections: CollectionsModel
    @State private var reordering = false

    var body: some View {
        ScrollView {
            AlbumGrid(albums: collections.content.albums, allAlbums: collections.content.albums, onReorder: { reordering = true })
                .padding(16)
        }
        .navigationTitle("Albums")
        .toolbar {
            if collections.content.albums.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reorder") { reordering = true }
                }
            }
        }
        .sheet(isPresented: $reordering) {
            ReorderAlbumsSheet(albums: collections.content.albums)
        }
    }
}

/// Drag-to-reorder sheet for album positions in Collections. Uses native `List.onMove` for reliable touch and VoiceOver reordering.
private struct ReorderAlbumsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [AlbumsView.Content.Row]

    init(albums: [AlbumsView.Content.Row]) {
        _rows = State(initialValue: albums)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(rows) { row in
                    HStack(spacing: 12) {
                        AlbumCover(entry: row.cover, symbol: row.symbol)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.filter.title).font(.body.weight(.medium)).lineLimit(1)
                            Text(row.count.formatted()).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                .onMove { from, to in
                    rows.move(fromOffsets: from, toOffset: to)
                    Prefs.albumOrder = rows.map(\.id)
                    NotificationCenter.default.post(name: .albumsChanged, object: nil)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder Albums")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !Prefs.albumOrder.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Reset") {
                            Prefs.albumOrder = []
                            NotificationCenter.default.post(name: .albumsChanged, object: nil)
                            Haptics.selection()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}

/// Picks any photo in an album as its custom cover.
private struct AlbumCoverPickerSheet: View {
    let row: AlbumsView.Content.Row
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var gallery: GalleryModel
    @State private var entries: [GalleryEntry] = []
    private let columns = [GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2)]

    private var currentCoverKey: String? { Prefs.albumCover(for: row.id) ?? Prefs.albumCover(for: row.legacyCoverKey) }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(entries) { entry in
                        let selected = currentCoverKey.map { entry.id == $0 || entry.item?.id == $0 || entry.asset?.localIdentifier == $0 } ?? false
                        Button {
                            Prefs.setAlbumCover(entry.item?.id ?? entry.id, for: row.id)
                            NotificationCenter.default.post(name: .albumsChanged, object: nil)
                            Haptics.success()
                            dismiss()
                        } label: {
                            AlbumCover(entry: entry, symbol: row.symbol)
                                .clipShape(Rectangle())
                                .overlay(alignment: .bottomTrailing) {
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(.white, Color.brandAccent)
                                            .padding(6)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Choose Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if currentCoverKey != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Reset") {
                            Prefs.setAlbumCover(nil, for: row.id)
                            Prefs.setAlbumCover(nil, for: row.legacyCoverKey)
                            NotificationCenter.default.post(name: .albumsChanged, object: nil)
                            Haptics.selection()
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task(id: gallery.revision) {
                let source = gallery.entries
                let filter = row.filter
                entries = await Task.detached(priority: .userInitiated) { source.filter { filter.matches($0) } }.value
            }
        }
    }
}

/// Every recent day (Collections → Recent Days → See All).
private struct AllDaysView: View {
    let rows: [AlbumsView.Content.Row]

    var body: some View {
        List(rows) { row in
            NavigationLink { GalleryView(filter: row.filter, embedInNavigation: false) } label: {
                LabeledContent(row.filter.title, value: row.count.formatted())
            }
        }
        .navigationTitle("Recent Days")
    }
}

/// Square cover that always fills its tile (never overflows into neighbours), from the grid's thumbnail cache.
private struct AlbumCover: View {
    let entry: GalleryEntry?
    let symbol: String
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            // clipShape only clips the drawing: a tall screenshot filling the square still took taps above it, so
            // "See All" opened Screenshots. Taps stay inside the square.
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .task(id: entry?.id) {
                guard let entry else { image = nil; return }
                for await img in ThumbnailPipeline.shared.images(for: entry, pixels: 400) { image = img }
            }
    }
}
