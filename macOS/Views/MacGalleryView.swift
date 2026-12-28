import SwiftUI
import Photos
import UniformTypeIdentifiers
import LelvoCore

/// The photo grid for one sidebar item. Click opens the viewer (zooming out of the tile); Select (or ⌘/⇧-click)
/// picks several. Zoom slider, arrow keys, context menus and drag-out to Finder.
struct MacGalleryView: View {
    static let space = "macGallery"

    let item: SidebarItem
    let filter: GalleryFilter?

    @EnvironmentObject private var model: GalleryModel
    @EnvironmentObject private var navigation: MacNavigation
    @EnvironmentObject private var activity: BackupActivity
    @EnvironmentObject private var index: MacLibraryIndex
    @AppStorage(MacPrefs.tileSize) private var tileSize: Double = 150
    @ObservedObject private var toast = ToastCenter.shared
    @ObservedObject private var restore = RestoreActivity.shared

    @State private var flat: [GalleryEntry] = []
    @State private var sections: [GallerySection] = []
    @State private var positions: [String: Int] = [:]
    @State private var ready = false
    /// Albums and Favorites: dates for the subtitle, and what Play and Show on Map use (iOS `AlbumHeaderView`).
    @State private var albumFacts: AlbumHeaderFacts?
    @State private var playingAlbum: MemoriesModel.Card?
    @State private var showingAlbumMap = false
    @State private var selection = Set<String>()
    @State private var selecting = false
    @State private var anchorId: String?
    @State private var cursorId: String?
    @State private var columns = 5
    @State private var viewerId: String?
    @State private var showInfo = false
    /// The items the Delete choice (Remove from This Mac or Delete Everywhere) is open for.
    @State private var confirmDelete: [GalleryEntry] = []
    @State private var addingToAlbum: [GalleryEntry] = []
    @State private var sharingEntries: [GalleryEntry] = []
    @State private var pendingRemoveFromPhone: [GalleryEntry] = []
    @State private var showPlusPaywall = false
    @State private var commandToken: UUID?
    @State private var scrollRequest: String?
    @State private var scrollToken = 0
    @State private var dataVersion = 0
    @State private var photoCount = 0
    @State private var videoCount = 0
    @State private var showJumpToDate = false
    static let tileRange: ClosedRange<Double> = 64...380

    private var grouping: GalleryModel.Grouping { tileSize >= 110 ? .day : (tileSize >= 76 ? .month : .year) }
    /// The selection in timeline order, kept up to date by `refreshSelected`, because the toolbar and the bar ask on every
    /// redraw.
    @State private var selectedEntries: [GalleryEntry] = []
    @State private var selectedActions = EntryActions(entries: [])
    private var viewerEntry: GalleryEntry? { viewerId.flatMap { positions[$0] }.map { flat[$0] } }

    private func refreshSelected() {
        selectedEntries = selection.count == flat.count ? flat : selection.compactMap { positions[$0] }.sorted().map { flat[$0] }
        selectedActions = EntryActions(entries: selectedEntries)
    }

    /// What the toolbar's actions apply to.
    private var targetActions: EntryActions {
        selecting && viewerEntry == nil ? selectedActions : EntryActions(entries: targets)
    }

    /// The item(s) the toolbar, inspector and menus act on: the viewer's item, else the selection.
    private var targets: [GalleryEntry] {
        if let viewerEntry { return [viewerEntry] }
        if selecting { return selectedEntries }
        return cursorId.flatMap { positions[$0] }.map { [flat[$0]] } ?? []
    }

    private struct DataKey: Equatable {
        let revision: Int
        let item: SidebarItem
        let filterSize: Int
        let grouping: GalleryModel.Grouping
    }

