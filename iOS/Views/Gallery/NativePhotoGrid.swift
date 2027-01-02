import SwiftUI
import UIKit
import LelvoCore

/// The iPhone photo grid on UICollectionView, like Photos: recycled cells, thumbnails loaded ahead of the scroll,
/// pinch to change columns, swipe-to-select as in Photos, long-press to start selecting, and the viewer opening
/// with the system zoom transition from the tapped tile (iOS 18+). Everything around it stays SwiftUI.
struct NativePhotoGrid: UIViewRepresentable {
    let entries: [GalleryEntry]
    let sections: [GallerySection]
    /// Bumped whenever `sections` changes, so unrelated SwiftUI updates never touch the collection view.
    let dataVersion: Int
    /// Non-empty when only a small set of entries changed content in-place (e.g. backup badge updated),
    /// skipping full 27k-entry `GridSnapshot` dictionary rebuilds.
    var patchedEntries: [GalleryEntry] = []
    @Binding var columns: Int
    let grouping: GalleryModel.Grouping
    let selecting: Bool
    @Binding var selection: Set<String>
    /// Scroll the grid to this point in the timeline (0 top … 1 bottom). Applied when `scrubToken` changes.
    let scrubFraction: CGFloat
    let scrubToken: Int
    let motion: GridMotion
    var onLongPress: (GalleryEntry) -> Void
    var onViewerPage: (String) -> Void
    var onRefresh: (() async -> Void)? = nil
    /// An album's cover and buttons above the tiles (`AlbumHeaderView`). It scrolls away with the photos.
    var header: AnyView? = nil
    /// Whether the header has scrolled up under the navigation bar, so the bar can show the album's name. Called only
    /// when that changes.
    var onHeaderScrolledAway: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let c = context.coordinator
        let cv = GridCollectionView(frame: .zero, collectionViewLayout: c.layout)
        cv.onLayout = { [weak c, weak cv] in
            guard let c, let cv else { return }
            c.layoutHeader(cv)
        }
        cv.backgroundColor = .systemBackground
        // No edge effect behind the tab bar, like Photos: on iOS 27.2 it darkens the photos there to a black strip, even
        // in its soft style (#100). The glass bar keeps itself readable. The automatic bottom inset stays, so photos
        // scroll under the bar but the last row still stops above it and can be tapped (#103).
        if #available(iOS 26.0, *) { cv.bottomEdgeEffect.isHidden = true }
        cv.showsVerticalScrollIndicator = false
        cv.alwaysBounceVertical = true
        cv.allowsMultipleSelection = true
        cv.allowsMultipleSelectionDuringEditing = true
        cv.delegate = c
        cv.prefetchDataSource = c
        cv.accessibilityIdentifier = "galleryGrid"
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinched(_:)))
        cv.addGestureRecognizer(pinch)
        // Guarded by `pinchActive`/`pinchEnded` inside `tapped` instead of `require(toFail: pinch)`, so single-finger
        // taps fire immediately without waiting for the 2-finger pinch recognizer to fail.
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        cv.addGestureRecognizer(tap)
        let press = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.longPressed(_:)))
        press.minimumPressDuration = 0.4
        cv.addGestureRecognizer(press)
        // The grid scrolls only once a swipe across the tiles has been ruled out.
        let swipe = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.swiped(_:)))
        swipe.maximumNumberOfTouches = 1
        swipe.delegate = c
        cv.addGestureRecognizer(swipe)
        cv.panGestureRecognizer.require(toFail: swipe)
        if onRefresh != nil {
            let refresh = UIRefreshControl()
            refresh.addTarget(c, action: #selector(Coordinator.pulledToRefresh(_:)), for: .valueChanged)
            cv.refreshControl = refresh
        }
        c.attach(cv)
        return cv
    }

    func updateUIView(_ cv: UICollectionView, context: Context) {
        context.coordinator.update(self)
    }

    static func dismantleUIView(_ uiView: UICollectionView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching, UIGestureRecognizerDelegate {
        var parent: NativePhotoGrid
        private weak var collectionView: UICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<String, String>?
        private var entries: [String: GalleryEntry] = [:]
        private var sections: [String: GallerySection] = [:]
        private var appliedVersion = -1
        private var appliedColumns = 0
        private var appliedScrub = -1
        private var appliedSelecting = false
        private var appliedGrouping: GalleryModel.Grouping = .day
        private var viewerCurrentId: String?
        let layout: PinchGridLayout

        private var observers: [NSObjectProtocol] = []

        @objc func pulledToRefresh(_ sender: UIRefreshControl) {
            guard let onRefresh = parent.onRefresh else { sender.endRefreshing(); return }
            Task { @MainActor in
                await onRefresh()
                sender.endRefreshing()
            }
        }

        init(_ parent: NativePhotoGrid) {
            self.parent = parent
            appliedColumns = parent.columns
            appliedGrouping = parent.grouping
            layout = PinchGridLayout(columns: parent.columns)
            super.init()
            // The grid is on screen again (tab switch, viewer closed): preload the cloud videos it shows.
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: .galleryDidAppear, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.preloadVisibleVideos() }
            })
            observers.append(nc.addObserver(forName: .viewerWillClose, object: nil, queue: .main) { [weak self] _ in
                // After the close animation; a cancelled swipe leaves the viewer up and the check below skips it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self?.preloadVisibleVideos() } }
            })
        }

        deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        func teardown() {
            activeOverlay?.finishImmediately()
            activeOverlay = nil
            swipeLink?.invalidate()
            swipeLink = nil
            swipe = nil
            settleLink?.invalidate()
            settleLink = nil
            pinchActive = false
            snapshotBuild?.cancel()
            snapshotBuild = nil
            headerHost?.view.removeFromSuperview()
            headerHost = nil
        }

        // MARK: Header (an album's cover)

        private var headerHost: UIHostingController<AnyView>?
        private var headerSize = (width: CGFloat(0), top: CGFloat(0), height: CGFloat(0))
        private var headerAway = false

        /// The header lives in the scroll view's top inset, above the first tile: it scrolls with the photos, and the
        /// layout, pinch, scrubber and paging maths, which all work from the adjusted inset, stay as they are.
        private func syncHeader(_ cv: UICollectionView) {
            guard parent.header != nil else {
                guard let host = headerHost else { return }
                host.view.removeFromSuperview()
                headerHost = nil
                headerSize = (0, 0, 0)
                cv.contentInset.top = 0
                return
            }
            if headerHost == nil {
                let host = UIHostingController(rootView: AnyView(EmptyView()))
                host.view.backgroundColor = .clear
                // It sits under the bars on purpose; the cover reaches up behind them and the words stay below.
                host.safeAreaRegions = []
                cv.addSubview(host.view)
                headerHost = host
            }
            layoutHeader(cv, force: true)
        }

        /// Measures and places the header. Cheap when nothing changed: it runs on every layout pass of the grid.
        func layoutHeader(_ cv: UICollectionView, force: Bool = false) {
            guard let host = headerHost, let header = parent.header else { return }
            let width = cv.bounds.width
            let top = cv.safeAreaInsets.top
            guard width > 0, force || width != headerSize.width || top != headerSize.top else { return }
            host.rootView = AnyView(header.environment(\.gridHeaderTopInset, top))
            let height = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
            headerSize = (width, top, height)
            host.view.frame = CGRect(x: 0, y: -height, width: width, height: height)
            let inset = max(height - top, 0)
            guard cv.contentInset.top != inset else { return }
            let atTop = cv.contentOffset.y <= -cv.adjustedContentInset.top + 1
            cv.contentInset.top = inset
            if atTop { cv.contentOffset.y = -cv.adjustedContentInset.top }
            refreshMarks(cv, force: true)
        }

        // MARK: Setup

        private var snapshotBuild: Task<Void, Never>?
        private var sectionIds: [String] = []
        private var marksKey: [Double] = []

        /// Where each year starts along the scrubber, measured like `scrollToFraction` moves: a section's top over the
        /// scroll range. Redone only when the data, columns, width or insets change; never per scroll frame.
        private func refreshMarks(_ cv: UICollectionView, force: Bool = false) {
            let inset = cv.adjustedContentInset
            let key = [Double(appliedVersion), Double(appliedColumns), Double(cv.bounds.width), Double(cv.bounds.height),
                       Double(inset.top), Double(inset.bottom)]
            guard force || key != marksKey else { return }
            marksKey = key
            let counts = sectionIds.map { sections[$0]?.entries.count ?? 0 }
            let (tops, height) = layout.sectionTops(counts: counts, width: cv.bounds.width)
            let range = height - cv.bounds.height + inset.top + inset.bottom
            guard range > 0, ScrubberTicks.isLongEnough(contentHeight: Double(height), viewportHeight: Double(cv.bounds.height)) else {
                if !parent.motion.yearMarks.isEmpty { parent.motion.yearMarks = [] }
                return
            }
            let calendar = Calendar.current
            var marks: [ScrubberMark] = []
            marks.reserveCapacity(sectionIds.count)
            for (i, id) in sectionIds.enumerated() {
                guard let date = sections[id]?.entries.first?.date, let top = tops[safe: i] else { continue }
                marks.append(ScrubberMark(year: calendar.component(.year, from: date), fraction: Double(top / range)))
            }
            parent.motion.yearMarks = marks
        }

        func attach(_ cv: UICollectionView) {
            collectionView = cv
            let cell = UICollectionView.CellRegistration<PhotoCell, String> { [weak self] cell, _, id in
                guard let self, let entry = self.entries[id] else { return }
                self.configure(cell, entry)
            }
            let header = UICollectionView.SupplementaryRegistration<PhotoSectionHeader>(elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, ip in
                guard let self, let id = self.sectionIds[safe: ip.section], let s = self.sections[id] else { return }
                self.configureHeader(view, section: s)
            }
            let ds = UICollectionViewDiffableDataSource<String, String>(collectionView: cv) { cv, ip, id in
                cv.dequeueConfiguredReusableCell(using: cell, for: ip, item: id)
            }
            ds.supplementaryViewProvider = { cv, _, ip in cv.dequeueConfiguredReusableSupplementary(using: header, for: ip) }
            dataSource = ds
            update(parent)
        }

        private func configure(_ cell: PhotoCell, _ entry: GalleryEntry) {
            let side = cell.bounds.width > 0 ? cell.bounds.width : (collectionView?.bounds.width ?? 390) / CGFloat(max(appliedColumns, 1))
            cell.configure(entry, side: side, pixels: ThumbnailPipeline.bucket(side * (collectionView?.traitCollection.displayScale ?? 3)),
                           selecting: parent.selecting, selected: (swipe?.selection ?? parent.selection).contains(entry.id))
        }

        // MARK: Updates from SwiftUI

        func update(_ p: NativePhotoGrid) {
            parent = p
            // Select mode ended under the finger (Done, or an action finished): the swipe must not bring the selection back.
            if swipe != nil, !p.selecting { endSwipe(publish: false); return }
            // Mid-pinch (fingers down or settling) or mid-swipe, changes wait until it lands.
            guard let cv = collectionView, !pinchActive, settleLink == nil, swipe == nil else { return }
            if p.columns != appliedColumns {
                // Columns picked from the menu: the tile at the top stays where it is.
                let keep = screenPosition(of: topVisibleItem(cv), in: cv)
                appliedColumns = p.columns
                layout.setColumns(p.columns)
                restore(keep, in: cv)
                refreshVisible()
            }
            if p.dataVersion != appliedVersion {
                // Regrouping (day ↔ month after a pinch) moves headers around; the tile at the top stays exactly where
                // it is on screen, which also holds while a finger is scrolling.
                let regrouping = p.grouping != appliedGrouping
                appliedVersion = p.dataVersion
                appliedGrouping = p.grouping
                if !regrouping && !p.patchedEntries.isEmpty && !sectionIds.isEmpty && snapshotBuild == nil
                    && p.sections.count == sectionIds.count {
                    // O(K) in-place badge update: patch only the 1–5 changed entries instead of rebuilding a
                    // 27,000-entry `GridSnapshot` dictionary on every upload!
                    for e in p.patchedEntries {
                        entries[e.id] = e
                    }
                    for s in p.sections where sections[s.id]?.entries.count == s.entries.count {
                        sections[s.id] = s
                    }
                    refreshVisible()
                } else {
                    apply(p.sections, in: cv, keepTopTile: regrouping)
                }
            }
            if p.selecting != appliedSelecting {
                appliedSelecting = p.selecting
                cv.isEditing = p.selecting
                refreshVisible()
            }
            syncSelection(cv)
            if p.scrubToken != appliedScrub {
                appliedScrub = p.scrubToken
                scrollToFraction(p.scrubFraction, in: cv)
            }
            syncHeader(cv)
            refreshMarks(cv)
        }

        private func apply(_ list: [GallerySection], in cv: UICollectionView, keepTopTile: Bool) {
            GridSnapshot.build(list, existingSectionIds: keepTopTile ? [] : sectionIds, existingSections: keepTopTile ? [:] : sections, task: &snapshotBuild) { [weak self] built in
                guard let self else { return }
                // Taken here, not when the build started: a large library builds in the background, and the user may
                // have scrolled since.
                let keep = keepTopTile ? self.screenPosition(of: self.topVisibleItem(cv), in: cv) : nil
                let applyChanges = {
                    self.entries = built.entries
                    self.sections = built.sections
                    self.sectionIds = built.sectionIds
                    if let snapshot = built.snapshot {
                        self.dataSource?.apply(snapshot, animatingDifferences: false)
                    }
                    self.restore(keep, in: cv)
                    self.refreshMarks(cv, force: true)
                    // Same ids with new content (e.g. a backup finished): update visible tiles and headers in place.
                    self.refreshVisible()
                    self.preloadVisibleVideos()
                }
                if keepTopTile {
                    // Smooth cross-dissolve when Day ↔ Month headers regroup after a pinch, instead of a jarring snap.
                    UIView.transition(with: cv, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: applyChanges)
                } else {
                    applyChanges()
                }
            }
        }

        private func refreshVisible() {
            guard let cv = collectionView, let ds = dataSource else { return }
            for ip in cv.indexPathsForVisibleItems {
                guard let cell = cv.cellForItem(at: ip) as? PhotoCell, let id = ds.itemIdentifier(for: ip), let e = entries[id] else { continue }
                configure(cell, e)
            }
            let ids = sectionIds
            for ip in cv.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader) {
                guard let header = cv.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: ip) as? PhotoSectionHeader,
                      let id = ids[safe: ip.section], let s = sections[id] else { continue }
                configureHeader(header, section: s)
            }
        }

        private func configureHeader(_ header: PhotoSectionHeader, section s: GallerySection) {
            let activeSelection = swipe?.selection ?? parent.selection
            let allSelected = !s.entries.isEmpty && s.entries.allSatisfy { activeSelection.contains($0.id) }
            header.configure(
                title: s.title,
                count: s.entries.count,
                large: parent.grouping != .day,
                selecting: parent.selecting,
                allSelected: allSelected,
                onToggleSelect: { [weak self] in
                    guard let self else { return }
                    let sectionIds = s.entries.map(\.id)
                    var next = self.parent.selection
                    if sectionIds.allSatisfy({ next.contains($0) }) {
                        next.subtract(sectionIds)
                    } else {
                        next.formUnion(sectionIds)
                    }
                    Haptics.selection()
                    self.parent.selection = next
                    if let cv = self.collectionView { self.syncSelection(cv) }
                    self.refreshVisible()
                }
            )
        }

        /// SwiftUI owns the selection; mirror it into the collection view (selectItem doesn't call the delegate).
        private func syncSelection(_ cv: UICollectionView) {
            guard let ds = dataSource else { return }
            let current = Set((cv.indexPathsForSelectedItems ?? []).compactMap { ds.itemIdentifier(for: $0) })
            guard current != parent.selection else { return }
            for id in current.subtracting(parent.selection) { if let ip = ds.indexPath(for: id) { cv.deselectItem(at: ip, animated: false) } }
            for id in parent.selection.subtracting(current) { if let ip = ds.indexPath(for: id) { cv.selectItem(at: ip, animated: false, scrollPosition: []) } }
            refreshVisible()
        }

        private func topVisibleItem(_ cv: UICollectionView) -> IndexPath? {
            let top = cv.contentOffset.y + cv.adjustedContentInset.top + 50
            return cv.indexPathsForVisibleItems
                .filter { (cv.layoutAttributesForItem(at: $0)?.frame.maxY ?? 0) > top }
                .min { ($0.section, $0.item) < ($1.section, $1.item) }
        }

        /// An item (by id, so it survives regrouping) and how far below the top of the screen it is.
        private func screenPosition(of ip: IndexPath?, in cv: UICollectionView) -> (id: String, screenY: CGFloat)? {
            guard let ip, let id = dataSource?.itemIdentifier(for: ip), let f = layout.layoutAttributesForItem(at: ip)?.frame else { return nil }
            return (id, f.minY - cv.contentOffset.y)
        }

        /// Scrolls by however much the item moved, so it's back at the same place on screen.
        private func restore(_ keep: (id: String, screenY: CGFloat)?, in cv: UICollectionView) {
            guard let keep, let ip = dataSource?.indexPath(for: keep.id), let f = layout.layoutAttributesForItem(at: ip)?.frame else { return }
            setOffset(f.minY - keep.screenY, in: cv)
        }

        private func setOffset(_ y: CGFloat, in cv: UICollectionView) {
            let inset = cv.adjustedContentInset
            let maxY = max(-inset.top, layout.collectionViewContentSize.height - cv.bounds.height + inset.bottom)
            let clamped = min(maxY, max(-inset.top, y))
            if abs(clamped - cv.contentOffset.y) > 0.25 { cv.contentOffset.y = clamped }
        }

        /// The same fraction the thumb shows while scrolling, so grabbing it doesn't jump to another date.
        private func scrollToFraction(_ fraction: CGFloat, in cv: UICollectionView) {
            let inset = cv.adjustedContentInset
            let minY = -inset.top
            let maxY = max(minY, cv.contentSize.height - cv.bounds.height + inset.bottom)
            let y = minY + (maxY - minY) * min(1, max(0, fraction))
            if abs(y - cv.contentOffset.y) > 0.5 { cv.setContentOffset(CGPoint(x: 0, y: y), animated: false) }
        }

        // MARK: Taps and selection

        /// A pinch must never count as a tap on the tile under the fingers.
        private var pinchActive = false
        private var pinchEnded = Date.distantPast

        /// Selection is only used in Select mode (tap and swipe-to-select); outside it, taps open the viewer.
        func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
            parent.selecting && !pinchActive && Date().timeIntervalSince(pinchEnded) > 0.35
        }

        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard !pinchActive, Date().timeIntervalSince(pinchEnded) > 0.35 else { return }
            let loc = g.location(in: collectionView)
            guard let cv = collectionView else { return }
            let ip = cv.indexPathForItem(at: loc)
            let id = ip.flatMap { dataSource?.itemIdentifier(for: $0) }
            let entry = id.flatMap { entries[$0] }
            debugLog("Grid tap: selecting=\(parent.selecting) hit=\(entry != nil) dragging=\(cv.isDragging) decel=\(cv.isDecelerating) kind=\(entry?.isVideo == true ? "video" : "photo")")
            guard !parent.selecting, let entry else { return }
            openViewer(entry, from: cv)
        }

        func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool {
            !pinchActive && Date().timeIntervalSince(pinchEnded) > 0.35
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard let id = dataSource?.itemIdentifier(for: indexPath), let entry = entries[id] else { return }
            _ = entry
            guard parent.selecting else { collectionView.deselectItem(at: indexPath, animated: false); return }
            parent.selection.insert(id)
            Haptics.selection()
            reconfigure(indexPath)
        }

        func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
            guard parent.selecting, let id = dataSource?.itemIdentifier(for: indexPath) else { return }
            parent.selection.remove(id)
            reconfigure(indexPath)
        }

        private func reconfigure(_ ip: IndexPath) {
            guard let cell = collectionView?.cellForItem(at: ip) as? PhotoCell, let id = dataSource?.itemIdentifier(for: ip), let e = entries[id] else { return }
            configure(cell, e)
        }

        @objc func longPressed(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, !parent.selecting, let cv = collectionView,
                  let ip = cv.indexPathForItem(at: g.location(in: cv)), let id = dataSource?.itemIdentifier(for: ip), let e = entries[id] else { return }
            parent.onLongPress(e)
        }

        // MARK: Swipe to select, like Photos

        /// A sideways swipe selects, an up-and-down one scrolls. Once it has begun the finger can go anywhere, and at the
        /// top or bottom edge the grid scrolls under it. Tiles change at once; SwiftUI (the whole screen, and a walk over
        /// every entry for the selection bar) hears about it a few times a second, because every tile would drop frames.
        private var swipe: SwipeSelection?
        private var swipeSectionStarts: [Int] = []
        private var swipeLink: CADisplayLink?
        private var swipeLastTick: CFTimeInterval = 0
        private var swipePublished: CFTimeInterval = 0
        private var swipeUnpublished = false
        private var swipeStartY: CGFloat = 0
        private var swipeCanScroll = false
        private weak var swipePan: UIPanGestureRecognizer?

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, let cv = collectionView, parent.selecting, !pinchActive, settleLink == nil else { return false }
            let v = pan.velocity(in: cv)
            guard abs(v.x) > abs(v.y) else { return false }
            return cv.indexPathForItem(at: swipeStart(pan, in: cv)) != nil
        }

        /// Where the finger came down: the recogniser only starts after it has moved a little.
        private func swipeStart(_ pan: UIPanGestureRecognizer, in cv: UICollectionView) -> CGPoint {
            let p = pan.location(in: cv), t = pan.translation(in: cv)
            return CGPoint(x: p.x - t.x, y: p.y - t.y)
        }

        @objc func swiped(_ g: UIPanGestureRecognizer) {
            guard let cv = collectionView else { return }
            switch g.state {
            case .began:
                beginSwipe(g, in: cv)
            case .ended:
                moveSwipe(to: g.location(in: cv), in: cv)
                endSwipe(publish: true)
            case .cancelled, .failed:
                endSwipe(publish: true)
            default:
                break // The display link follows the finger, also while it rests and the grid scrolls under it.
            }
        }

        private func beginSwipe(_ g: UIPanGestureRecognizer, in cv: UICollectionView) {
            guard let ds = dataSource, let ip = cv.indexPathForItem(at: swipeStart(g, in: cv)) else { return }
            let snapshot = ds.snapshot()
            var total = 0
            swipeSectionStarts = snapshot.sectionIdentifiers.map { id in
                defer { total += snapshot.numberOfItems(inSection: id) }
                return total
            }
            swipe = SwipeSelection(order: snapshot.itemIdentifiers, anchor: swipeSectionStarts[ip.section] + ip.item, selection: parent.selection)
            swipePan = g
            swipeStartY = g.location(in: cv).y - cv.contentOffset.y
            swipeCanScroll = false
            swipeUnpublished = true
            swipePublished = 0
            swipeLastTick = CACurrentMediaTime()
            reconfigure(ip)
            moveSwipe(to: g.location(in: cv), in: cv)
            Haptics.selection()
            let link = CADisplayLink(target: self, selector: #selector(swipeTick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            swipeLink = link
        }

        @objc private func swipeTick(_ link: CADisplayLink) {
            guard let cv = collectionView, let pan = swipePan, swipe != nil else { return }
            let now = CACurrentMediaTime()
            let dt = min(1.0 / 30, now - swipeLastTick)
            swipeLastTick = now
            let fingerY = pan.location(in: cv).y - cv.contentOffset.y
            // Starting near an edge must not scroll until the finger has really moved up or down.
            if abs(fingerY - swipeStartY) > 24 { swipeCanScroll = true }
            if swipeCanScroll {
                let speed = SwipeSelection.autoScrollSpeed(fingerY: fingerY, top: cv.adjustedContentInset.top,
                                                           bottom: cv.bounds.height - cv.adjustedContentInset.bottom)
                if speed != 0 { setOffset(cv.contentOffset.y + speed * dt, in: cv) }
            }
            moveSwipe(to: pan.location(in: cv), in: cv)
            if swipeUnpublished, now - swipePublished >= 0.1, let swipe {
                swipeUnpublished = false
                swipePublished = now
                parent.selection = swipe.selection
            }
        }

        private func moveSwipe(to point: CGPoint, in cv: UICollectionView) {
            // Off the sides or over the bars still means the nearest tile on screen.
            let visible = cv.bounds.inset(by: cv.adjustedContentInset)
            let p = CGPoint(x: min(visible.maxX - 1, max(visible.minX + 1, point.x)), y: min(visible.maxY - 1, max(visible.minY + 1, point.y)))
            // A header, or the gap at the end of a row: stay on the last tile.
            guard let ip = cv.indexPathForItem(at: p), let start = swipeSectionStarts[safe: ip.section],
                  let changed = swipe?.move(to: start + ip.item), !changed.isEmpty, let ds = dataSource else { return }
            swipeUnpublished = true
            let ids = Set(changed)
            for ip in cv.indexPathsForVisibleItems {
                if let id = ds.itemIdentifier(for: ip), ids.contains(id) { reconfigure(ip) }
            }
        }

        private func endSwipe(publish: Bool) {
            guard let finished = swipe else { return }
            swipeLink?.invalidate()
            swipeLink = nil
            swipe = nil
            swipeSectionStarts = []
            if publish { parent.selection = finished.selection }
            update(parent)
        }

        // MARK: Pinch to change columns, like Photos

        /// The tiles follow the fingers: the layout blends between the current column count and the next one, the
        /// tile under the fingers stays under them (and follows them up and down), a long pinch steps through several
        /// sizes, and letting go settles in 0.2 s. Everything is synchronous, so scrolling works the moment it lands.
        private var pinchBase: CGFloat = 1
        private var pinchProgress: CGFloat = 0
        private var pinchTarget: Int?
        private var pinchAnchor: (indexPath: IndexPath, screenY: CGFloat)?
        private var fingerStartY: CGFloat = 0
        private var fingerY: CGFloat = 0
        private var settleLink: CADisplayLink?
        private var settleFrom: CGFloat = 0
        private var settleTo: CGFloat = 0
        private var settleStart: CFTimeInterval = 0

        @objc func pinched(_ g: UIPinchGestureRecognizer) {
            guard let cv = collectionView else { return }
            switch g.state {
            case .began:
                // A new pinch while the last one settles: land that one first.
                finishSettle()
                pinchActive = true
                pinchBase = g.scale
                pinchProgress = 0
                pinchTarget = nil
                // Two fingers would also pan the grid; the pinch moves it instead (the anchor follows the fingers).
                cv.panGestureRecognizer.isEnabled = false
                let point = g.location(in: cv)
                fingerStartY = point.y - cv.contentOffset.y
                fingerY = fingerStartY
                if let ip = cv.indexPathForItem(at: point) ?? topVisibleItem(cv), let frame = layout.layoutAttributesForItem(at: ip)?.frame {
                    pinchAnchor = (ip, frame.midY - cv.contentOffset.y)
                }
            case .changed:
                fingerY = g.location(in: cv).y - cv.contentOffset.y
                let relative = g.scale / pinchBase
                let zoomIn = relative > 1
                let target = zoomIn ? max(1, appliedColumns - 1) : min(10, appliedColumns + 1)
                // Zooming in needs a wider spread of the fingers than zooming out, as in Photos.
                let progress = min(1, max(0, zoomIn ? (relative - 1) / 0.6 : (1 - relative) / 0.3))
                if target == appliedColumns || progress == 0 {
                    pinchTarget = nil
                    pinchProgress = 0
                    layout.setColumns(appliedColumns)
                } else if progress >= 1 {
                    // Fully there with the fingers still moving: lock this step in and continue with the next one.
                    Haptics.selection()
                    commitColumns(target)
                    pinchBase = g.scale
                    pinchTarget = nil
                    pinchProgress = 0
                } else {
                    pinchTarget = target
                    pinchProgress = progress
                    layout.setTransition(to: target, progress: progress)
                }
                keepAnchor(cv)
            case .ended, .cancelled, .failed:
                pinchActive = false
                cv.panGestureRecognizer.isEnabled = true
                guard pinchTarget != nil, pinchProgress > 0 else {
                    pinchDone()
                    return
                }
                // Settle by distance and by the speed of the fingers at release.
                let zoomIn = (pinchTarget ?? appliedColumns) < appliedColumns
                let flick = zoomIn ? g.velocity > 1.5 : g.velocity < -1.5
                let finish = g.state == .ended && (pinchProgress > 0.35 || flick)
                if finish { Haptics.selection() }
                settleFrom = pinchProgress
                settleTo = finish ? 1 : 0
                settleStart = CACurrentMediaTime()
                let link = CADisplayLink(target: self, selector: #selector(settleTick(_:)))
                link.add(to: .main, forMode: .common)
                settleLink = link
            default: break
            }
        }

        /// Animates the remaining progress in 0.2 s (ease-out).
        @objc private func settleTick(_ link: CADisplayLink) {
            guard let cv = collectionView, let target = pinchTarget else { finishSettle(); return }
            let t = min(1, (CACurrentMediaTime() - settleStart) / 0.2)
            let eased = 1 - pow(1 - t, 3)
            pinchProgress = settleFrom + (settleTo - settleFrom) * eased
            guard t < 1 else { finishSettle(); return }
            layout.setTransition(to: target, progress: pinchProgress)
            keepAnchor(cv)
        }

        /// Lands the settle at its end right away (it ran out, a finger started scrolling, or a new pinch began).
        private func finishSettle() {
            guard let link = settleLink else { return }
            link.invalidate()
            settleLink = nil
            if let target = pinchTarget, settleTo >= 1 { commitColumns(target) } else { layout.setColumns(appliedColumns) }
            if let cv = collectionView, !cv.isDragging { keepAnchor(cv) }
            pinchDone()
        }

        private func commitColumns(_ c: Int) {
            appliedColumns = c
            layout.setColumns(c)
            parent.columns = c
        }

        /// The tile under the fingers stays under them while the tiles change size.
        private func keepAnchor(_ cv: UICollectionView) {
            guard let anchor = pinchAnchor, let frame = layout.layoutAttributesForItem(at: anchor.indexPath)?.frame else { return }
            setOffset(frame.midY - (anchor.screenY + fingerY - fingerStartY), in: cv)
        }

        private func pinchDone() {
            pinchTarget = nil
            pinchProgress = 0
            pinchEnded = Date()
            pinchAnchor = nil
            refreshVisible()
            update(parent)
        }

        // MARK: Scrolling (date scrubber)

        private var speedMeter = ScrollSpeedMeter()

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            speedMeter.sample(offset: Double(scrollView.contentOffset.y), time: CACurrentMediaTime())
            let range = scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.top + scrollView.adjustedContentInset.bottom
            parent.motion.fraction = range > 0 ? (scrollView.contentOffset.y + scrollView.adjustedContentInset.top) / range : 0
            let title = topSectionTitle(scrollView)
            if !title.isEmpty, title != parent.motion.topTitle { parent.motion.topTitle = title }
            if headerHost != nil, let report = parent.onHeaderScrolledAway {
                // Once the album's name on the cover has gone under the bar (the bottom ~110 pt are name and buttons).
                let scrolled = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
                let away = scrolled > max(headerSize.height - headerSize.top - 110, 24)
                if away != headerAway {
                    headerAway = away
                    // Not during the scroll callback's own SwiftUI update.
                    DispatchQueue.main.async { report(away) }
                }
            }
        }

        private static let scrubberMonthFormat: DateFormatter = {
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate("MMM yyyy")
            return f
        }()

        /// The month and year at the scrubber handle's vertical position (top of screen at the start, bottom at the end),
        /// from the layout rather than whichever cells happen to be visible.
        private func topSectionTitle(_ scrollView: UIScrollView) -> String {
            guard !sectionIds.isEmpty, let cv = scrollView as? UICollectionView else { return "" }
            let visibleHeight = max(0, scrollView.bounds.height - scrollView.adjustedContentInset.top - scrollView.adjustedContentInset.bottom)
            let fraction = min(max(parent.motion.fraction, 0), 1)
            let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top + fraction * visibleHeight
            // Only sections the collection view already has: a scroll can arrive (a safe area change, an album's cover
            // going under the bars) while a new snapshot is still being applied, and asking UIKit for a header past its
            // last section aborts the app.
            let count = min(sectionIds.count, cv.numberOfSections)
            guard count > 0 else { return "" }
            var lo = 0, hi = count - 1, found = 0
            while lo <= hi {
                let mid = (lo + hi) / 2
                guard let frame = cv.layoutAttributesForSupplementaryElement(
                    ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: mid)
                )?.frame else { break }
                if frame.minY <= y { found = mid; lo = mid + 1 } else { hi = mid - 1 }
            }
            guard let id = sectionIds[safe: found], let section = sections[id] else { return "" }
            if let date = section.entries.first?.date {
                return Self.scrubberMonthFormat.string(from: date)
            }
            return section.title
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            finishSettle()
            parent.motion.isScrolling = true
            VisibleVideoPreloader.shared.cancel()
        }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            guard !decelerate else { return }
            speedMeter.stop()
            parent.motion.isScrolling = false
            preloadVisibleVideos()
        }
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            speedMeter.stop()
            parent.motion.isScrolling = false
            preloadVisibleVideos()
        }

        /// The cloud videos on screen start instantly when tapped (`VisibleVideoPreloader`).
        private func preloadVisibleVideos() {
            // Not while the viewer (or anything else) is open over the grid.
            guard let cv = collectionView, cv.window?.rootViewController?.presentedViewController == nil else { return }
            VisibleVideoPreloader.shared.gridSettled(on: entriesAt(cv.indexPathsForVisibleItems.sorted()))
        }

        // MARK: Prefetching

        func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            ThumbnailPipeline.shared.prefetch(entriesAt(indexPaths), pixels: pixels(collectionView))
        }

        func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            ThumbnailPipeline.shared.cancelPrefetch(entriesAt(indexPaths), pixels: pixels(collectionView))
        }

        private func pixels(_ cv: UICollectionView) -> Int {
            ThumbnailPipeline.bucket(cv.bounds.width / CGFloat(max(appliedColumns, 1)) * cv.traitCollection.displayScale)
        }

        private func entriesAt(_ ips: [IndexPath]) -> [GalleryEntry] {
            ips.compactMap { dataSource?.itemIdentifier(for: $0) }.compactMap { entries[$0] }
        }

        // MARK: Viewer

        /// A swipe down that's let go leaves the viewer up: then its video plays on. The close starts right after UIKit
        /// asks whether it may, and its transition coordinator then says for certain whether it went through. Guessing
        /// from `isBeingDismissed` instead restarted the video just before a close finished on an iPhone (a burst of
        /// sound). With no answer the video stays paused: a tap on play, never sound after a close.
        private static func watchForCancelledSwipe(_ controller: UIViewController) {
            Task { @MainActor [weak controller] in
                for _ in 0..<20 {
                    await Task.yield()
                    guard let controller else { return }
                    if let coordinator = controller.transitionCoordinator {
                        coordinator.animate(alongsideTransition: nil) { context in
                            if context.isCancelled { NotificationCenter.default.post(name: .viewerCloseCancelled, object: nil) }
                        }
                        return
                    }
                    try? await Task.sleep(nanoseconds: 15_000_000)
                }
                appLog("Viewer: no transition to follow after a swipe down; the video stays paused if the swipe is let go")
            }
        }

        /// Currently presented interruptible viewer overlay (if any).
        private weak var activeOverlay: ViewerOverlayController?

        /// Tile frame, cell and image in `root.view` coordinates for the item currently shown in the viewer.
        private func tileAnchor(for id: String?, in rootView: UIView) -> TileAnchor? {
            guard let id, let cv = collectionView, let ip = dataSource?.indexPath(for: id),
                  let cell = cv.cellForItem(at: ip) as? PhotoCell else { return nil }
            let frame = cell.convert(cell.bounds, to: rootView)
            return TileAnchor(frame: frame, cell: cell, image: cell.currentImage)
        }

        /// Presents the viewer in an interruptible Apple-Photos-style overlay: crisp hero morph from/to the grid
        /// tile, velocity-driven swipe-down dismiss, 0 ms wait on rapid taps, and never touches `NavigationStack`.
        private func openViewer(_ entry: GalleryEntry, from cv: UICollectionView) {
            let t0 = CFAbsoluteTimeGetCurrent()
            guard let windowRoot = cv.window?.rootViewController else {
                debugLog("Grid openViewer ABORT: no rootViewController")
                return
            }
            // Present on the topmost presented controller so galleries opened inside a sheet
            // (e.g. Settings → Locked Folder) never mount the viewer invisibly behind the sheet.
            var root = windowRoot
            while let presented = root.presentedViewController, !presented.isBeingDismissed {
                root = presented
            }
            if let existing = activeOverlay {
                if existing.isClosing {
                    existing.finishImmediately()
                } else {
                    debugLog("Grid openViewer IGNORED: viewer already open")
                    return
                }
            }
            debugLog("Grid openViewer PRESENTING (overlay): entries=\(parent.entries.count) kind=\(entry.isVideo ? "video" : "photo")")
            VisibleVideoPreloader.shared.cancel()
            // Start fetching a cloud video during the zoom animation instead of after it.
            if entry.isCloudOnly, let item = entry.item, item.kind == .video, item.isViewableFromCloud {
                let role = VideoPlayback.role(VideoPlayback.initialQuality(for: item), for: item)
                Task { await AppEnvironment.shared.reader.prefetch(item, role: role, bytes: role == "sp" ? VisibleVideoPreloader.bytes : 2 << 20) }
            }
            viewerCurrentId = entry.id
            parent.onViewerPage(entry.id)
            let sourceAnchor = tileAnchor(for: entry.id, in: root.view)

            weak var overlayRef: ViewerOverlayController?
            let viewer = ViewerView(
                entries: parent.entries,
                startId: entry.id,
                onPageChange: { [weak self] id in
                    guard let self else { return }
                    self.viewerCurrentId = id
                    self.parent.onViewerPage(id)
                    // Keep the grid under the viewer on the current item, so closing zooms into the right tile.
                    if let cv = self.collectionView, let ip = self.dataSource?.indexPath(for: id) {
                        let frame = cv.layoutAttributesForItem(at: ip)?.frame ?? .zero
                        let visible = cv.bounds.inset(by: cv.adjustedContentInset)
                        if !visible.contains(frame) { cv.scrollToItem(at: ip, at: .centeredVertically, animated: false) }
                    }
                },
                onZoomChange: { zoomed in overlayRef?.isZoomed = zoomed },
                transparentBackground: true,
                onClose: { overlayRef?.dismissAnimated(reason: "close button") }
            )
            let overlay = ViewerOverlayController(
                viewer: viewer,
                sourceAnchor: sourceAnchor,
                targetAnchor: { [weak self, weak root] in
                    guard let self, let root else { return nil }
                    return self.tileAnchor(for: self.viewerCurrentId, in: root.view)
                },
                onFinished: { [weak self] in
                    if self?.activeOverlay === overlayRef { self?.activeOverlay = nil }
                }
            )
            overlayRef = overlay
            activeOverlay = overlay
            overlay.present(in: root)
            debugLog("Grid openViewer overlay mounted in \(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000))ms")
        }
    }
}

