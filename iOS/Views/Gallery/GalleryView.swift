import SwiftUI
import ImageIO
import Photos
import PhotosUI
import LelvoCore

struct GalleryView: View {
    var filter: GalleryFilter?
    var embedInNavigation = true
    /// Opened from Collections as an album: its cover, dates and counts above the photos, with Play and Map, like
    /// Ente's album page. Not for search results or the timeline.
    var showsAlbumHeader = false
    /// Reverses chronological order for search results when the user chooses Oldest first.
    var oldestFirst = false

    @EnvironmentObject private var model: GalleryModel
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var restore = RestoreActivity.shared
    @AppStorage(Prefs.Key.gridColumns) private var columns = 4
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var share: ShareItems?
    @State private var busyMessage: String?
    @State private var busyTask: Task<Void, Never>?
    @State private var alert: GalleryAlert?
    @State private var confirmDelete = false
    @State private var addingToAlbum = false
    /// The album this screen shows, when it's one photos can be taken out of (not a smart album such as Videos).
    @State private var removableAlbum: (title: String, localId: String?, cloudKey: String?)?
    @State private var showLegend = false
    @AppStorage("backupCardDismissed") private var backupCardDismissed = false
    @State private var showSaveAll = false
    /// The item showing in the viewer (changes as the user swipes).
    @State private var viewerCurrentId: String?
    /// Per-frame scroll values live here, read only by the date scrubber, so nothing else redraws while scrolling.
    @State private var motion = GridMotion()
    @State private var scrubFraction: CGFloat = 0
    @State private var scrubToken = 0
    @State private var showJumpToDate = false
    /// Bumped when the filtered timeline is recomputed, so the grid knows its data changed.
    @State private var filteredVersion = 0
    @State private var filterReady = false
    /// "Show Selected", like Photos: the items picked when it was tapped. Kept fixed while selecting, so unticking one
    /// doesn't make it jump out of the grid.
    @State private var shown: (entries: [GalleryEntry], sections: [GallerySection])?
    @State private var shownVersion = 0
    /// Bumped on every Show Selected tap, so a slow grouping can't switch it back on after the user turned it off.
    @State private var shownRequest = 0

    @State private var menuFilter: GalleryFilter?
    private var activeFilter: GalleryFilter? { filter ?? menuFilter }

    private var grouping: GalleryModel.Grouping { GalleryModel.Grouping(columns: columns) }
    /// The timeline is already grouped by the model; filtered views (albums, Videos, search results…) are computed
    /// once per library/order change off the main thread instead of on every render.
    private var entries: [GalleryEntry] {
        shown?.entries ?? (activeFilter == nil ? model.entries : filtered.entries)
    }
    private var sections: [GallerySection] {
        shown?.sections ?? (activeFilter == nil ? model.sections : filtered.sections)
    }
    @State private var filtered: (entries: [GalleryEntry], sections: [GallerySection]) = ([], [])
    /// O(1) lookup by entry id so `selectedEntries` never scans a 50k-item library on every render.
    @State private var entryById: [String: GalleryEntry] = [:]
    /// The album header's cover, dates and story; set with the filtered items so the photos never jump down under it.
    @State private var albumFacts: AlbumHeaderFacts?
    /// The header's name has gone under the bar: the bar shows it instead.
    @State private var headerAway = false
    @State private var playingAlbum: MemoriesModel.Card?
    @State private var showingAlbumMap = false

    private struct FilterKey: Equatable { let revision: Int; let grouping: GalleryModel.Grouping; let size: Int; let takenOut: Int; let menu: GalleryFilter?; let oldestFirst: Bool; let selecting: Bool }
    /// Entries taken out of this album here. The album filter holds the Photos ids it opened with, so without this
    /// they would stay on screen until the album is opened again.
    @State private var takenOut: Set<String> = []

    var body: some View {
        if embedInNavigation { NavigationStack { content.settingsButton(hidden: selecting) } } else { content }
    }