    var body: some View {
        ZStack {
            content
                .allowsHitTesting(viewerId == nil)
                .accessibilityHidden(viewerId != nil)
            if viewerId != nil {
                // Same actions as the grid; "Open" is omitted because the item is already open.
                MacViewer(entries: flat, currentId: $viewerId, onClose: closeViewer) { entry in
                    contextMenu(for: entry).filter { $0.title != "Open" }
                }
                .zIndex(1)
            }
        }
        .coordinateSpace(name: Self.space)
        .onChange(of: viewerId) { _, id in
            // Keep the grid under the viewer on the current item, so closing zooms back into the right tile.
            if let id { scroll(to: id) }
        }
        .overlay(alignment: .bottom) { bottomOverlay }
        .safeAreaInset(edge: .top, spacing: 0) {
            if filter == nil && restore.showsBanner {
                RestoreLibraryBanner()
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
        }
        .navigationTitle(viewerEntry.map { Format.date($0.date, style: .long, time: .none) } ?? item.title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .sheet(item: $playingAlbum) { card in
            MemoryStoryView(
                cards: [card], start: 0,
                entriesFor: { c in c.memory.ids.compactMap { id in positions[id].map { flat[$0] } } },
                onClose: { playingAlbum = nil },
                // Show All from the story: the album is right underneath.
                showAll: { _ in playingAlbum = nil }
            )
            .frame(minWidth: 760, minHeight: 560)
        }
        .sheet(isPresented: $showingAlbumMap) {
            NavigationStack {
                PhotoMapView(destination: { f in MacGalleryView(item: .map, filter: f) },
                             only: Set(flat.map(\.id)), title: item.title)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingAlbumMap = false } } }
            }
            .frame(minWidth: 820, minHeight: 600)
        }
        .onChange(of: selection) { _, _ in refreshSelected() }
        .inspector(isPresented: $showInfo) {
            MacInfoPanel(entries: targets)
                .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
        }
        .task(id: DataKey(revision: model.revision, item: item, filterSize: filterSize, grouping: grouping)) { await recompute() }
        .onAppear { subscribeCommands() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .debugOpenIndex)) { note in
            if let i = note.object as? Int, flat.indices.contains(i) { open(flat[i]) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .debugExportIndex)) { note in
            guard let i = note.object as? Int, flat.indices.contains(i) else { return }
            let entry = flat[i]
            Task {
                do {
                    let url = try await GalleryActions.shareableFile(for: entry)
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                    appLog("Debug export #\(i): \(url.lastPathComponent) \(size) bytes (expected \(entry.item?.fileSize ?? -1))")
                } catch {
                    AppLog.shared.error("Debug export #\(i) failed: \(error.localizedDescription)")
                }
            }
        }
        #endif
        .onDisappear { commandToken.map(navigation.commands.unsubscribe) }
        .confirmationDialog("Delete \(confirmDelete.count.formatted()) item\(confirmDelete.count == 1 ? "" : "s")?",
                            isPresented: Binding(get: { !confirmDelete.isEmpty }, set: { if !$0 { confirmDelete = [] } })) {
            let entries = confirmDelete
            let onMac = entries.filter { $0.asset != nil }
            if !onMac.isEmpty {
                Button("Remove \(onMac.count.formatted()) from This Mac", role: .destructive) {
                    Task { await MacActions.deleteFromMac(onMac, toast: toast) }
                }
            }
            Button(onMac.isEmpty ? "Delete from \(StorageWords.current.name)" : "Delete Everywhere", role: .destructive) {
                Task { await MacActions.deleteEverywhere(entries, toast: toast); afterDelete(entries) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let onMac = confirmDelete.filter { $0.asset != nil }
            let unsafe = EntryActions(entries: confirmDelete).unsafeOnMac
            if onMac.isEmpty {
                Text("Moves them to Recently Deleted in Lelvo for 30 days, then deletes them from \(StorageWords.current.yourLibrary).")
            } else {
                Text("Remove from This Mac keeps backed-up items in \(StorageWords.current.yourLibrary). Delete Everywhere also moves them to Recently Deleted in Lelvo, where they stay for 30 days."
                     + (unsafe > 0 ? " \(unsafe.formatted()) of these aren't backed up yet and will be lost once Recently Deleted in Photos is emptied." : ""))
            }
        }
        .sheet(isPresented: Binding(get: { !addingToAlbum.isEmpty }, set: { if !$0 { addingToAlbum = [] } })) {
            let entries = addingToAlbum
            AddToAlbumView(count: entries.count) { id, title in
                Task { await MacActions.addToAlbum(entries, albumId: id, title: title, toast: toast) }
            }
        }
        .sheet(isPresented: Binding(get: { !sharingEntries.isEmpty }, set: { if !$0 { sharingEntries = [] } })) {
            let entries = sharingEntries
            let defaultTitle = entries.count == 1
                ? (entries.first?.item?.filename ?? "Shared photo")
                : "\(entries.count) shared photos"
            CreateShareLinkSheet(entries: entries, defaultTitle: defaultTitle)
        }
        .sheet(isPresented: $showJumpToDate) {
            JumpToDateSheet(datesNewestFirst: flat.compactMap(\.date)) { fraction in
                jumpToFraction(fraction)
            }
            .frame(minWidth: 360, minHeight: 320)
        }
        .sheet(isPresented: Binding(get: { !pendingRemoveFromPhone.isEmpty }, set: { if !$0 { pendingRemoveFromPhone = [] } })) {
            RemoveFromPhoneAfterLockSheet(
                entries: pendingRemoveFromPhone,
                onKeep: { pendingRemoveFromPhone = [] },
                onDeleteFromPhotos: {
                    let items = RemoveFromPhoneAfterLockSheet.mediaItems(from: pendingRemoveFromPhone)
                    pendingRemoveFromPhone = []
                    Task { await removeLockedFromMac(items) }
                }
            )
            .frame(width: 380)
        }
        .sheet(isPresented: $showPlusPaywall) {
            PlusPaywallView(context: .lockedFolder)
        }
    }

    private func removeLockedFromMac(_ items: [MediaItem]) async {
        toast.progress("Deleting from Photos…")
        do {
            let gone = try await AppEnvironment.shared.freeUpSpace.delete(items, requireFreshVerification: false)
            if gone.isEmpty {
                toast.show(.info, "Nothing deleted from Photos", detail: "Couldn’t confirm every file in \(StorageWords.current.name). Try Free Up Space later.")
            } else {
                toast.show(.success, "Deleted from Photos on This Mac",
                           detail: "Still in Locked Folder and \(StorageWords.current.name).")
                await model.reload()
            }
        } catch {
            toast.show(.failure, "Couldn't delete from Photos", detail: (error as? LocalizedError)?.errorDescription)
        }
    }

    /// The user album this view shows, if any. Smart albums (Videos, Live Photos) have no Remove from Album.
    private var userAlbum: String? {
        if case .album(_, let t) = item { return t }
        return nil
    }

    private var userAlbumMeta: (title: String, localId: String?, cloudKey: String?)? {
        if case .album(let title, _, let cloudKey, let albumId)? = filter, case .album = item {
            return (title, albumId, cloudKey)
        }
        if case .album(let id, let title) = item {
            return (title, id, nil)
        }
        return nil
    }

    private var filterSize: Int {
        if case .album(_, let ids, _, _)? = filter { return ids.count }
        if case .matching(_, let ids)? = filter { return ids.hashValue }
        return -1
    }

    private var subtitle: String {
        if let e = viewerEntry {
            return [Format.date(e.date, style: .none, time: .short), e.badge.label].joined(separator: " · ")
        }
        guard ready else { return "" }
        if let facts = albumFacts, !selecting { return facts.detail }
        let videos = videoCount, photos = photoCount
        var parts: [String] = []
        if photos > 0 { parts.append("\(photos.formatted()) Photo\(photos == 1 ? "" : "s")") }
        if videos > 0 { parts.append("\(videos.formatted()) Video\(videos == 1 ? "" : "s")") }
        if selecting { parts.append("\(selection.count.formatted()) selected") }
        return parts.joined(separator: ", ")
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if !model.loaded || !ready {
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if flat.isEmpty {
            emptyState
        } else {
            grid
        }
    }

    private var grid: some View {
        MacPhotoGrid(sections: sections, dataVersion: dataVersion, tileSize: CGFloat(tileSize), grouping: grouping,
                     selecting: selecting, selection: selection, cursorId: cursorId,
                     scrollTarget: scrollRequest, scrollToken: scrollToken,
                     onClick: { entry, modifiers in click(entry, modifiers: modifiers) },
                     onKey: { key, modifiers in handle(key, modifiers: modifiers) },
                     menu: { contextMenu(for: $0) },
                     onToggleSection: { toggleSection($0) },
                     onMagnify: { amount in tileSize = min(Self.tileRange.upperBound, max(Self.tileRange.lowerBound, tileSize * (1 + amount))) },
                     dragEntries: { entry in
                         guard item != .locked, !LockedFolderStore.shared.hidesFromTimeline(entry) else { return [] }
                         return selecting && selection.contains(entry.id) ? selectedEntries : [entry]
                     },
                     onColumns: { columns = $0 },
                     onBackgroundClick: { if !selecting { cursorId = nil } },
                     onMarquee: { selecting = true; selection = $0 })
    }

    @ViewBuilder private var emptyState: some View {
        if filter != nil {
            ContentUnavailableView {
                Label("Nothing in \(item.title)", systemImage: item.symbol)
            } description: {
                Text(item == .notBackedUp ? "Everything in Photos on this Mac is in \(StorageWords.current.yourLibrary)." : "Items appear here as you add and back up photos.")
            }
        } else {
            switch model.authorization {
            case .denied, .restricted:
                ContentUnavailableView {
                    Label("No access to Photos", systemImage: "photo.badge.exclamationmark")
                } description: {
                    Text("Allow Lelvo in System Settings → Privacy & Security → Photos to back up and browse this Mac's library. Your cloud items appear here after a restore.")
                } actions: {
                    Button("Open System Settings") { PlatformActions.openPhotoSettings() }.buttonStyle(.borderedProminent)
                }
            case .notDetermined:
                ContentUnavailableView {
                    Label("Allow access to Photos", systemImage: "photo.on.rectangle")
                } description: {
                    Text("Lelvo shows your Photos library and \(StorageWords.current.yourLibrary) in one timeline.")
                } actions: {
                    Button("Continue") {
                        Task {
                            _ = await PhotoLibraryService.requestAuthorization()
                            model.registerForChangesIfNeeded()
                            await model.reload()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            default:
                ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle",
                                       description: Text("Photos on this Mac and everything in \(StorageWords.current.yourLibrary) show up here."))
            }
        }
    }

    @ViewBuilder private var bottomOverlay: some View {
        VStack(spacing: 10) {
            if let t = toast.current {
                ToastView(toast: t).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if viewerId == nil && selecting {
                selectionBar.transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, DS.Spacing.lg)
        .motion(Motion.standard, value: toast.current)
        .motion(Motion.standard, value: selecting)
    }

    // MARK: - Selection bar

    private var selectionBar: some View {
        let actions = selectedActions
        return HStack(spacing: 6) {
            Button { endSelecting() } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
                .buttonStyle(.borderless)
                .help("Done (Esc)")
                .accessibilityLabel("Done")
            Text(selection.isEmpty ? "Select items" : "\(selection.count.formatted()) selected")
                .font(.callout.weight(.semibold).monospacedDigit())
                .padding(.trailing, 6)
            Divider().frame(height: 18)
            Button(selection.count == flat.count ? "Deselect All" : "Select All") {
                if selection.count == flat.count { selection.removeAll() } else { selectAll() }
            }
            .buttonStyle(.borderless)
            if item == .locked {
                // Google Photos: no share / export / album / trash from Locked — only move out.
                barButton("Remove from Locked", "lock.open") {
                    LockedFolderStore.shared.unlockEntries(selectedEntries)
                    endSelecting()
                }
                .disabled(selection.isEmpty)
            } else {
                barButton("Share", "square.and.arrow.up") { Task { await MacActions.share(selectedEntries, toast: toast) } }
                    .disabled(selection.isEmpty)
                barButton("Export", "square.and.arrow.down.on.square") { Task { await MacActions.export(selectedEntries, toast: toast) } }
                    .disabled(selection.isEmpty)
                barButton("Add to Album", "rectangle.stack.badge.plus") { addingToAlbum = selectedEntries }
                    .disabled(selection.isEmpty)
                if let album = userAlbum {
                    barButton("Remove from Album", "rectangle.stack.badge.minus") {
                        let chosen = selectedEntries
                        endSelecting()
                        let meta = userAlbumMeta
                        Task { await MacActions.removeFromAlbum(chosen, title: meta?.title ?? album, localAlbumId: meta?.localId, cloudKey: meta?.cloudKey, toast: toast); await model.reload() }
                    }
                    .disabled(selection.isEmpty)
                }
                let allFavorite = GalleryActions.allFavorite(selectedEntries)
                barButton(allFavorite ? "Unfavorite" : "Favorite", allFavorite ? "heart.slash" : "heart") {
                    let chosen = selectedEntries
                    Task { await MacActions.setFavorite(chosen, !allFavorite, toast: toast) }
                }
                .disabled(selection.isEmpty)
                if !actions.downloadable.isEmpty {
                    barButton("Save to Photos", "photo.badge.plus") { Task { await MacActions.saveToPhotos(actions.downloadable, toast: toast) } }
                }
                if !actions.notBackedUp.isEmpty {
                    barButton("Back Up \(actions.notBackedUp.count)", "icloud.and.arrow.up") {
                        Task { await MacActions.backUp(actions.notBackedUp, toast: toast) }
                    }
                    .foregroundStyle(Color.accentColor)
                }
                Button { confirmDelete = selectedEntries } label: { Image(systemName: "trash").frame(width: 22, height: 22) }
                .buttonStyle(.borderless)
                .disabled(actions.inCloud.isEmpty && actions.onMac.isEmpty)
                .help("Delete")
                .accessibilityLabel("Delete")
            }
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }

    private func barButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon).padding(.horizontal, 4)
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
    }

    @ViewBuilder private func deleteButtons(_ actions: EntryActions) -> some View {
        Button("Add to Album…", systemImage: "rectangle.stack.badge.plus") { addingToAlbum = actions.entries }
        if let album = userAlbum {
            Button("Remove from Album", systemImage: "rectangle.stack.badge.minus") {
                let meta = userAlbumMeta
                Task { await MacActions.removeFromAlbum(actions.entries, title: meta?.title ?? album, localAlbumId: meta?.localId, cloudKey: meta?.cloudKey, toast: toast); await model.reload() }
            }
        }
        let allFavorite = GalleryActions.allFavorite(actions.entries)
        Button(allFavorite ? "Unfavorite" : "Favorite", systemImage: allFavorite ? "heart.slash" : "heart") {
            Task { await MacActions.setFavorite(actions.entries, !allFavorite, toast: toast) }
        }
        Divider()
        Button("Delete…", systemImage: "trash") { confirmDelete = actions.entries }
            .disabled(actions.inCloud.isEmpty && actions.onMac.isEmpty)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if viewerId != nil {
            ToolbarItem(placement: .navigation) {
                Button { closeViewer() } label: { Label("Back", systemImage: "chevron.left") }
                    .help("Back to \(item.title) (Esc)")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if viewerId == nil, let facts = albumFacts, !selecting {
                if facts.story != nil {
                    Button { play(facts) } label: { Label("Play", systemImage: "play.fill") }
                        .help("Play the album's best photos as a story")
                }
                if facts.hasPlaces {
                    Button { showingAlbumMap = true } label: { Label("Show on Map", systemImage: "map") }
                        .help("Show where these photos were taken")
                }
            }
            if viewerId == nil {
                ZoomControl(tileSize: $tileSize, range: Self.tileRange)
                Spacer()
                if flat.count > 1 {
                    Button { showJumpToDate = true } label: { Label("Jump to date", systemImage: "calendar") }
                        .help("Jump to a month in the timeline")
                }
                Button(selecting ? "Done" : "Select") { selecting ? endSelecting() : startSelecting() }
                    .help(selecting ? "Stop selecting (Esc)" : "Select several photos")
                    .disabled(flat.isEmpty)
            }
            backupButton
            let actions = targetActions
            let isLockedView = item == .locked || targets.contains { LockedFolderStore.shared.hidesFromTimeline($0) }
            if !isLockedView {
                Button { Task { await MacActions.share(targets, toast: toast) } } label: { Label("Share", systemImage: "square.and.arrow.up") }
                    .disabled(targets.isEmpty)
                    .help("Share")
                Button { Task { await MacActions.download(targets, toast: toast) } } label: { Label("Download", systemImage: "arrow.down.circle") }
                    .disabled(targets.isEmpty)
                    .help(targets.count > 1 ? "Download \(targets.count) items to your Downloads folder" : "Download to your Downloads folder")
                if viewerId != nil {
                    if !actions.downloadable.isEmpty {
                        Button { Task { await MacActions.saveToPhotos(actions.downloadable, toast: toast) } } label: {
                            Label("Save to Photos", systemImage: "photo.badge.plus")
                        }
                        .help("Save to Photos on this Mac")
                    }
                    Menu {
                        if targets.count == 1, let single = targets.first, !single.isVideo {
                            Button("Share Without Location & Info…", systemImage: "location.slash") {
                                Task { await MacActions.safeShare(single, toast: toast) }
                            }
                            Divider()
                        }
                        Button("Export…", systemImage: "square.and.arrow.down.on.square") { Task { await MacActions.export(targets, toast: toast) } }
                        Button("Export Unmodified Original…", systemImage: "doc.on.doc") { Task { await MacActions.export(targets, toast: toast, originals: true) } }
                        Divider()
                        deleteButtons(actions)
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                    .menuIndicator(.hidden)
                }
            }
            Button { showInfo.toggle() } label: { Label("Info", systemImage: "info.circle") }
                .help("Show Info (⌘I)")
        }
    }

    @ViewBuilder private var backupButton: some View {
        let actions = targetActions
        if !actions.notBackedUp.isEmpty {
            Button { Task { await MacActions.backUp(actions.notBackedUp, toast: toast) } } label: {
                Label(actions.notBackedUp.count == 1 ? "Back Up" : "Back Up \(actions.notBackedUp.count)", systemImage: "icloud.and.arrow.up")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .help("Back up to \(StorageWords.current.yourLibrary)")
        } else if activity.isRunning {
            Button { navigation.selection = .backup } label: {
                HStack(spacing: 6) {
                    ProgressView(value: Double(activity.done), total: Double(max(activity.total, 1)))
                        .progressViewStyle(.circular).controlSize(.mini)
                    Text(activity.total > 0 ? "\(activity.remaining.formatted()) left" : "Preparing…").monospacedDigit()
                }
            }
            .help("Backing up — open Backup")
        } else if (index.counts[.notBackedUp] ?? 0) > 0 && viewerId == nil {
            Button { if AppModel.shared.storageReadyForBackup() { ContinuedBackup.start(everything: true) } } label: {
                Label("Back Up Now", systemImage: "icloud.and.arrow.up").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .help("Back up everything that isn't in \(StorageWords.current.yourLibrary) yet (⌘B)")
        }
    }

    // MARK: - Context menu and drag

    private func contextMenu(for entry: GalleryEntry) -> [GridMenuItem] {
        let group = selecting && selection.contains(entry.id) ? selectedEntries : [entry]
        let actions = EntryActions(entries: group)
        var items: [GridMenuItem] = []
        if group.count == 1 {
            items.append(GridMenuItem(title: "Open", symbol: "arrow.up.left.and.arrow.down.right") { open(entry) })
            items.append(GridMenuItem(title: "Get Info", symbol: "info.circle") { cursorId = entry.id; showInfo = true })
            items.append(.separator)
        }
        if item == .locked {
            // Google Photos: Locked Folder content stays inside until deliberately moved out.
            items.append(GridMenuItem(title: "Remove from Locked Folder", symbol: "lock.open") {
                LockedFolderStore.shared.unlockEntries(group)
            })
            return items
        }
        items.append(GridMenuItem(title: "Share…", symbol: "square.and.arrow.up") { Task { await MacActions.share(group, toast: toast) } })
        if PlusStore.offered && PlusReleaseFlags.encryptedSharing,
           StorageCapabilities.forKind(AppEnvironment.shared.library.location?.kind ?? .telegram).supportsPublicShareLinks
            || GoogleSignIn.isSignedIn {
            items.append(GridMenuItem(title: "Create Encrypted Link…", symbol: "link.badge.plus") {
                sharingEntries = group
            })
        }
        items.append(GridMenuItem(title: group.count == 1 ? "Download" : "Download \(group.count) Items", symbol: "arrow.down.circle") {
            Task { await MacActions.download(group, toast: toast) }
        })
        items.append(GridMenuItem(title: group.count == 1 ? "Copy" : "Copy \(group.count) Items", symbol: "doc.on.clipboard") {
            Task { await MacActions.copy(group, toast: toast) }
        })
        items.append(GridMenuItem(title: group.count == 1 ? "Export to Folder…" : "Export \(group.count) Items to Folder…",
                                  symbol: "square.and.arrow.down.on.square") { Task { await MacActions.export(group, toast: toast) } })
        items.append(GridMenuItem(title: "Export Unmodified Original…", symbol: "doc.on.doc") {
            Task { await MacActions.export(group, toast: toast, originals: true) }
        })
        if !actions.downloadable.isEmpty {
            items.append(GridMenuItem(title: "Save to Photos", symbol: "photo.badge.plus") {
                Task { await MacActions.saveToPhotos(actions.downloadable, toast: toast) }
            })
        }
        if !actions.notBackedUp.isEmpty {
            items.append(GridMenuItem(title: actions.notBackedUp.count == 1 ? "Back Up" : "Back Up \(actions.notBackedUp.count) Items",
                                      symbol: "icloud.and.arrow.up") { Task { await MacActions.backUp(actions.notBackedUp, toast: toast) } })
        }
        items.append(GridMenuItem(title: "Add to Album…", symbol: "rectangle.stack.badge.plus") { addingToAlbum = group })
        if let album = userAlbum {
            items.append(GridMenuItem(title: "Remove from Album", symbol: "rectangle.stack.badge.minus") {
                let meta = userAlbumMeta
                Task { await MacActions.removeFromAlbum(group, title: meta?.title ?? album, localAlbumId: meta?.localId, cloudKey: meta?.cloudKey, toast: toast); await model.reload() }
            })
        }
        let allFavorite = GalleryActions.allFavorite(group)
        items.append(GridMenuItem(title: allFavorite ? "Unfavorite" : "Favorite", symbol: allFavorite ? "heart.slash" : "heart") {
            Task { await MacActions.setFavorite(group, !allFavorite, toast: toast) }
        })
        if PlusStore.offered { items.append(GridMenuItem(title: "Move to Locked Folder", symbol: "lock.fill") {
            guard PlusStore.shared.isPlus else {
                showPlusPaywall = true
                return
            }
            // Locking backs the photos up first; with no storage that would queue them for a library that doesn't exist.
            guard AppModel.shared.storageReadyForBackup() else { return }
            // Google Photos: device auth before hiding.
            Task {
                do {
                    try await BiometricGate.unlock(reason: "Move to Locked folder")
                    LockedFolderStore.shared.lockEntries(group)
                    toast.show(.success, "Moved to Locked Folder")
                    let removable = RemoveFromPhoneAfterLockSheet.removable(group)
                    if !removable.isEmpty { pendingRemoveFromPhone = removable }
                } catch BiometricGate.Failure.cancelled {
                    // quiet
                } catch {
                    toast.show(.failure, "Couldn't move", detail: (error as? LocalizedError)?.errorDescription)
                }
            }
        }) }
        items.append(.separator)
        items.append(GridMenuItem(title: "Delete…", symbol: "trash", enabled: !actions.inCloud.isEmpty || !actions.onMac.isEmpty) {
            confirmDelete = group
        })
        return items
    }

    // MARK: - Data

    private func recompute() async {
        let folder = LockedFolderStore.shared
        let filter = self.filter
        let grouping = self.grouping
        let entries: [GalleryEntry] = {
            if filter?.needsAllEntries == true {
                return model.allEntries.filter { folder.hidesFromTimeline($0) }
            }
            return model.entries
        }()
        let wantsFacts = item.isAlbum
        let (flat, sections, facts) = await Task.detached(priority: .userInitiated) { () -> ([GalleryEntry], [GallerySection], AlbumHeaderFacts?) in
            let flat: [GalleryEntry]
            if case .locked = filter {
                flat = entries
            } else {
                flat = filter.map { f in entries.filter(f.matches) } ?? entries
            }
            return (flat, GalleryModel.group(flat, grouping: grouping), wantsFacts && !flat.isEmpty ? AlbumHeaderFacts.make(flat) : nil)
        }.value
        guard !Task.isCancelled else { return }
        var positions: [String: Int] = [:]
        positions.reserveCapacity(flat.count)
        for (i, e) in flat.enumerated() { positions[e.id] = i }
        self.flat = flat
        self.sections = sections
        self.positions = positions
        if facts != albumFacts { albumFacts = facts }
        videoCount = flat.reduce(0) { $0 + ($1.isVideo ? 1 : 0) }
        photoCount = flat.count - videoCount
        dataVersion += 1
        selection = selection.filter { positions[$0] != nil }
        refreshSelected()
        if let v = viewerId, positions[v] == nil { viewerId = nil }
        ready = true
    }

    private func play(_ facts: AlbumHeaderFacts) {
        guard let story = facts.story else { return }
        playingAlbum = MemoriesModel.Card(memory: story, title: item.title, subtitle: facts.detail)
    }

    // MARK: - Selection

    /// Click opens, like Photos on iPhone. In Select mode (or with ⌘ / ⇧) it picks instead.
    private func click(_ entry: GalleryEntry, modifiers flags: NSEvent.ModifierFlags) {
        if !selecting && (flags.contains(.command) || flags.contains(.shift)) {
            selecting = true
            selection = cursorId.map { [$0] } ?? []
            anchorId = cursorId
        }
        guard selecting else {
            open(entry)
            return
        }
        if flags.contains(.shift), let anchor = anchorId, let a = positions[anchor], let b = positions[entry.id] {
            selection.formUnion(flat[min(a, b)...max(a, b)].map(\.id))
        } else {
            if selection.contains(entry.id) { selection.remove(entry.id) } else { selection.insert(entry.id) }
            anchorId = entry.id
        }
        cursorId = entry.id
    }

    private func startSelecting() {
        selection.removeAll()
        anchorId = nil
        withAnimation(.snappy) { selecting = true }
    }

    private func endSelecting() {
        withAnimation(.snappy) { selecting = false }
        selection.removeAll()
        anchorId = nil
    }

    private func clearSelection() {
        selection.removeAll()
        anchorId = nil
        cursorId = nil
    }

    private func selectAll() {
        selecting = true
        selection = Set(flat.map(\.id))
    }

    private func toggleSection(_ section: GallerySection) {
        selecting = true
        let ids = Set(section.entries.map(\.id))
        if ids.isSubset(of: selection) { selection.subtract(ids) } else { selection.formUnion(ids) }
    }

    private func moveCursor(_ key: KeyEquivalent, extend: Bool) {
        guard !flat.isEmpty else { return }
        let current = (cursorId ?? selection.first).flatMap { positions[$0] }
        let next: Int
        if let i = current {
            switch key {
            case .leftArrow: next = max(0, i - 1)
            case .rightArrow: next = min(flat.count - 1, i + 1)
            case .upArrow: next = max(0, i - columns)
            default: next = min(flat.count - 1, i + columns)
            }
        } else {
            next = 0
        }
        let id = flat[next].id
        if extend {
            if !selecting { selecting = true; anchorId = cursorId ?? id }
            if let anchor = anchorId, let a = positions[anchor] {
                selection = Set(flat[min(a, next)...max(a, next)].map(\.id))
            }
        } else if !selecting {
            anchorId = id
        }
        cursorId = id
        scroll(to: id)
    }

    private func scroll(to id: String) {
        scrollRequest = id
        scrollToken += 1
    }

    /// Same newest-first fraction the iOS scrubber uses; scrolls the grid to that spot.
    private func jumpToFraction(_ fraction: CGFloat) {
        guard flat.count > 1 else { return }
        let i = min(max(Int((fraction * CGFloat(flat.count - 1)).rounded(.towardZero)), 0), flat.count - 1)
        scroll(to: flat[i].id)
    }

    private func handle(_ key: GridKey, modifiers: NSEvent.ModifierFlags) {
        switch key {
        case .left: moveCursor(.leftArrow, extend: modifiers.contains(.shift))
        case .right: moveCursor(.rightArrow, extend: modifiers.contains(.shift))
        case .up: moveCursor(.upArrow, extend: modifiers.contains(.shift))
        case .down: moveCursor(.downArrow, extend: modifiers.contains(.shift))
        case .open:
            guard let id = cursorId ?? selection.first, let i = positions[id] else { return }
            if selecting {
                if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            } else {
                open(flat[i])
            }
        case .escape: selecting ? endSelecting() : clearSelection()
        case .delete:
            guard item != .locked, !targets.contains(where: { LockedFolderStore.shared.hidesFromTimeline($0) }) else { return }
            let actions = EntryActions(entries: targets)
            if !actions.inCloud.isEmpty || !actions.onMac.isEmpty { confirmDelete = targets }
        case .selectAll: selectAll()
        case .copy:
            guard item != .locked, !targets.contains(where: { LockedFolderStore.shared.hidesFromTimeline($0) }) else { return }
            if !targets.isEmpty { Task { await MacActions.copy(targets, toast: toast) } }
        }
    }

    // MARK: - Viewer

    private func open(_ entry: GalleryEntry) {
        cursorId = entry.id
        viewerId = entry.id
    }

    private func closeViewer() {
        guard let id = viewerId else { return }
        viewerId = nil
        cursorId = id
    }

    private func afterDelete(_ entries: [GalleryEntry]) {
        let ids = Set(entries.map(\.id))
        selection.subtract(ids)
        if let v = viewerId, ids.contains(v), viewerEntry?.isCloudOnly == true {
            // The page is gone with the item: move to its neighbour like Photos does.
            if let i = positions[v] { viewerId = flat.indices.contains(i + 1) ? flat[i + 1].id : (i > 0 ? flat[i - 1].id : nil) }
        }
    }

    private func subscribeCommands() {
        guard commandToken == nil else { return }
        commandToken = navigation.commands.subscribe { command in
            switch command {
            case .zoomIn:
                guard viewerId == nil else { return false }
                withAnimation(.snappy) { tileSize = min(Self.tileRange.upperBound, tileSize * 1.25) }
            case .zoomOut:
                guard viewerId == nil else { return false }
                withAnimation(.snappy) { tileSize = max(Self.tileRange.lowerBound, tileSize / 1.25) }
            case .toggleInfo: showInfo.toggle()
            case .selectAll: selectAll()
            case .find: return false
            case .refresh:
                Task { await model.reload() }
            }
            return true
        }
    }
}

/// − slider + like Photos' toolbar.
struct ZoomControl: View {
    @Binding var tileSize: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 6) {
            Button { withAnimation(.snappy) { tileSize = max(range.lowerBound, tileSize / 1.25) } } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(.borderless)
            .help("Zoom Out (⌘−)")
            Slider(value: $tileSize, in: range)
                .controlSize(.small)
                .frame(width: 110)
            Button { withAnimation(.snappy) { tileSize = min(range.upperBound, tileSize * 1.25) } } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("Zoom In (⌘+)")
        }
        .padding(.horizontal, 4)
    }
}