private struct TileAnchor {
    let frame: CGRect
    weak var cell: PhotoCell?
    let image: UIImage?
}

/// Interruptible Apple-Photos-style overlay host for `ViewerView`.
/// Morphs a hero `UIImageView` cleanly from/to the exact grid tile (hiding the tile during the morph) over a child
/// `UIViewController` instead of UIKit's blocking modal `.zoom` transition, so:
/// - opening/closing looks like Apple Photos' tile-to-fullscreen morph (~0.28 s spring);
/// - the instant a swipe-down is released, `view.isUserInteractionEnabled = false` makes the grid tappable in 0 ms;
/// - tapping another tile mid-close interrupts immediately with zero wait;
/// - SwiftUI's `NavigationStack` top bar is never touched or hidden.
@MainActor
private final class ViewerOverlayController: UIViewController, UIGestureRecognizerDelegate {
    private let hosting: UIHostingController<ViewerView>
    private let backdrop = UIView()
    private let sourceAnchor: TileAnchor?
    private let targetAnchor: () -> TileAnchor?
    private let onFinished: () -> Void
    private var heroView: UIImageView?
    private weak var hiddenCell: PhotoCell?
    private var openAnimator: UIViewPropertyAnimator?
    private var closeAnimator: UIViewPropertyAnimator?
    private var tornDown = false