    private var content: some View {
        Group {
            if !model.loaded || (activeFilter != nil && !filterReady) {
                LibrarySkeleton(columns: columns)
            } else if entries.isEmpty {
                if let activeFilter {
                    EmptyStateView(
                        systemImage: activeFilter == .inCloud ? "checkmark.icloud" : (activeFilter == .cloudOnly ? "icloud" : (activeFilter == .notBackedUp ? "icloud.slash" : "photo.on.rectangle")),
                        title: "Nothing here yet",
                        message: activeFilter == .inCloud
                            ? "Photos and videos backed up to your cloud library appear here."
                            : (activeFilter == .cloudOnly
                               ? "Photos and videos that are only in your cloud library appear here."
                               : "Items appear here as you take and back up photos.")
                    )
                } else {
                    refreshableEmptyState
                }
            } else {
                grid
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let menuFilter, filter == nil, !selecting {
                    HStack {
                        Button {
                            withAnimation(Motion.tap) { self.menuFilter = nil }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: menuFilter == .inCloud ? "checkmark.icloud.fill" : (menuFilter == .cloudOnly ? "icloud.fill" : (menuFilter == .notBackedUp ? "icloud.slash" : "line.3.horizontal.decrease.circle.fill")))
                                    .font(.footnote.weight(.semibold))
                                Text(menuFilter.title)
                                    .font(.footnote.weight(.semibold))
                                    .lineLimit(1)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(DS.ColorToken.brandSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear \(menuFilter.title) filter")
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(.bar)
                }
                // No storage yet: the photos are this iPhone's, and this is how backup starts (D-008).
                if !app.onboardingComplete && !backupCardDismissed && activeFilter == nil && !selecting {
                    TurnOnBackupCard(onDismiss: { withAnimation { backupCardDismissed = true } }) {
                        app.openStorageChooser()
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
            }
        }
        .navigationTitle(selecting ? selectionTitle : (albumFacts != nil && !headerAway ? "" : (activeFilter?.title ?? "Photos")))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        // Like Photos: entering selection mode hides the tab bar once so picking/unpicking individual items never
        // toggles tab-bar insets and shifts the grid vertically.
        .toolbar(selecting ? .hidden : .visible, for: .tabBar)
        .sheet(isPresented: $showLegend) { HowBackupWorksSheet() }
        .sheet(isPresented: $showSaveAll) {
            NavigationStack {
                SaveAllToPhotosView()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showSaveAll = false } } }
            }
        }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .lockedFolder) }
        .sheet(isPresented: $showJumpToDate) {
            JumpToDateSheet(datesNewestFirst: entries.compactMap(\.date)) { fraction in
                scrubFraction = fraction
                scrubToken += 1
            }
        }
        // Float the selection bar over the grid (instead of `.safeAreaInset(edge: .bottom)`) so selecting or
        // deselecting items never changes the collection view's safe area insets or shifts tiles vertically.
        .overlay(alignment: .bottom) {
            if hasSelection {
                selectionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: hasSelection) { _, picked in if !picked { shown = nil } }
        .overlay {
            if let busyMessage {
                ZStack {
                    Color.black.opacity(0.2).ignoresSafeArea().contentShape(Rectangle())
                    VStack(spacing: 12) {
                        ProgressView(busyMessage)
                        if busyTask != nil {
                            Button("Cancel", role: .cancel) {
                                busyTask?.cancel()
                                busyTask = nil
                            }
                            .font(.subheadline.weight(.medium))
                        }
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .task { if !model.loaded { await model.reload() } }
        .task(id: FilterKey(revision: model.revision, grouping: grouping, size: filterSize, takenOut: takenOut.count, menu: menuFilter, oldestFirst: oldestFirst, selecting: selecting)) {
            let filter = self.activeFilter
            // Fast path for the main unfiltered Photos tab: skip rebuilding a 27k-entry `entryById` dictionary on
            // every incremental backup tick when the user isn't actively selecting items.
            if filter == nil && !oldestFirst && !selecting && selection.isEmpty {
                if !entryById.isEmpty { entryById = [:] }
                return
            }
            let folder = LockedFolderStore.shared
            let source: [GalleryEntry] = {
                if filter?.needsAllEntries == true {
                    return model.allEntries.filter { folder.hidesFromTimeline($0) }
                }
                return model.entries
            }()
            let grouping = self.grouping
            let takenOut = self.takenOut
            let wantsHeader = showsAlbumHeader
            let reverseOrder = oldestFirst

            // Locked Folder is small and runs right after Face ID — build synchronously so the grid appears
            // on the very first frame with zero lag or "Nothing here yet" flash (matching Apple Photos Hidden).
            if case .locked = filter {
                var index: [String: GalleryEntry] = [:]
                index.reserveCapacity(source.count)
                for e in source { index[e.id] = e }
                entryById = index
                filtered = (source, GalleryModel.group(source, grouping: grouping))
                filteredVersion += 1
                filterReady = true
                return
            }

            let result = await Task.detached(priority: .userInitiated) { () -> ([GalleryEntry], [GallerySection], [String: GalleryEntry], AlbumHeaderFacts?) in
                var list: [GalleryEntry]
                var sections: [GallerySection]
                if case .recentlySaved(let order)? = filter {
                    var byLocalId: [String: GalleryEntry] = [:]
                    byLocalId.reserveCapacity(source.count)
                    for e in source where !takenOut.contains(e.id) {
                        if let localId = e.asset?.localIdentifier { byLocalId[localId] = e }
                    }
                    list = order.compactMap { byLocalId[$0] }
                    sections = list.isEmpty ? [] : [GallerySection(id: "recentlySaved", title: "", entries: list)]
                } else {
                    list = filter.map { f in source.filter { f.matches($0) && !takenOut.contains($0.id) } } ?? source
                    sections = filter == nil ? [] : GalleryModel.group(list, grouping: grouping)
                }
                if reverseOrder {
                    list.reverse()
                    sections = sections.reversed().map { GallerySection(id: $0.id, title: $0.title, entries: $0.entries.reversed()) }
                }
                var index: [String: GalleryEntry] = [:]
                index.reserveCapacity(list.count)
                for e in list { index[e.id] = e }
                let facts = wantsHeader && !list.isEmpty ? AlbumHeaderFacts.make(list) : nil
                return (list, sections, index, facts)
            }.value
            entryById = result.2
            if selecting, !selection.isEmpty {
                let pruned = selection.filter { result.2[$0] != nil }
                if pruned.count != selection.count { selection = pruned }
            }
            if filter != nil {
                filtered = (result.0, result.1)
                filteredVersion += 1
                filterReady = true
                if result.3 != albumFacts { albumFacts = result.3 }
            }
        }
        .onChange(of: columns) { _, c in
            model.setGrouping(GalleryModel.Grouping(columns: c))
            // Pinching keeps the picked-only view; its days or months are regrouped for the new size.
            if let list = shown?.entries { showOnly(list) }
        }
        .onAppear { model.setGrouping(grouping) }
        .onChange(of: share?.id) { _, _ in
            guard let item = share else { return }
            share = nil
            NativeSharePresenter.present(item)
        }
        .alert(item: $alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        .task(id: filter?.title) {
            guard case .album(let title, _, let cloudKey, let albumId)? = filter else { removableAlbum = nil; return }
            let entries = model.entries
            let ok = await Task.detached(priority: .utility) {
                GalleryActions.canRemove(fromAlbum: title, localAlbumId: albumId, cloudKey: cloudKey, entries: entries)
            }.value
            removableAlbum = ok ? (title: title, localId: albumId, cloudKey: cloudKey) : nil
        }
        .sheet(isPresented: $addingToAlbum) {
            AddToAlbumView(count: selection.count) { id, title in Task { await addToAlbum(id, title) } }
        }
        .confirmationDialog(
            {
                let count = pendingMoveToLocked?.count ?? 0
                return count == 1 ? "Move 1 item to Locked Folder?" : "Move \(count.formatted()) items to Locked Folder?"
            }(),
            isPresented: Binding(
                get: { pendingMoveToLocked != nil },
                set: { if !$0 { pendingMoveToLocked = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Move") {
                guard let pending = pendingMoveToLocked else { return }
                Task { await moveToLocked(pending) }
            }
            Button("Cancel", role: .cancel) { pendingMoveToLocked = nil }
        } message: {
            Text("They’ll leave your library, search and memories on every Lelvo device. Unlock Locked Folder with \(BiometricGate.biometryTitle) to see them again. Files stay in \(StorageWords.current.yourLibrary).")
        }
        .sheet(isPresented: Binding(
            get: { pendingRemoveFromPhone != nil },
            set: { if !$0 { pendingRemoveFromPhone = nil } }
        )) {
            if let entries = pendingRemoveFromPhone {
                RemoveFromPhoneAfterLockSheet(
                    entries: entries,
                    onKeep: { pendingRemoveFromPhone = nil },
                    onDeleteFromPhotos: {
                        let items = RemoveFromPhoneAfterLockSheet.mediaItems(from: entries)
                        pendingRemoveFromPhone = nil
                        Task { await removeLockedFromPhone(items) }
                    }
                )
            }
        }
    }

    /// From the live timeline, not the Show Selected snapshot, so badges, backup state and favourites stay current.
    private var selectedEntries: [GalleryEntry] {
        guard !selection.isEmpty else { return [] }
        if !entryById.isEmpty { return selection.compactMap { entryById[$0] } }
        return (activeFilter == nil ? model.entries : filtered.entries).filter { selection.contains($0.id) }
    }

    private var hasSelection: Bool { selecting && !selection.isEmpty }

    private var selectionTitle: String { selection.isEmpty ? "Select Items" : "\(selection.count.formatted()) Selected" }

    private var deleteTitle: String { "Delete \(selection.count.formatted()) item\(selection.count == 1 ? "" : "s")?" }

    /// Short, like Photos. Anything not backed up yet is named first, so "Remove" is never read as safe for it.
    private func deleteMessage(_ chosen: [GalleryEntry]) -> String {
        let onDevice = chosen.filter { $0.asset != nil }
        let notBacked = onDevice.filter { $0.badge != .backedUp }.count
        var lines: [String] = []
        if notBacked > 0 {
            lines.append("\(notBacked.formatted()) \(notBacked == 1 ? "isn't" : "aren't") backed up yet and will be lost once Recently Deleted in Photos is emptied.")
        } else if !onDevice.isEmpty {
            lines.append("Remove from This iPhone keeps your backup.")
        }
        lines.append("Deleted backups stay in Recently Deleted for 30 days.")
        return lines.joined(separator: " ")
    }

    private var filterSize: Int {
        switch filter {
        case .album(_, let ids, _, _)?: return ids.count
        // A new search with as many results must still refresh the grid.
        case .matching(_, let ids)?: return ids.hashValue
        case nil: return -1
        default: return 0
        }
    }

    // MARK: - Grid

    /// Changes whenever the sections the grid shows change (library reload, regrouping on pinch, filter results).
    private var gridVersion: Int {
        // Negative so it never matches a library or filter version; even/odd separates unfiltered from filtered.
        let base: Int
        if shown != nil {
            base = -1 - shownVersion
        } else {
            base = activeFilter == nil ? model.sectionsRevision * 2 : filteredVersion * 2 + 1
        }
        return oldestFirst ? (base &* 2) &+ 1_000_003 : base
    }

    private var grid: some View {
        // In a ZStack so only the grid reaches under the bars (an album's cover goes up behind them); the date
        // scrubber stays inside the safe area.
        ZStack(alignment: .trailing) {
            NativePhotoGrid(entries: entries, sections: sections, dataVersion: gridVersion,
                            patchedEntries: (shown == nil && activeFilter == nil && !oldestFirst) ? model.lastPatchedEntries : [],
                            columns: $columns, grouping: grouping,
                            selecting: selecting, selection: $selection, scrubFraction: scrubFraction, scrubToken: scrubToken, motion: motion,
                            onLongPress: { entry in
                                Haptics.press()
                                selecting = true
                                selection.insert(entry.id)
                            },
                            onViewerPage: { viewerCurrentId = $0 },
                            onRefresh: filter == nil ? { await performRefresh() } : nil,
                            header: albumHeader,
                            onHeaderScrolledAway: { away in withAnimation(Motion.tap) { headerAway = away } })
                .fullScreenCover(item: $playingAlbum) { card in
                    MemoryStoryView(
                        cards: [card], start: 0,
                        entriesFor: { c in c.memory.ids.compactMap { entryById[$0] } },
                        onClose: { playingAlbum = nil },
                        // Show All from the story: the album is right underneath.
                        showAll: { _ in playingAlbum = nil }
                    )
                }
                .navigationDestination(isPresented: $showingAlbumMap) {
                    PhotoMapView(destination: { f in GalleryView(filter: f, embedInNavigation: false) },
                                 only: Set(filtered.entries.map(\.id)), title: filter?.title ?? "Map")
                }
                .ignoresSafeArea(edges: showsAlbumHeader ? [.top, .bottom] : .bottom)
            if sections.count > 3 {
                DateScrubber(motion: motion, onJumpToDate: { showJumpToDate = true }) { fraction in
                    scrubFraction = fraction
                    scrubToken += 1
                }
            }
        }
        .onAppear { NotificationCenter.default.post(name: .galleryDidAppear, object: nil) }
        .safeAreaInset(edge: .top, spacing: 0) {
            if filter == nil && (restore.showsBanner || model.authorization == .limited) {
                VStack(spacing: 6) {
                    if restore.showsBanner { RestoreLibraryBanner() }
                    if model.authorization == .limited { limitedBanner }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(.bar)
                .animation(Motion.standard, value: restore.showsBanner)
            } else if filter == nil {
                VStack(spacing: 4) {
                    GallerySavePill()
                    GalleryBackupPill { app.selectedTab = .backup }
                }
            } else {
                GallerySavePill()
            }
        }
    }

    private var albumHeader: AnyView? {
        guard let facts = albumFacts, let title = filter?.title else { return nil }
        return AnyView(AlbumHeaderView(
            title: title, facts: facts,
            play: {
                guard let story = facts.story else { return }
                playingAlbum = MemoriesModel.Card(memory: story, title: title, subtitle: facts.detail)
            },
            map: { showingAlbumMap = true }
        ))
    }

    /// The whole banner is the button, with the same two choices Apple's apps give: pick more, or allow all.
    private var limitedBanner: some View {
        Menu {
            Button("Select More Photos", systemImage: "photo.badge.plus") { presentLimitedPicker() }
            Button("Allow Full Access", systemImage: "gear") { PlatformActions.openPhotoSettings() }
        } label: {
            HStack {
                Label("Lelvo can only see the photos you selected.", systemImage: "photo.badge.exclamationmark")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                Spacer()
                Text("Manage").font(.footnote.bold())
            }
            .padding(10)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .accessibilityHint("Select more photos or allow full access in Settings")
    }

    private var refreshableEmptyState: some View {
        GeometryReader { geo in
            ScrollView {
                emptyState
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
            .refreshable { await performRefresh() }
        }
    }

    private func performRefresh() async {
        PhotoAvailability.recheckIfNeeded(force: true)
        if app.onboardingComplete {
            await TrashSync.shared.onOpen(force: true, backgroundHousekeeping: true)
        }
        await model.reload()
    }

    @ViewBuilder private var emptyState: some View {
        switch model.authorization {
        case .denied, .restricted:
            EmptyStateView(systemImage: "photo.badge.exclamationmark", title: "No photo access",
                           message: "Allow access in Settings to back up and browse your photos. Cloud items appear here after a backup or restore.",
                           actionTitle: "Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        case .notDetermined:
            EmptyStateView(systemImage: "photo.on.rectangle", title: "Allow photo access",
                           message: "Lelvo needs access to back up your library.", actionTitle: "Continue") {
                Task {
                    _ = await PhotoLibraryService.requestAuthorization()
                    model.registerForChangesIfNeeded()
                    await model.reload()
                }
            }
        case .limited:
            // Limited access with nothing picked looked like an empty phone.
            EmptyStateView(systemImage: "photo.badge.plus", title: "No photos picked",
                           message: "Lelvo can see only the photos you pick. Pick some, or allow full access in Settings.",
                           actionTitle: "Select Photos") { presentLimitedPicker() }
        default:
            EmptyStateView(systemImage: "photo.on.rectangle", title: "No photos yet",
                           message: app.onboardingComplete
                               ? "Photos and videos on this iPhone, and everything in \(StorageWords.current.yourLibrary), show up here."
                               : "Photos and videos on this iPhone show up here.")
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if selecting {
            // Tapping the count shows only what's picked, so the bottom middle can hold Back Up.
            ToolbarItem(placement: .principal) {
                Button { toggleShowSelected() } label: {
                    HStack(spacing: 4) {
                        Text(selectionTitle).font(.headline).monospacedDigit()
                        if !selection.isEmpty {
                            Image(systemName: shown == nil ? "chevron.down" : "chevron.up")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(selection.isEmpty)
                .accessibilityHint(shown == nil ? "Shows only the selected items" : "Shows all items")
            }
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                Button { selecting = false; selection.removeAll() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Done")
            } else {
                Button("Select") { selecting = true; selection.removeAll() }
                    .disabled(entries.isEmpty)
            }
        }
        if !selecting {
            if #available(iOS 26.0, *) {
                // Separate `Select` and the Settings gear into distinct Liquid Glass capsules on iOS 26+,
                // matching the symmetry of the circular grid menu on the leading side.
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
        }
        if !selecting {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    if filter == nil {
                        Menu {
                            Button { menuFilter = nil } label: {
                                Label("All Photos", systemImage: menuFilter == nil ? "checkmark" : "photo.on.rectangle")
                            }
                            Button { menuFilter = .inCloud } label: {
                                Label("In the cloud", systemImage: menuFilter == .inCloud ? "checkmark" : "checkmark.icloud")
                            }
                            Button { menuFilter = .cloudOnly } label: {
                                Label("Only in the cloud", systemImage: menuFilter == .cloudOnly ? "checkmark" : "icloud")
                            }
                            Button { menuFilter = .notBackedUp } label: {
                                Label("Not backed up", systemImage: menuFilter == .notBackedUp ? "checkmark" : "icloud.slash")
                            }
                        } label: {
                            Label("Filter: \(menuFilter?.title ?? "All Photos")", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    Menu {
                        Picker("Columns", selection: $columns) {
                            ForEach([1, 2, 3, 4, 5, 6, 8, 10], id: \.self) { Text("\($0) column\($0 == 1 ? "" : "s")").tag($0) }
                        }
                    } label: {
                        Label("Grid Size (\(columns))", systemImage: "square.grid.3x3")
                    }
                    Divider()
                    if entries.count > 1 {
                        Button { showJumpToDate = true } label: { Label("Jump to date", systemImage: "calendar") }
                    }
                    if app.onboardingComplete {
                        Button { showSaveAll = true } label: {
                            Label("Save All to Photos", systemImage: "photo.on.rectangle.angled")
                        }
                    }
                    Button { showLegend = true } label: { Label("How backup works", systemImage: "questionmark.circle") }
                } label: {
                    Image(systemName: menuFilter == .inCloud ? "checkmark.icloud.fill" : (menuFilter == .cloudOnly ? "icloud.fill" : (menuFilter == .notBackedUp ? "icloud.slash" : "square.grid.3x3")))
                }
                .accessibilityLabel("Filter and grid size")
            }

        }
    }

    /// Like Photos: three floating buttons over the grid. Share, Back Up (Lelvo's main job, in the brand colour) and
    /// Delete, which asks where in words, from the button itself.
    /// Google Photos Locked Folder: no share and no trash from inside — only remove from Locked.
    private var selectionBar: some View {
        let chosen = selectedEntries
        let inLocked = filter == .locked
        let notBackedUp = chosen.filter { $0.asset != nil && [.phoneOnly, .failed, .waiting].contains($0.badge) }
        let deletable = Self.canDelete(chosen)
        return HStack {
            if inLocked {
                Button { removeFromLocked(chosen) } label: {
                    Image(systemName: "lock.open").frame(width: 50, height: 50)
                }
                .glassBackground(Circle())
                .accessibilityLabel("Remove from Locked Folder")
                Spacer(minLength: 12)
                Label("Hidden", systemImage: "eye.slash")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 22)
                    .frame(height: 50)
                    .glassBackground(Capsule())
                    .accessibilityLabel("Items stay hidden until removed from Locked Folder")
                Spacer(minLength: 12)
                Color.clear.frame(width: 50, height: 50)
            } else {
                Button {
                    guard busyTask == nil else { return }
                    Haptics.selection()
                    busyMessage = chosen.count == 1 ? "Preparing to share…" : "Preparing 1 of \(chosen.count)…"
                    busyTask = Task { await shareSelection(chosen) }
                } label: {
                    Group {
                        if busyMessage != nil {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .frame(width: 50, height: 50)
                }
                .disabled(busyMessage != nil)
                .glassBackground(Circle())
                .accessibilityLabel(busyMessage != nil ? "Preparing to share" : "Share")
                Spacer(minLength: 12)
                if notBackedUp.isEmpty {
                    Label("Backed Up", systemImage: "checkmark.icloud")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 22)
                        .frame(height: 50)
                        .glassBackground(Capsule())
                        .accessibilityLabel("All selected items are backed up")
                } else {
                    Button { backUp(notBackedUp) } label: {
                        Label("Back Up \(notBackedUp.count.formatted())", systemImage: "icloud.and.arrow.up")
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .frame(height: 50)
                            .background(DS.ColorToken.brandFill, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .accessibilityLabel("Back up \(notBackedUp.count) to \(StorageWords.current.yourLibrary)")
                }
                Spacer(minLength: 12)
                Button(role: .destructive) { confirmDelete = true } label: {
                    Image(systemName: "trash").frame(width: 50, height: 50)
                }
                .glassBackground(Circle())
                .disabled(!deletable)
                .accessibilityLabel("Delete")
                // On the button, so on iOS 26 it opens from the trash like Photos instead of floating mid-screen.
                .confirmationDialog(deleteTitle, isPresented: $confirmDelete, titleVisibility: .visible) {
                    let onDevice = chosen.filter { $0.asset != nil }
                    let backedUp = chosen.compactMap(\.item).filter { $0.status == .backedUp }
                    if !onDevice.isEmpty {
                        Button(backedUp.isEmpty ? "Remove \(onDevice.count.formatted()) from This iPhone" : "Remove \(onDevice.count.formatted()) from iPhone Only (Keep in Cloud)", role: .destructive) {
                            Task { await deleteFromDevice(onDevice) }
                        }
                    }
                    if !backedUp.isEmpty {
                        Button(onDevice.isEmpty ? "Delete \(backedUp.count.formatted()) from Cloud (30-Day Trash)" : "Delete \(backedUp.count.formatted()) from Cloud Only (Keep on iPhone)", role: .destructive) {
                            Task { await deleteFromBackup(backedUp) }
                        }
                    }
                    if !onDevice.isEmpty && !backedUp.isEmpty {
                        Button("Delete from iPhone & Cloud", role: .destructive) { Task { await deleteEverywhere() } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(deleteMessage(chosen))
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .font(.title3)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .motion(Motion.standard, value: notBackedUp.isEmpty)
    }

    /// Something on this iPhone, or a finished backup: the rest (uploads in progress) has nothing to delete yet.
    private static func canDelete(_ chosen: [GalleryEntry]) -> Bool {
        chosen.contains { $0.asset != nil || $0.item?.status == .backedUp }
    }

    private var moreMenu: some View {
        let chosen = selectedEntries
        let downloadable = chosen.filter { $0.isCloudOnly && $0.item?.isViewableFromCloud == true }
        let allFavorite = GalleryActions.allFavorite(chosen)
        let allPicked = !entries.isEmpty && selection.count == entries.count
        return Menu {
            Button {
                if allPicked { selection.removeAll() } else { selection = Set(entries.map(\.id)) }
            } label: {
                Label(allPicked ? "Deselect All" : "Select All", systemImage: allPicked ? "circle" : "checkmark.circle")
            }
            Divider()
            if filter == .locked {
                // Google Photos: Locked Folder content can't be shared, albumed, saved out or trashed —
                // only moved back to the library.
                if !chosen.isEmpty {
                    Button { removeFromLocked(chosen) } label: {
                        Label("Remove from Locked Folder", systemImage: "lock.open")
                    }
                }
            } else {
                Button { addingToAlbum = true } label: {
                    Label("Add to Album", systemImage: "rectangle.stack.badge.plus")
                }
                .disabled(chosen.isEmpty)
                if chosen.contains(where: { !$0.isVideo }) {
                    Button {
                        busyTask?.cancel()
                        busyTask = Task { await shareSelection(chosen, stripLocation: true) }
                    } label: {
                        Label("Share Without Location", systemImage: "location.slash")
                    }
                }
                if let album = removableAlbum, !chosen.isEmpty {
                    if chosen.count == 1, let pick = chosen.first {
                        Button {
                            let coverKey = pick.item?.id ?? pick.id
                            let rowId = "\(AlbumsView.userAlbumSymbol)|\(album.title)\(album.localId.map { "|\($0)" } ?? "")"
                            Prefs.setAlbumCover(coverKey, for: rowId)
                            NotificationCenter.default.post(name: .albumsChanged, object: nil)
                            Haptics.success()
                            ToastCenter.shared.show(.success, "Album cover updated")
                            endSelecting()
                        } label: {
                            Label("Set as Album Cover", systemImage: "photo.artframe")
                        }
                    }
                    Button { Task { await removeFromAlbum(chosen, album) } } label: {
                        Label("Remove from Album", systemImage: "rectangle.stack.badge.minus")
                    }
                }
                if !downloadable.isEmpty {
                    Button {
                        let items = downloadable.compactMap(\.item)
                        endSelecting()
                        CloudSaveActivity.shared.start(items: items)
                    } label: {
                        Label("Save \(downloadable.count.formatted()) to iPhone", systemImage: "square.and.arrow.down")
                    }
                }
                if !chosen.isEmpty {
                    Button { Task { await setFavorite(chosen, !allFavorite) } } label: {
                        Label(allFavorite ? "Unfavorite" : "Favorite", systemImage: allFavorite ? "heart.slash" : "heart")
                    }
                    if PlusStore.offered {
                        Button {
                            if !PlusStore.shared.isPlus {
                                showPlusPaywall = true
                            } else {
                                pendingMoveToLocked = chosen
                            }
                        } label: {
                            Label("Move to Locked Folder", systemImage: "lock.fill")
                        }
                    }
                }
                Divider()
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete…", systemImage: "trash") }
                    .disabled(!Self.canDelete(chosen))
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    @State private var showPlusPaywall = false
    /// Google Photos: confirm, then device auth, then hide.
    @State private var pendingMoveToLocked: [GalleryEntry]?
    /// After lock: green (backed-up on phone) only — optional Free Up–safe delete from Photos.
    @State private var pendingRemoveFromPhone: [GalleryEntry]?

    private func moveToLocked(_ entries: [GalleryEntry]) async {
        guard PlusStore.shared.isPlus else { showPlusPaywall = true; return }
        // Locking backs the photos up first; with no storage that would queue them for a library that doesn't exist.
        guard AppModel.shared.storageReadyForBackup() else { return }
        pendingMoveToLocked = nil
        do {
            try await BiometricGate.unlock(reason: "Move to Locked folder")
            LockedFolderStore.shared.lockEntries(entries)
            selection.removeAll()
            selecting = false
            Haptics.success()
            let removable = RemoveFromPhoneAfterLockSheet.removable(entries)
            if !removable.isEmpty { pendingRemoveFromPhone = removable }
        } catch BiometricGate.Failure.cancelled {
            // quiet
        } catch {
            alert = GalleryAlert(
                title: "Couldn't move",
                message: (error as? LocalizedError)?.errorDescription ?? "Couldn't move to Locked folder. Try again."
            )
            Haptics.error()
        }
    }

    private func removeLockedFromPhone(_ items: [MediaItem]) async {
        busyMessage = "Deleting from Photos…"
        defer { busyMessage = nil }
        do {
            // Live verification runs inside `delete`; don't reject items just because Free Up Space wasn't run in the last 24h.
            let gone = try await AppEnvironment.shared.freeUpSpace.delete(items, requireFreshVerification: false)
            if gone.isEmpty {
                ToastCenter.shared.show(.info, "Nothing deleted from Photos",
                                        detail: "Couldn’t confirm every file in \(StorageWords.current.name). Try again when connected.")
            } else {
                ToastCenter.shared.show(.success, "Deleted from Photos on this \(Device.name)",
                                        detail: "Still in Locked Folder and \(StorageWords.current.name).")
                await model.reload()
            }
            Haptics.success()
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            // Cancelled in iOS's own confirmation: nothing happened.
        } catch {
            alert = GalleryAlert(
                title: "Couldn't delete from Photos",
                message: (error as? LocalizedError)?.errorDescription ?? "Check your connection and try again."
            )
            Haptics.error()
        }
    }

    private func removeFromLocked(_ entries: [GalleryEntry]) {
        LockedFolderStore.shared.unlockEntries(entries)
        selection.removeAll()
        Haptics.success()
    }

    /// Grouping the picked items can take a moment with thousands selected, so it runs off the main actor.
    private func toggleShowSelected() {
        Haptics.selection()
        shownRequest += 1
        guard shown == nil else { shown = nil; return }
        let request = shownRequest
        let ids = selection
        let source = filter == nil ? model.entries : filtered.entries
        Task {
            let list = await Task.detached(priority: .userInitiated) { source.filter { ids.contains($0.id) } }.value
            guard request == shownRequest else { return }
            showOnly(list)
        }
    }

    private func showOnly(_ list: [GalleryEntry]) {
        let grouping = self.grouping
        let request = shownRequest
        Task {
            let sections = await Task.detached(priority: .userInitiated) { GalleryModel.group(list, grouping: grouping) }.value
            guard hasSelection, request == shownRequest else { return }
            shown = (list, sections)
            shownVersion += 1
        }
    }

    // MARK: - Actions

    private func presentLimitedPicker() {
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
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

    private func shareSelection(_ entries: [GalleryEntry], stripLocation: Bool = false) async {
        Haptics.selection()
        busyMessage = stripLocation ? "Removing location (1 of \(entries.count))…" : "Preparing 1 of \(entries.count)…"
        defer { busyMessage = nil; busyTask = nil }
        var urls: [URL] = []
        var skipped = 0
        var skippedVideos = 0
        for (i, entry) in entries.enumerated() {
            if Task.isCancelled { return }
            if stripLocation && entry.isVideo {
                skippedVideos += 1
                continue
            }
            busyMessage = stripLocation ? "Removing location (\(i + 1) of \(entries.count))…" : "Preparing \(i + 1) of \(entries.count)…"
            do {
                var url = try await GalleryActions.shareableFile(for: entry)
                if stripLocation {
                    url = try await Task.detached(priority: .userInitiated) {
                        try Self.stripGPS(from: url)
                    }.value
                }
                urls.append(url)
            }
            catch is CancellationError { return }
            catch { skipped += 1 }
        }
        if Task.isCancelled { return }
        if !urls.isEmpty { share = ShareItems(urls: urls) }
        if skippedVideos > 0 || skipped > 0 {
            var parts: [String] = []
            if skippedVideos > 0 {
                parts.append("\(skippedVideos) video(s) were left out because location can't be removed from videos yet.")
            }
            if skipped > 0 {
                parts.append(stripLocation
                             ? "\(skipped) photo(s) couldn't have location removed."
                             : "\(skipped) item(s) couldn't be downloaded. Check your connection and try again.")
            }
            alert = GalleryAlert(title: urls.isEmpty ? "Nothing was shared" : "Some items weren't shared",
                                 message: parts.joined(separator: " "))
        }
    }

    private nonisolated static func stripGPS(from sourceURL: URL) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let uti = CGImageSourceGetType(src) else { throw LocationStripError.failed }
        let ext = sourceURL.pathExtension.isEmpty ? "jpg" : sourceURL.pathExtension
        let base = sourceURL.deletingPathExtension().lastPathComponent
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(base)-noloc-\(UUID().uuidString.prefix(6)).\(ext)")
        guard let dst = CGImageDestinationCreateWithURL(destURL as CFURL, uti, 1, nil) else {
            throw LocationStripError.failed
        }
        CGImageDestinationAddImageFromSource(dst, src, 0, [kCGImagePropertyGPSDictionary: kCFNull as Any] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else {
            try? FileManager.default.removeItem(at: destURL)
            throw LocationStripError.failed
        }
        return destURL
    }

    private func backUp(_ chosen: [GalleryEntry]) {
        guard AppModel.shared.storageReadyForBackup() else { return }
        let ids = chosen.compactMap { $0.asset?.localIdentifier }
        guard !ids.isEmpty else { return }
        // Dismiss selection immediately so large "Select All" taps can't be double-tapped while queueing runs.
        Haptics.success()
        selecting = false
        selection.removeAll()
        Task {
            let n = await Task.detached { AppEnvironment.shared.engine.enqueue(localIdentifiers: ids) }.value
            ContinuedBackup.start()
            alert = GalleryAlert(title: "Backing up \(n) item\(n == 1 ? "" : "s")", message: "Progress is on the Backup tab.")
        }
    }

    private func deleteFromDevice(_ chosen: [GalleryEntry]) async {
        let ids = chosen.compactMap { $0.asset?.localIdentifier }
        let allBackedUp = chosen.allSatisfy { $0.item?.status == .backedUp }
        do {
            try await AppEnvironment.shared.photos.deleteAssets(ids)
            Haptics.success()
            endSelecting()
            let message = allBackedUp
                ? "Backed-up items are still in \(StorageWords.current.yourLibrary). Empty Recently Deleted in Photos to free the space now."
                : "They're in Recently Deleted in Apple Photos for 30 days. Items that weren't backed up are only there."
            alert = GalleryAlert(title: "Removed from this iPhone", message: message)
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            // Cancelled in iOS's own confirmation: nothing happened.
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Nothing was deleted", message: "Photos couldn't delete them. Try again from the Photos app.")
        }
    }

    private func deleteFromBackup(_ items: [MediaItem]) async {
        busyMessage = "Deleting…"
        defer { busyMessage = nil }
        do {
            try await GalleryActions.deleteFromCloud(items)
            Haptics.success()
            endSelecting()
            alert = GalleryAlert(title: "Deleted \(items.count.formatted()) from your backup",
                                 message: "Copies on this iPhone stay. You can get the backups back from Collections → Recently Deleted for 30 days.")
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Nothing was deleted", message: "\(error.localizedDescription) Try again.")
        }
    }

    private func deleteEverywhere() async {
        let chosen = selectedEntries
        busyMessage = "Deleting…"
        defer { busyMessage = nil }
        do {
            let result = try await GalleryActions.deleteEverywhere(chosen)
            Haptics.success()
            endSelecting()
            if result.cloud > 0 {
                let deviceOnly = chosen.count - result.cloud
                let message = deviceOnly > 0
                    ? "Backed-up copies are in Collections → Recently Deleted for 30 days. Items that weren't backed up are in Recently Deleted in Apple Photos."
                    : "You can get them back from Collections → Recently Deleted for 30 days."
                alert = GalleryAlert(title: "Deleted \(chosen.count.formatted()) item\(chosen.count == 1 ? "" : "s")",
                                     message: message)
            }
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            // Cancelled in iOS's own confirmation: nothing was deleted anywhere.
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Couldn't delete everything", message: "\(error.localizedDescription) Check what's left, then try again.")
        }
    }

    private func addToAlbum(_ albumId: String, _ title: String) async {
        let chosen = selectedEntries
        busyMessage = "Adding to \(title)…"
        defer { busyMessage = nil }
        do {
            let result = try await GalleryActions.addToAlbum(chosen, albumId: albumId, title: title)
            guard result.added > 0 else {
                Haptics.error()
                alert = GalleryAlert(title: "Nothing was added",
                                     message: "These items are still backing up. Add them to the album once they're in \(StorageWords.current.yourLibrary).")
                return
            }
            Haptics.success()
            endSelecting()
            alert = GalleryAlert(title: "Added \(result.added.formatted()) to “\(title)”",
                                 message: result.failed > 0
                                    ? "\(result.failed.formatted()) are still backing up and weren't added. Add them once they're in \(StorageWords.current.yourLibrary)."
                                    : "Items in \(StorageWords.current.yourLibrary) join the album in Photos when you save them to this iPhone.")
        } catch is CancellationError {
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Nothing was added", message: error.localizedDescription)
        }
    }

    private func removeFromAlbum(_ chosen: [GalleryEntry], _ album: (title: String, localId: String?, cloudKey: String?)) async {
        let title = album.title
        busyMessage = "Removing from \(title)…"
        defer { busyMessage = nil }
        do {
            let removed = try await GalleryActions.removeFromAlbum(chosen, title: title, localAlbumId: album.localId, cloudKey: album.cloudKey)
            Haptics.success()
            endSelecting()
            // Same rule as GalleryActions: on this device, or a library member of the album.
            let targetKey = MetaLog.albumName(album.cloudKey ?? title)
            takenOut.formUnion(chosen.filter { e in e.asset != nil || targetKey.map { e.item?.albums?.contains($0) == true } == true }.map(\.id))
            if removed < chosen.count {
                alert = GalleryAlert(title: "Removed \(removed.formatted()) from “\(title)”",
                                     message: "The others are still backing up. Remove them once they're in \(StorageWords.current.yourLibrary).")
            }
        } catch is CancellationError {
        } catch {
            Haptics.error()
            alert = GalleryAlert(title: "Couldn't remove from the album", message: "\(error.localizedDescription) Try again.")
        }
    }

    private func setFavorite(_ entries: [GalleryEntry], _ favorite: Bool) async {
        do {
            try await Task.detached { try await GalleryActions.setFavorite(entries, favorite) }.value
            Haptics.success()
        } catch {
            Haptics.error()
            let hasLocal = entries.contains { $0.asset != nil }
            alert = GalleryAlert(title: "Couldn't change Favorites",
                                 message: hasLocal ? "Photos didn't allow it. Try again from the Photos app." : error.localizedDescription)
        }
    }

    private func endSelecting() {
        selecting = false
        selection.removeAll()
    }
}

/// The only scroll bar: a slim pill tucked against the trailing edge while scrolling so stray right-edge touches
/// never hijack the grid. Hold the handle briefly to expand it and scrub smoothly through the timeline.
struct DateScrubber: View {
    let motion: GridMotion
    var onJumpToDate: (() -> Void)? = nil
    let jump: (CGFloat) -> Void
    @State private var dragging = false
    @State private var dragFraction: CGFloat = 0
    @State private var dragStartFraction: CGFloat = 0
    @State private var dragStartY: CGFloat?
    @State private var lastTitle = ""
    @State private var visible = false
    @State private var hideTask: Task<Void, Never>?

    private let idleHeight: CGFloat = 34
    private let activeHeight: CGFloat = 48
    private static let trackSpace = "dateScrubberTrack"

    var body: some View {
        GeometryReader { geo in
            // The grid draws under the tab bar. Keep the handle in the area above it.
            let bottom = max(geo.safeAreaInsets.bottom, 8)
            let thumbHeight = dragging ? activeHeight : idleHeight
            let track = max(geo.size.height - activeHeight - 8 - bottom, 1)
            let f = dragging ? dragFraction : min(max(motion.fraction, 0), 1)
            let yOffset = 8 + f * track + (activeHeight - thumbHeight) / 2
            let scrubGesture = LongPressGesture(minimumDuration: 0.14)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.trackSpace)))
                .onChanged { value in
                    guard visible || dragging else { return }
                    switch value {
                    case .first(true):
                        hideTask?.cancel()
                    case .second(true, let drag):
                        hideTask?.cancel()
                        if !dragging {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) { dragging = true }
                            dragStartFraction = min(max(motion.fraction, 0), 1)
                            dragStartY = drag?.startLocation.y
                            Haptics.selection()
                        }
                        if let drag {
                            let startY = dragStartY ?? drag.startLocation.y
                            if dragStartY == nil { dragStartY = startY }
                            let delta = (drag.location.y - startY) / track
                            dragFraction = min(max(dragStartFraction + delta, 0), 1)
                            jump(dragFraction)
                        }
                    default:
                        break
                    }
                }
                .onEnded { _ in
                    if dragging {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) { dragging = false }
                    }
                    dragStartY = nil
                    scheduleHide()
                }

            Color.clear
                .allowsHitTesting(false)
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 8) {
                        if dragging, !motion.topTitle.isEmpty {
                            Text(motion.topTitle)
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(.regularMaterial, in: Capsule())
                                .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
                                .allowsHitTesting(false)
                        }
                        ZStack(alignment: .trailing) {
                            Capsule()
                                .fill(.regularMaterial)
                                .overlay {
                                    if dragging {
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.secondary)
                                            .transition(.opacity)
                                    }
                                }
                                .frame(width: dragging ? 28 : 8, height: thumbHeight)
                                .shadow(color: .black.opacity(dragging ? 0.28 : 0.16), radius: dragging ? 4 : 2, y: 1)
                        }
                        // Hit target lives only on the handle itself (never the full rail) so normal grid scrolling
                        // along the right edge is never interrupted.
                        .frame(width: dragging ? 36 : 26, height: max(thumbHeight, 44), alignment: .trailing)
                        .contentShape(Rectangle())
                        .gesture(scrubGesture)
                    }
                    .padding(.trailing, dragging ? 6 : 3)
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(y: yOffset)
                    .opacity(visible || dragging ? 1 : 0)
                    .allowsHitTesting(visible || dragging)
                }
        }
        .coordinateSpace(name: Self.trackSpace)
        .frame(width: 44)
        .onChange(of: motion.isScrolling) { _, now in
            if now { hideTask?.cancel(); withAnimation(.easeOut(duration: 0.15)) { visible = true } } else { scheduleHide() }
        }
        .onChange(of: motion.topTitle) { _, title in
            guard dragging, !title.isEmpty, title != lastTitle else { return }
            lastTitle = title
            Haptics.selection()
        }
        .accessibilityLabel("Date scrubber")
        .accessibilityHint("Hold and drag to jump to a date")
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, !dragging else { return }
            withAnimation(Motion.exit) { visible = false }
        }
    }
}

/// Values that change every frame while scrolling or pinching (Observation: only readers redraw).
@Observable final class GridMotion {
    var fraction: CGFloat = 0
    var isScrolling = false
    /// The date at the top of the grid. The scrubber shows it while the handle is dragged.
    var topTitle = ""
    /// One mark per section (top first) with its scroll fraction; empty for a library under 8 screens. Set only when
    /// the data or layout changes.
    var yearMarks: [ScrubberMark] = []
}

/// Grey tiles in the grid's own layout while the library loads, so the screen doesn't jump when photos arrive. Shown
/// only after 0.3 s: a quick load shows nothing in between. One shared fade, no per-tile work.
private struct LibrarySkeleton: View {
    let columns: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let side = (geo.size.width - CGFloat(columns - 1) * 2) / CGFloat(max(columns, 1))
            let rows = Int(geo.size.height / max(side, 1)) + 1
            VStack(alignment: .leading, spacing: 2) {
                ForEach(0..<rows, id: \.self) { _ in
                    HStack(spacing: 2) {
                        ForEach(0..<columns, id: \.self) { _ in Color.tileBackground.frame(width: side, height: side) }
                    }
                }
            }
            .phaseAnimator(reduceMotion ? [true] : [false, true]) { grid, on in
                grid.opacity(on ? 1 : 0.55)
            } animation: { _ in .easeInOut(duration: 0.9) }
        }
        .opacity(shown ? 1 : 0)
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            withAnimation(Motion.standard) { shown = true }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading your library")
    }
}

/// Non-blocking background manager for "Save N to iPhone" so saving cloud items never freezes the Photos grid
/// and continues cleanly even while the user scrolls, opens photos, or switches tabs.
@MainActor
private final class CloudSaveActivity: ObservableObject {
    static let shared = CloudSaveActivity()

    @Published private(set) var isSaving = false
    @Published private(set) var current = 0
    @Published private(set) var total = 0
    private var task: Task<Void, Never>?

    func start(items: [MediaItem]) {
        guard !items.isEmpty else { return }
        task?.cancel()
        isSaving = true
        current = 1
        total = items.count
        task = Task { [weak self] in
            var saved = 0
            var firstError: String?
            var failed = 0
            for (index, item) in items.enumerated() {
                if Task.isCancelled { break }
                await MainActor.run {
                    self?.current = index + 1
                }
                do {
                    try await GalleryActions.saveToPhotos(item)
                    saved += 1
                } catch is CancellationError {
                    break
                } catch {
                    failed += 1
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
            let cancelled = Task.isCancelled
            await MainActor.run {
                self?.isSaving = false
                self?.current = 0
                self?.total = 0
                self?.task = nil
                if cancelled {
                    if saved > 0 {
                        ToastCenter.shared.show(.info, "Saved \(saved) to Photos before stopping")
                    }
                } else if failed == 0 {
                    Haptics.success()
                    ToastCenter.shared.show(.success, "Saved \(saved) \(saved == 1 ? "item" : "items") to Photos")
                } else if saved > 0 {
                    Haptics.error()
                    ToastCenter.shared.show(.failure, "Saved \(saved), \(failed) failed")
                } else {
                    Haptics.error()
                    ToastCenter.shared.show(.failure, firstError ?? "Couldn't save to Photos")
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }
}

/// Non-blocking top status capsule shown while saving selected cloud items to this iPhone.
private struct GallerySavePill: View {
    @ObservedObject private var save = CloudSaveActivity.shared

    var body: some View {
        Group {
            if save.isSaving && save.total > 0 {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Saving \(save.current.formatted()) of \(save.total.formatted()) to iPhone")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .contentTransition(.numericText())
                    Button {
                        Haptics.selection()
                        save.cancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel saving to iPhone")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                .padding(.top, 4)
                .padding(.bottom, 2)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Motion.standard, value: save.isSaving)
    }
}

/// Isolated backup status capsule so high-frequency `BackupActivity` progress ticks (`lanes`, bytes sent)
/// never re-evaluate `GalleryView.body` or `NativePhotoGrid.updateUIView` on a large library.
private struct GalleryBackupPill: View {
    @ObservedObject private var backup = BackupActivity.shared
    @ObservedObject private var multiCopy = MultiCopyService.shared
    let onTap: () -> Void

    private var isVisible: Bool {
        backup.isRunning || (PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.isRepairing)
    }

    private var pillText: String {
        if backup.isRunning {
            guard backup.total > 0 else { return "Backing up…" }
            let base = "Backing up · \(backup.done.formatted()) of \(backup.total.formatted())"
            if PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.isRepairing {
                return "\(base) + copying"
            }
            if let eta = backup.shortOverallTimeLeft { return "\(base) · \(eta)" }
            return base
        }
        let target = multiCopy.secondaryProviderName
        if multiCopy.displayTotal > 0 {
            let base = "Copying to \(target) · \(multiCopy.displayDone.formatted()) of \(multiCopy.displayTotal.formatted())"
            if let eta = multiCopy.shortOverallTimeLeft { return "\(base) · \(eta)" }
            return base
        }
        return "Copying to \(target)…"
    }

    var body: some View {
        Group {
            if isVisible {
                Button(action: onTap) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(pillText)
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .padding(.bottom, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityLabel(pillText)
                .accessibilityHint("Opens the Backup tab")
            }
        }
        .animation(Motion.standard, value: isVisible)
    }
}

private extension View {
    /// Liquid Glass on iOS 26, like the buttons over the grid in Photos; a material on earlier versions.
    @ViewBuilder func glassBackground<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: shape).contentShape(shape)
        } else {
            background(.regularMaterial, in: shape).contentShape(shape)
        }
    }
}