    var isZoomed = false
    private(set) var isClosing = false

    init(viewer: ViewerView, sourceAnchor: TileAnchor?, targetAnchor: @escaping () -> TileAnchor?, onFinished: @escaping () -> Void) {
        self.hosting = UIHostingController(rootView: viewer)
        self.sourceAnchor = sourceAnchor
        self.targetAnchor = targetAnchor
        self.onFinished = onFinished
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var childForStatusBarHidden: UIViewController? { hosting }
    override var childForStatusBarStyle: UIViewController? { hosting }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        backdrop.backgroundColor = .black
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        addChild(hosting)
        hosting.view.backgroundColor = .clear
        hosting.view.frame = view.bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
    }

    func present(in root: UIViewController) {
        root.addChild(self)
        view.frame = root.view.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.view.addSubview(view)
        didMove(toParent: root)

        let bounds = view.bounds
        backdrop.alpha = 0

        if let src = sourceAnchor, let img = src.image, bounds.width > 0, bounds.height > 0 {
            let hero = UIImageView(image: img)
            hero.contentMode = .scaleAspectFill
            hero.clipsToBounds = true
            hero.frame = src.frame
            view.addSubview(hero)
            heroView = hero
            hiddenCell = src.cell
            src.cell?.alpha = 0
            hosting.view.alpha = 0

            let destFrame = fittedFrame(for: img.size, in: bounds)
            let anim = UIViewPropertyAnimator(duration: 0.30, dampingRatio: 0.88) { [weak self] in
                guard let self else { return }
                self.backdrop.alpha = 1
                hero.frame = destFrame
            }
            anim.addCompletion { [weak self] _ in
                self?.finishOpenMorph()
            }
            openAnimator = anim
            anim.startAnimation()
        } else {
            hosting.view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            hosting.view.alpha = 0
            let anim = UIViewPropertyAnimator(duration: 0.26, dampingRatio: 0.92) { [weak self] in
                guard let self else { return }
                self.backdrop.alpha = 1
                self.hosting.view.transform = .identity
                self.hosting.view.alpha = 1
            }
            anim.addCompletion { [weak self] _ in
                self?.openAnimator = nil
                self?.setNeedsStatusBarAppearanceUpdate()
            }
            openAnimator = anim
            anim.startAnimation()
        }
    }

    private func finishOpenMorph() {
        openAnimator = nil
        hosting.view.alpha = 1
        heroView?.removeFromSuperview()
        heroView = nil
        hiddenCell?.alpha = 1
        hiddenCell = nil
        setNeedsStatusBarAppearanceUpdate()
    }

    func dismissAnimated(reason: String, alreadyNotified: Bool = false) {
        guard !isClosing else { return }
        isClosing = true
        // Grid underneath becomes 100% tappable in 0 ms while the photo morphs back into its tile.
        view.isUserInteractionEnabled = false
        if openAnimator != nil {
            openAnimator?.stopAnimation(true)
            finishOpenMorph()
        }
        if !alreadyNotified {
            NotificationCenter.default.post(name: .viewerWillClose, object: reason)
        }
        let bounds = view.bounds
        let dest = targetAnchor()
        if let dest, let img = dest.image ?? sourceAnchor?.image, bounds.width > 0, bounds.height > 0 {
            let base = fittedFrame(for: img.size, in: bounds)
            // Start the closing hero at the exact transformed frame where the user's finger released it.
            let t = hosting.view.transform
            let currentCenter = CGPoint(x: bounds.midX + t.tx, y: bounds.midY + t.ty)
            let scale = hypot(t.a, t.c)
            let startFrame = CGRect(
                x: currentCenter.x - (base.width * scale) / 2,
                y: currentCenter.y - (base.height * scale) / 2,
                width: base.width * scale,
                height: base.height * scale
            )
            let hero = UIImageView(image: img)
            hero.contentMode = .scaleAspectFill
            hero.clipsToBounds = true
            hero.frame = startFrame
            view.addSubview(hero)
            heroView = hero
            hiddenCell = dest.cell
            dest.cell?.alpha = 0
            hosting.view.alpha = 0

            let anim = UIViewPropertyAnimator(duration: 0.26, dampingRatio: 0.90) { [weak self] in
                guard let self else { return }
                self.backdrop.alpha = 0
                hero.frame = dest.frame
            }
            anim.addCompletion { [weak self] _ in
                self?.teardown()
            }
            closeAnimator = anim
            anim.startAnimation()
        } else {
            let anim = UIViewPropertyAnimator(duration: 0.22, dampingRatio: 0.96) { [weak self] in
                guard let self else { return }
                self.backdrop.alpha = 0
                self.hosting.view.transform = CGAffineTransform(translationX: 0, y: 80).scaledBy(x: 0.85, y: 0.85)
                self.hosting.view.alpha = 0
            }
            anim.addCompletion { [weak self] _ in
                self?.teardown()
            }
            closeAnimator = anim
            anim.startAnimation()
        }
    }

    func finishImmediately() {
        openAnimator?.stopAnimation(true)
        closeAnimator?.stopAnimation(true)
        openAnimator = nil
        closeAnimator = nil
        teardown()
    }

    private func teardown() {
        guard !tornDown else { return }
        tornDown = true
        heroView?.removeFromSuperview()
        heroView = nil
        hiddenCell?.alpha = 1
        hiddenCell = nil
        hosting.willMove(toParent: nil)
        hosting.view.removeFromSuperview()
        hosting.removeFromParent()
        willMove(toParent: nil)
        view.removeFromSuperview()
        removeFromParent()
        onFinished()
    }

    /// Aspect-fit rect of `imageSize` centered inside `bounds` (matches `UIImageView.contentMode = .scaleAspectFit`).
    private func fittedFrame(for imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let ratio = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let w = imageSize.width * ratio
        let h = imageSize.height * ratio
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    // MARK: Interactive swipe-down

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer, !isClosing, !isZoomed, presentedViewController == nil else { return false }
        let v = pan.velocity(in: view)
        return v.y > 0 && v.y > abs(v.x) * 1.15
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            if openAnimator != nil {
                openAnimator?.stopAnimation(true)
                finishOpenMorph()
            }
            // Hide the destination tile while dragging (like Apple Photos) so the photo peels cleanly out of its slot.
            if let cell = targetAnchor()?.cell {
                hiddenCell?.alpha = 1
                hiddenCell = cell
                cell.alpha = 0
            }
            NotificationCenter.default.post(name: .viewerWillClose, object: "swipe down")
        case .changed:
            let t = pan.translation(in: view)
            let ty = max(0, t.y)
            let tx = t.x * 0.65
            let scale = max(0.72, 1 - ty / 900)
            hosting.view.transform = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: scale, y: scale)
            backdrop.alpha = max(0, 1 - ty / 360)
        case .ended, .cancelled, .failed:
            let ty = max(0, pan.translation(in: view).y)
            let vy = pan.velocity(in: view).y
            if pan.state == .ended && (ty > 80 || vy > 480) {
                dismissAnimated(reason: "swipe down", alreadyNotified: true)
            } else {
                NotificationCenter.default.post(name: .viewerCloseCancelled, object: nil)
                let snap = UIViewPropertyAnimator(duration: 0.24, dampingRatio: 0.88) { [weak self] in
                    self?.hosting.view.transform = .identity
                    self?.backdrop.alpha = 1
                }
                snap.addCompletion { [weak self] _ in
                    self?.hiddenCell?.alpha = 1
                    self?.hiddenCell = nil
                }
                snap.startAnimation()
            }
        default:
            break
        }
    }
}

extension UIViewController {
    var topmostPresented: UIViewController {
        var top = self
        while let next = top.presentedViewController { top = next }
        return top
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - Cell

/// Tile: thumbnail, favorite heart, video duration or Live mark, the small backup badge, and the selection circle / ring.
final class PhotoCell: UICollectionViewCell {
    private let imageView = UIImageView()
    var currentImage: UIImage? { imageView.image }
    private let shimmerView = UIView()
    private let bottomScrim = CAGradientLayer()
    private let duration = UILabel()
    private let live = UIImageView(image: UIImage(systemName: "livephoto"))
    /// White heart in the bottom-left corner, as Photos marks favorites.
    private let heart = UIImageView(image: UIImage(systemName: "heart.fill"))
    private let badge = UIImageView()
    private let badgeBackground = UIView()
    private let check = UIImageView()
    private let ring = UIView()
    private var entryId: String?
    private var loadedPixels = 0
    private var task: Task<Void, Never>?
    private var badgeSymbol = ""
    /// The blurred ThumbHash picture is showing in `imageView`, not a real thumbnail.
    private var showingPlaceholder = false
    private var placeholderTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemBackground
        contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        shimmerView.backgroundColor = UIColor.label.withAlphaComponent(0.06)
        shimmerView.isHidden = true
        shimmerView.isUserInteractionEnabled = false
        bottomScrim.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.42).cgColor]
        bottomScrim.locations = [0.0, 1.0]
        bottomScrim.isHidden = true
        duration.font = .monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        duration.textColor = .white
        for v in [duration, live, heart, badge] as [UIView] {
            v.layer.shadowColor = UIColor.black.cgColor
            v.layer.shadowOpacity = 0.55
            v.layer.shadowRadius = 2
            v.layer.shadowOffset = .zero
        }
        live.tintColor = .white
        live.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
        heart.tintColor = .white
        heart.preferredSymbolConfiguration = .init(pointSize: 11, weight: .semibold)
        badgeBackground.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        check.preferredSymbolConfiguration = .init(pointSize: 20, weight: .regular)
        ring.layer.borderColor = UIColor.tintColor.cgColor
        ring.layer.borderWidth = 3
        ring.isUserInteractionEnabled = false
        for v in [imageView, shimmerView, heart, duration, live, badgeBackground, badge, ring, check] as [UIView] { contentView.addSubview(v) }
        contentView.layer.insertSublayer(bottomScrim, above: imageView.layer)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func setLoadingShimmer(_ active: Bool) {
        if active && !UIAccessibility.isReduceMotionEnabled {
            shimmerView.isHidden = false
            if shimmerView.layer.animation(forKey: "pulse") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 0.25
                pulse.toValue = 1.0
                pulse.duration = 0.95
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                shimmerView.layer.add(pulse, forKey: "pulse")
            }
        } else {
            shimmerView.layer.removeAnimation(forKey: "pulse")
            shimmerView.isHidden = true
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        task = nil
        placeholderTask?.cancel()
        placeholderTask = nil
        showingPlaceholder = false
        setLoadingShimmer(false)
        entryId = nil
        loadedPixels = 0
        imageView.image = nil
        alpha = 1
    }

    func configure(_ entry: GalleryEntry, side: CGFloat, pixels: Int, selecting: Bool, selected: Bool) {
        if entryId != entry.id {
            task?.cancel()
            task = nil
            placeholderTask?.cancel()
            placeholderTask = nil
            showingPlaceholder = false
            entryId = entry.id
            loadedPixels = 0
            imageView.image = nil
            if let cached = ThumbnailPipeline.shared.cached(entry) {
                imageView.image = cached.image
                loadedPixels = cached.pixels
            }
        }
        if imageView.image == nil, placeholderTask == nil, let hash = entry.placeholderHash {
            if let blur = ThumbHashImages.shared.cached(hash) {
                imageView.image = blur
                showingPlaceholder = true
            } else if !ThumbHashImages.shared.isResolved(hash) {
                let id = entry.id
                placeholderTask = Task { [weak self] in
                    let blur = await ThumbHashImages.shared.image(for: hash)
                    guard let self, !Task.isCancelled, self.entryId == id else { return }
                    self.placeholderTask = nil
                    if let blur, self.imageView.image == nil {
                        self.imageView.image = blur
                        self.showingPlaceholder = true
                    }
                }
            }
        }
        setLoadingShimmer(imageView.image == nil && entry.isCloudOnly)
        if loadedPixels < pixels && task == nil {
            task = Task { [weak self] in
                var gotImage = false
                for await img in ThumbnailPipeline.shared.images(for: entry, pixels: pixels) {
                    guard let self, self.entryId == entry.id else { return }
                    gotImage = true
                    self.setLoadingShimmer(false)
                    let first = self.imageView.image == nil
                    if self.showingPlaceholder {
                        self.showingPlaceholder = false
                        if UIAccessibility.isReduceMotionEnabled {
                            self.imageView.image = img
                        } else {
                            UIView.transition(with: self.imageView, duration: 0.15, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                                self.imageView.image = img
                            }
                        }
                        continue
                    }
                    self.imageView.image = img
                    if first && !ThumbnailPipeline.shared.isDeferring {
                        self.imageView.alpha = 0
                        UIView.animate(withDuration: 0.15) { self.imageView.alpha = 1 }
                    } else {
                        self.imageView.alpha = 1
                    }
                }
                guard let self, self.entryId == entry.id else { return }
                self.setLoadingShimmer(false)
                if gotImage { self.loadedPixels = max(self.loadedPixels, pixels) }
                self.task = nil
            }
        }

        if entry.isVideo, let d = entry.duration, d > 0 {
            let whole = max(1, Int(d.rounded()))
            duration.text = Duration.seconds(whole).formatted(.time(pattern: .minuteSecond))
            duration.isHidden = side < 40
            live.isHidden = true
        } else {
            duration.isHidden = true
            live.isHidden = !entry.isLive || side < 40
        }
        heart.isHidden = !entry.isFavorite || side < 40
        bottomScrim.isHidden = duration.isHidden && live.isHidden && heart.isHidden

        let size = min(10, max(7, side * 0.065))
        if badgeSymbol != entry.badge.symbol + "\(size)" {
            badgeSymbol = entry.badge.symbol + "\(size)"
            badge.image = UIImage(systemName: entry.badge.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))
        }
        // Calm passive badges (backedUp / cloudOnly) sit softly without a dark pill so a grid of cloud items stays
        // clean like Apple Photos; actionable states (uploading, failed, waiting, phoneOnly) keep the high-contrast pill.
        let passiveBadge = entry.badge == .cloudOnly || entry.badge == .backedUp
        badgeBackground.isHidden = passiveBadge
        badge.tintColor = passiveBadge ? UIColor.white.withAlphaComponent(0.75) : UIColor(entry.badge.tint)
        if entry.badge == .uploading {
            if badge.layer.animation(forKey: "spin") == nil {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.toValue = Double.pi * 2
                spin.duration = 1.2
                spin.repeatCount = .infinity
                badge.layer.add(spin, forKey: "spin")
            }
        } else {
            badge.layer.removeAnimation(forKey: "spin")
        }

        check.isHidden = !selecting || side < 34
        check.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle")
        check.tintColor = selected ? .tintColor : .white
        check.backgroundColor = selected ? .white : UIColor.black.withAlphaComponent(0.2)
        ring.isHidden = !selected
        accessibilityLabel = entry.accessibilityLabel
        accessibilityTraits = selected ? [.button, .selected] : .button
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        imageView.frame = b
        shimmerView.frame = b
        ring.frame = b
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scrimH = min(28, b.height * 0.35)
        bottomScrim.frame = CGRect(x: 0, y: b.height - scrimH, width: b.width, height: scrimH)
        CATransaction.commit()
        heart.sizeToFit()
        heart.frame.origin = CGPoint(x: 4, y: b.height - heart.frame.height - 4)
        // Duration and the Live mark sit after the heart when both show.
        let x: CGFloat = heart.isHidden ? 4 : heart.frame.maxX + 4
        duration.sizeToFit()
        duration.frame.origin = CGPoint(x: x, y: b.height - duration.frame.height - 3)
        live.sizeToFit()
        live.frame.origin = CGPoint(x: x, y: b.height - live.frame.height - 4)
        let s = badge.image?.size ?? .zero
        let d = max(s.width, s.height) + 4
        let pad: CGFloat = b.width > 60 ? 4 : 2
        badgeBackground.frame = CGRect(x: b.width - d - pad, y: pad, width: d, height: d)
        badgeBackground.layer.cornerRadius = d / 2
        badge.bounds = CGRect(origin: .zero, size: s)
        badge.center = CGPoint(x: badgeBackground.frame.midX, y: badgeBackground.frame.midY)
        let c = check.intrinsicContentSize
        check.frame = CGRect(x: b.width - c.width - 5, y: b.height - c.height - 5, width: c.width, height: c.height)
        check.layer.cornerRadius = c.width / 2
    }
}

/// Tells the grid when its size or safe area changes, so the album header can be measured again.
final class GridCollectionView: UICollectionView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

extension EnvironmentValues {
    /// The height of the bars above the grid, so an album header can reach up behind them.
    @Entry var gridHeaderTopInset: CGFloat = 0
}

/// Date header like Photos: bold day / month / year title with the item count.
final class PhotoSectionHeader: UICollectionReusableView {
    private let title = UILabel()
    private let count = UILabel()
    private let selectButton = UIButton(type: .system)
    private var onToggleSelect: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        count.textColor = .secondaryLabel
        selectButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        selectButton.addTarget(self, action: #selector(handleSelectTap), for: .touchUpInside)
        selectButton.isHidden = true
        addSubview(title)
        addSubview(count)
        addSubview(selectButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func handleSelectTap() {
        onToggleSelect?()
    }

    func configure(title text: String, count n: Int, large: Bool, selecting: Bool = false, allSelected: Bool = false, onToggleSelect: (() -> Void)? = nil) {
        title.text = text
        title.font = large ? UIFont.systemFont(ofSize: 20, weight: .bold) : .preferredFont(forTextStyle: .headline)
        count.text = n.formatted()
        count.isHidden = selecting
        selectButton.isHidden = !selecting
        self.onToggleSelect = onToggleSelect
        if selecting {
            selectButton.setTitle(allSelected ? "Deselect" : "Select All", for: .normal)
            selectButton.accessibilityLabel = "\(allSelected ? "Deselect" : "Select all") in \(text)"
        }
        title.accessibilityTraits = .header
        title.accessibilityLabel = "\(text), \(n) \(n == 1 ? "item" : "items")"
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        title.sizeToFit()
        count.sizeToFit()
        selectButton.sizeToFit()
        title.frame.origin = CGPoint(x: 14, y: bounds.height - title.frame.height - 8)
        count.frame.origin = CGPoint(x: bounds.width - count.frame.width - 14, y: title.frame.maxY - count.frame.height - 1)
        let btnW = max(selectButton.bounds.width + 8, 44)
        let btnH = max(selectButton.bounds.height, 34)
        selectButton.frame = CGRect(x: bounds.width - btnW - 10, y: title.frame.midY - btnH / 2, width: btnW, height: btnH)
    }
}

// MARK: - Layout

/// Square tiles in rows under date headers, plus the in-between state shown while pinching: every tile and header
/// sits part way between its place at the current column count and at the next one. Positions are arithmetic, so a
/// pinch frame only touches what's on screen, and nothing waits on UIKit's own layout transitions.
final class PinchGridLayout: UICollectionViewLayout {
    static let headerHeight: CGFloat = 48
    private let spacing: CGFloat = 2
    private(set) var columns: Int
    /// Column count being moved toward, and how far (0…1).
    private(set) var target: Int?
    private(set) var progress: CGFloat = 0

    private struct Metrics {
        let columns: Int
        let side: CGFloat
        let pitchX: CGFloat
        let tops: [CGFloat]
        let height: CGFloat
    }

    private var counts: [Int] = []
    private var width: CGFloat = 0
    private var countsValid = false
    private var cache: [Int: Metrics] = [:]

    init(columns: Int) {
        self.columns = max(1, columns)
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setColumns(_ c: Int) {
        columns = max(1, c)
        target = nil
        progress = 0
        invalidateLayout(with: UICollectionViewLayoutInvalidationContext())
    }

    func setTransition(to t: Int, progress p: CGFloat) {
        target = t
        progress = min(1, max(0, p))
        invalidateLayout(with: UICollectionViewLayoutInvalidationContext())
    }

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        if context.invalidateEverything || context.invalidateDataSourceCounts { countsValid = false }
        super.invalidateLayout(with: context)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { newBounds.width != width }

    override func prepare() {
        super.prepare()
        refreshIfNeeded()
    }

    private func refreshIfNeeded() {
        guard let cv = collectionView else { return }
        let w = cv.bounds.width
        guard !countsValid || w != width else { return }
        counts = (0..<cv.numberOfSections).map { cv.numberOfItems(inSection: $0) }
        width = w
        countsValid = true
        cache = [:]
    }

    private func metrics(_ c: Int) -> Metrics {
        refreshIfNeeded()
        if let m = cache[c] { return m }
        let m = Self.makeMetrics(c, counts: counts, width: width)
        cache[c] = m
        return m
    }

    /// Where each section starts and how tall everything is at the committed column count, from item counts and a
    /// width alone (no UIKit layout pass). The date scrubber's year marks use it.
    func sectionTops(counts: [Int], width: CGFloat) -> (tops: [CGFloat], height: CGFloat) {
        let m = Self.makeMetrics(columns, counts: counts, width: width)
        return (m.tops, m.height)
    }

    private static func makeMetrics(_ c: Int, counts: [Int], width: CGFloat) -> Metrics {
        let spacing: CGFloat = 2
        let side = max(1, floor((width - spacing * CGFloat(c - 1)) / CGFloat(c)))
        let pitchX = c > 1 ? side + (width - side * CGFloat(c)) / CGFloat(c - 1) : 0
        var tops: [CGFloat] = []
        tops.reserveCapacity(counts.count)
        var y: CGFloat = 0
        for n in counts {
            tops.append(y)
            let rows = (n + c - 1) / c
            y += Self.headerHeight + (rows > 0 ? CGFloat(rows) * side + CGFloat(rows - 1) * spacing : 0)
        }
        return Metrics(columns: c, side: side, pitchX: pitchX, tops: tops, height: y)
    }

    /// The two states being blended (the same one twice when not pinching).
    private var states: (Metrics, Metrics, CGFloat) {
        let a = metrics(columns)
        guard let target, progress > 0 else { return (a, a, 0) }
        return (a, metrics(target), progress)
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    private func itemFrame(_ i: Int, _ s: Int, _ m: Metrics) -> CGRect {
        let row = i / m.columns, col = i % m.columns
        return CGRect(x: CGFloat(col) * m.pitchX, y: m.tops[s] + Self.headerHeight + CGFloat(row) * (m.side + spacing),
                      width: m.side, height: m.side)
    }

    private func itemFrame(_ i: Int, _ s: Int) -> CGRect {
        let (a, b, t) = states
        let fa = itemFrame(i, s, a)
        guard t > 0 else { return fa }
        let fb = itemFrame(i, s, b)
        let side = Self.lerp(fa.width, fb.width, t)
        return CGRect(x: Self.lerp(fa.minX, fb.minX, t), y: Self.lerp(fa.minY, fb.minY, t), width: side, height: side)
    }

    private func headerFrame(_ s: Int) -> CGRect {
        let (a, b, t) = states
        return CGRect(x: 0, y: Self.lerp(a.tops[s], b.tops[s], t), width: width, height: Self.headerHeight)
    }

    override var collectionViewContentSize: CGSize {
        let (a, b, t) = states
        return CGSize(width: width, height: Self.lerp(a.height, b.height, t))
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let (a, b, t) = states
        guard !counts.isEmpty else { return [] }
        let top = { (s: Int) in Self.lerp(a.tops[s], b.tops[s], t) }
        let side = Self.lerp(a.side, b.side, t)
        // Last section starting at or above the rect (tops only grow, in both states and so in the blend).
        var lo = 0, hi = counts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if top(mid) <= rect.minY { lo = mid } else { hi = mid - 1 }
        }
        var out: [UICollectionViewLayoutAttributes] = []
        for s in lo..<counts.count {
            let sectionTop = top(s)
            if sectionTop > rect.maxY { break }
            let header = CGRect(x: 0, y: sectionTop, width: width, height: Self.headerHeight)
            if header.intersects(rect) { out.append(headerAttributes(s, header)) }
            let n = counts[s]
            guard n > 0 else { continue }
            let minY = { (i: Int) in Self.lerp(self.itemFrame(i, s, a).minY, self.itemFrame(i, s, b).minY, t) }
            // First tile whose bottom reaches the rect, then every tile until one starts below it.
            var first = 0, last = n
            while first < last {
                let mid = (first + last) / 2
                if minY(mid) + side < rect.minY { first = mid + 1 } else { last = mid }
            }
            var i = first
            while i < n {
                let f = itemFrame(i, s)
                if f.minY > rect.maxY { break }
                if f.intersects(rect) {
                    let attrs = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: i, section: s))
                    attrs.frame = f
                    out.append(attrs)
                }
                i += 1
            }
        }
        return out
    }

    private func headerAttributes(_ s: Int, _ frame: CGRect) -> UICollectionViewLayoutAttributes {
        let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                                     with: IndexPath(item: 0, section: s))
        attrs.frame = frame
        attrs.zIndex = 1
        return attrs
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        refreshIfNeeded()
        guard indexPath.section < counts.count, indexPath.item < counts[indexPath.section] else { return nil }
        let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attrs.frame = itemFrame(indexPath.item, indexPath.section)
        return attrs
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        refreshIfNeeded()
        guard elementKind == UICollectionView.elementKindSectionHeader, indexPath.section < counts.count else { return nil }
        return headerAttributes(indexPath.section, headerFrame(indexPath.section))
    }
}
