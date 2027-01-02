import SwiftUI
import Photos
import LelvoCore

/// Memories built on the device from the timeline (`Memories`): on this day in earlier years, and trips.
@MainActor
final class MemoriesModel: ObservableObject {
    struct Card: Identifiable, Hashable {
        let memory: Memories.Memory
        let title: String
        let subtitle: String
        var id: String { memory.id }

        static func == (a: Card, b: Card) -> Bool {
            a.id == b.id && a.title == b.title && a.subtitle == b.subtitle && a.memory.allIds == b.memory.allIds
        }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    @Published private(set) var cards: [Card] = []
    @Published private(set) var loaded = false
    /// Timeline entries by id, built once per library change (looking them up while drawing froze the screen).
    private(set) var entries: [String: GalleryEntry] = [:]
    private var revision = -1
    /// Bumped by every refresh; only the latest one's result is kept (an older one can finish after it).
    private var generation = 0
    private var lastEntries: [GalleryEntry] = []
    private var observers: [NSObjectProtocol] = []
    /// While false (e.g. user is on Photos or Backup tab), `SearchService.didIndex` notifications are coalesced into a
    /// single deferred rebuild when Collections becomes visible.
    private var isVisible = true
    private var needsDeferredRefresh = false

    init() {
        // Place names, labels and scores arrive while photos are read for search, and memory types can be turned off:
        // make the memories again then.
        for name in [SearchService.didIndex, MemoriesSettingsView.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.loaded else { return }
                    guard self.isVisible else {
                        self.needsDeferredRefresh = true
                        return
                    }
                    await self.refresh(entries: self.lastEntries, revision: self.wanted, force: true)
                }
            })
        }
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if visible, needsDeferredRefresh, loaded {
            needsDeferredRefresh = false
            Task { @MainActor in
                await self.refresh(entries: self.lastEntries, revision: self.wanted, force: true)
            }
        }
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// The newest timeline asked for. One build at a time; a newer one runs when the current one ends.
    private var wanted = -1
    private var building = false
    /// Place names or memory settings changed during a build: build again as soon as it ends.
    private var forceAgain = false
    /// Photos the last build was made from. Upload status is not in here, so a backup doesn't rebuild memories.
    private var lastInputs: [Memories.Photo]?

    /// `force`: the photos are unchanged but place names, things in them, or the memory settings changed.
    func refresh(entries: [GalleryEntry], revision: Int, force: Bool = false) async {
        guard force || revision != self.revision else { return }
        lastEntries = entries
        wanted = revision
        if force { forceAgain = true }
        guard !building else { return }
        building = true
        defer { building = false }
        while true {
            let revision = wanted
            let entries = lastEntries
            let force = forceAgain
            forceAgain = false
            // Reading places for the comparison is the same work as a build's first step, and it stays off the main
            // thread: a backup asks this every second or two.
            let inputs = await Task.detached(priority: .utility) { Self.memoryInputs(entries) }.value
            if Memories.needsRebuild(previous: lastInputs, next: inputs, forced: force) {
                await build(entries: entries, revision: revision, inputs: inputs)
            } else {
                self.revision = revision
            }
            guard forceAgain || wanted != revision else { return }
        }
    }

    private func build(entries: [GalleryEntry], revision: Int, inputs: [Memories.Photo]) async {
        self.revision = revision
        generation += 1
        let mine = generation
        let search = AppEnvironment.shared.search!
        let store = AppEnvironment.shared.store
        var kinds = MemoriesSettingsView.enabled
        // Theme memories are Lelvo Plus (#16E); On This Day / recent / trips stay free.
        let isPlus = await MainActor.run { PlusStore.shared.isPlus }
        if !isPlus { kinds.remove(.themes) }
        let started = Date()
        let (cards, byId) = await Task.detached(priority: .utility) {
            (Self.cards(inputs: inputs, facts: (try? store.photoFacts()) ?? [:], kinds: kinds, search: search),
             Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
        }.value
        guard mine == generation else { return }
        let changed = !loaded || self.cards != cards
        self.entries = byId
        if changed { self.cards = cards }
        self.lastInputs = inputs
        loaded = true
        if changed {
            appLog(String(format: "Memories: %d (%@) from %d items in %.2f s", cards.count,
                          cards.map(\.title).joined(separator: ", "), entries.count, Date().timeIntervalSince(started)))
        }
    }

    /// Photos only, without the things and scores search fills in later. Those arrive with `SearchService.didIndex`,
    /// which rebuilds with `force`.
    nonisolated private static func memoryInputs(_ entries: [GalleryEntry]) -> [Memories.Photo] {
        entries.compactMap { e in
            guard let date = e.date, !e.isVideo else { return nil }
            let loc = e.asset?.location?.coordinate
            let screenshot = e.asset?.mediaSubtypes.contains(.photoScreenshot) == true
            return Memories.Photo(id: e.id, date: date, latitude: loc?.latitude ?? e.item?.latitude,
                                  longitude: loc?.longitude ?? e.item?.longitude, isUtility: screenshot)
        }
    }

    nonisolated private static func cards(inputs: [Memories.Photo], facts: [String: LibraryStore.PhotoFacts],
                                          kinds: Set<Memories.KindFilter>, search: SearchService) -> [Card] {
        let photos = inputs.map { p -> Memories.Photo in
            guard let f = facts[p.id] else { return p }
            return Memories.Photo(id: p.id, date: p.date, latitude: p.latitude, longitude: p.longitude,
                                  things: f.things, score: f.score, isUtility: f.utility || p.isUtility)
        }
        let month = DateFormatter()
        month.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        let dayMonth = DateFormatter()
        dayMonth.setLocalizedDateFormatFromTemplate("dMMMMyyyy")
        let calendar = Calendar.current
        func place(_ m: Memories.Memory) -> String? { m.placeCell.flatMap { search.placeName(cell: $0) } }
        func span(_ m: Memories.Memory) -> String {
            let a = month.string(from: m.start), b = month.string(from: m.end)
            return a == b ? a : "\(a) – \(b)"
        }
        // Titles like Apple's and Google's: what and when, and where when one place stands out.
        return Memories.all(photos, today: Date(), calendar: calendar, kinds: kinds).map { m in
            switch m.kind {
            case .onThisDay(let years):
                return Card(memory: m, title: years == 1 ? "One Year Ago" : "\(years) Years Ago",
                            subtitle: ([dayMonth.string(from: m.start)] + (place(m).map { [$0] } ?? [])).joined(separator: " · "))
            case .recent:
                return Card(memory: m, title: "Recent Highlights", subtitle: span(m))
            case .trip:
                let days = (calendar.dateComponents([.day], from: calendar.startOfDay(for: m.start), to: calendar.startOfDay(for: m.end)).day ?? 0) + 1
                // A long stay reads like Photos': "Time in Dubai", from the first month to the last.
                let long = days > Memories.longStayDays
                let title = place(m).map { long ? "Time in \($0)" : "Trip to \($0)" } ?? (long ? "Away, \(span(m))" : "Trip in \(month.string(from: m.start))")
                return Card(memory: m, title: title, subtitle: long ? "\(span(m)) · \(days) days" : "\(month.string(from: m.start)) · \(days) days")
            case .theme(let theme):
                return Card(memory: m, title: theme.title, subtitle: "\(m.allIds.count) photos · \(span(m))")
            case .album:
                // Made only by an album's Play button, which names it itself.
                return Card(memory: m, title: "", subtitle: span(m))
            }
        }
    }
}

/// The list of memories, each a large cover; tapping one plays it as a story.
struct MemoriesView<Destination: View>: View {
    @EnvironmentObject private var gallery: GalleryModel
    @ObservedObject var model: MemoriesModel
    let destination: (GalleryFilter) -> Destination
    @State private var playing: MemoriesModel.Card?
    @State private var showingAll: MemoriesModel.Card?

    var body: some View {
        ScrollView {
            #if os(macOS)
            // A window is far wider than a phone: one full-width card would fill the screen with a single cover.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 460), spacing: 16)], spacing: 16) { cards }
                .padding(16)
            #else
            LazyVStack(spacing: 16) { cards }
                .padding(16)
            #endif
        }
        .overlay {
            if model.loaded && model.cards.isEmpty {
                EmptyStateView(systemImage: "sparkles", title: "No Memories Yet",
                               message: "Photos from this day in earlier years and your trips show here.")
            } else if !model.loaded {
                ProgressView()
            }
        }
        .navigationTitle("Memories")
        .task(id: gallery.revision) { await model.refresh(entries: gallery.entries, revision: gallery.revision) }
        .navigationDestination(item: $showingAll) { card in destination(.matching(title: card.title, ids: Set(card.memory.allIds))) }
        #if os(iOS)
        .fullScreenCover(item: $playing) { card in story(card) }
        #else
        .sheet(item: $playing) { card in story(card).frame(minWidth: 760, minHeight: 560) }
        #endif
    }

    private var cards: some View {
        ForEach(model.cards) { card in
            Button { playing = card } label: { MemoryCard(card: card, cover: model.entries[card.memory.cover]) }
                .buttonStyle(.plain)
                .contextMenu { Button { showingAll = card } label: { Label("Show All Photos", systemImage: "square.grid.2x2") } }
                .accessibilityLabel("\(card.title), \(card.subtitle)")
                .accessibilityHint("Plays the memory")
        }
    }

    private func story(_ card: MemoriesModel.Card) -> some View {
        // Clear `playing` ourselves: Environment dismiss often fails for a fullScreenCover inside NavigationStack,
        // so the only way out was to finish every photo (end of story calls close).
        MemoryStoryView(
            cards: model.cards,
            start: model.cards.firstIndex(of: card) ?? 0,
            entriesFor: { c in c.memory.ids.compactMap { model.entries[$0] } },
            onClose: { playing = nil },
            showAll: { current in
                playing = nil
                showingAll = current
            }
        )
    }
}

/// A memory's cover with its title, filling whatever frame it's given (Collections' row).
struct MemoryCover: View {
    let card: MemoriesModel.Card
    let cover: GalleryEntry?
    /// The large card at the top of Collections: bigger words, and a sharper photo to fill it.
    var large = false
    @State private var image: PlatformImage?

    var body: some View {
        let shown = image ?? cover.flatMap { ThumbnailPipeline.shared.cached($0)?.image }
        Color.tileBackground
            .overlay { if let shown { Image(platformImage: shown).resizable().scaledToFill() } }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(card.title).font(large ? .title3.bold() : .subheadline.bold()).lineLimit(2)
                    Text(card.subtitle).font(large ? .footnote : .caption2).lineLimit(1)
                }
                .foregroundStyle(.white)
                .shadow(radius: 3)
                .padding(large ? 14 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: large ? 16 : 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: large ? 16 : 12, style: .continuous))
            .task(id: cover?.id) {
                guard let cover else { return }
                for await img in ThumbnailPipeline.shared.images(for: cover, pixels: large ? 900 : 450) { image = img }
            }
    }
}

private struct MemoryCard: View {
    let card: MemoriesModel.Card
    let cover: GalleryEntry?
    @State private var image: PlatformImage?

    var body: some View {
        let shown = image ?? cover.flatMap { ThumbnailPipeline.shared.cached($0)?.image }
        Color.tileBackground
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay { if let shown { Image(platformImage: shown).resizable().scaledToFill() } }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.title).font(.title2.bold())
                    Text(card.subtitle).font(.subheadline)
                }
                .foregroundStyle(.white)
                .shadow(radius: 4)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .task(id: cover?.id) {
                guard let cover else { return }
                for await img in ThumbnailPipeline.shared.images(for: cover, pixels: 768) { image = img }
            }
    }
}

/// Holds the 30 fps playback clock outside `MemoryStoryView`'s `@State` so only the progress bar and zoom layer
/// redraw each frame, not the entire story hierarchy.
@MainActor
private final class StoryClock: ObservableObject {
    @Published var elapsed: Double = 0
}

private struct StoryZoomImage: View {
    let image: PlatformImage
    let active: Bool
    let reduceMotion: Bool
    let seconds: Double
    @ObservedObject var clock: StoryClock

    var body: some View {
        Image(platformImage: image)
            .resizable()
            .scaledToFit()
            .scaleEffect(active && !reduceMotion ? 1 + 0.06 * clock.elapsed / seconds : 1)
    }
}

private struct StoryProgressSegments: View {
    let count: Int
    let index: Int
    let active: Bool
    let seconds: Double
    @ObservedObject var clock: StoryClock

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<max(count, 1), id: \.self) { i in
                Capsule().fill(.white.opacity(0.35))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white)
                            .scaleEffect(x: fill(i), y: 1, anchor: .leading)
                    }
                    .frame(height: 2.5)
            }
        }
        .accessibilityHidden(true)
    }

    private func fill(_ i: Int) -> CGFloat {
        guard active, count > 0 else { return 0 }
        if i < index { return 1 }
        if i > index { return 0 }
        return CGFloat(min(1, clock.elapsed / seconds))
    }
}

/// A memory played like a story: the bar sits at the top, each photo plays for a few seconds, tap the sides to move
/// inside this memory, swipe sideways for the next or previous memory, swipe down or tap Close to leave.
struct MemoryStoryView: View {
    let cards: [MemoriesModel.Card]
    let start: Int
    let entriesFor: (MemoriesModel.Card) -> [GalleryEntry]
    /// Clears the fullScreenCover / sheet binding. Prefer this over Environment dismiss (unreliable in NavigationStack).
    let onClose: () -> Void
    let showAll: (MemoriesModel.Card) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cardIndex = 0
    @State private var index = 0
    /// Photos already decoded, keyed by memory and frame, so the neighbour is on screen before the swipe lands.
    @State private var images: [String: PlatformImage] = [:]
    /// Which keys already hold full screen-resolution images (vs quick thumbnail placeholders).
    @State private var fullLoaded: Set<String> = []
    /// Photos that wouldn't load (no connection, say). The story says so and moves on instead of spinning forever.
    @State private var failed: Set<String> = []
    @StateObject private var clock = StoryClock()
    @State private var holding = false
    @State private var paused = false
    private enum DragAxis { case horizontal, vertical }
    @State private var dragX: CGFloat = 0
    @State private var dragY: CGFloat = 0
    @State private var dragAxis: DragAxis?
    @State private var pageWidth: CGFloat = 1
    @State private var pageHeight: CGFloat = 900
    /// Bumped when a new drag or settle starts, so a finger can cancel a settle that has not landed yet.
    @State private var settleID = 0
    @State private var settling = false
    @State private var closing = false
    private static let seconds: Double = 4
    private static let tick: Double = 1.0 / 30
    /// The black gap between two memories while one slides over the other.
    private static let gap: CGFloat = 10

    init(cards: [MemoriesModel.Card], start: Int, entriesFor: @escaping (MemoriesModel.Card) -> [GalleryEntry], onClose: @escaping () -> Void, showAll: @escaping (MemoriesModel.Card) -> Void) {
        self.cards = cards
        self.start = start
        self.entriesFor = entriesFor
        self.onClose = onClose
        self.showAll = showAll
        let first = cards.isEmpty ? 0 : min(max(0, start), cards.count - 1)
        _cardIndex = State(initialValue: first)
    }

    private var card: MemoriesModel.Card { cards[min(max(0, cardIndex), cards.count - 1)] }
    private var entries: [GalleryEntry] { cards.isEmpty ? [] : entriesFor(card) }

    private var dismissScale: CGFloat {
        reduceMotion ? 1 : 1 - min(0.10, max(0, dragY) / 1400)
    }

    private var dismissCornerRadius: CGFloat {
        #if os(iOS)
        min(32, max(0, dragY) / 4)
        #else
        min(16, max(0, dragY) / 6)
        #endif
    }

    var body: some View {
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            let width = safe.size.width + insets.leading + insets.trailing
            let height = safe.size.height + insets.top + insets.bottom
            ZStack(alignment: .top) {
                // The gesture stays on a still layer covering the screen, so a downward drag
                // cannot slide the touch off the view and freeze the card halfway.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(storyDrag(width: width))
                    .simultaneousGesture(SpatialTapGesture().onEnded { value in
                        guard !closing, abs(dragX) < 1, abs(dragY) < 1 else { return }
                        move(value.location.x < width / 3 ? -1 : 1)
                    })

                // Clip the 3-page strip to the viewport before scaling and offsetting down, so
                // scaling shrinks around the screen center and neighbour pages never peek in.
                ZStack(alignment: .topLeading) {
                    HStack(spacing: Self.gap) {
                        storyPage(cardIndex - 1, width: width, insets: insets)
                        storyPage(cardIndex, width: width, insets: insets)
                        storyPage(cardIndex + 1, width: width, insets: insets)
                    }
                    .offset(x: -(width + Self.gap) + dragX)
                }
                .frame(width: width, height: height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: dismissCornerRadius, style: .continuous))
                .scaleEffect(dismissScale, anchor: .center)
                .offset(y: max(0, dragY))
                .allowsHitTesting(false)

                if cards.indices.contains(cardIndex) {
                    chrome(card, photos: entries, active: true, insets: insets)
                        .offset(x: dragX)
                        .opacity(dragY > 12 ? max(0, 1 - Double(dragY / 180)) : 1)
                        .frame(width: width, height: height, alignment: .top)
                        .clipped()
                        .scaleEffect(dismissScale, anchor: .center)
                        .offset(y: max(0, dragY))
                }
            }
            .frame(width: width, height: height, alignment: .top)
            .offset(x: -insets.leading, y: -insets.top)
            .onChange(of: width, initial: true) { _, new in pageWidth = new }
            .onChange(of: height, initial: true) { _, new in pageHeight = new }
        }
        // The black behind the card fades with the finger. It used to stop at a dark veil, and the
        // cover then slid that veil off on its own, so a second black sheet followed the photo.
        .background(Color.black.opacity(veil).ignoresSafeArea())
        .presentationBackground { Color.black.opacity(veil) }
        .task(id: "\(card.id)-\(index)-\(cardIndex)") { await preload() }
        .task { await play() }
        .onChange(of: index) { _, _ in
            clock.elapsed = 0
            holding = false
        }
    }

    /// One memory in the pager. Only the memory under the finger has the controls; the others are what slides in.
    @ViewBuilder private func storyPage(_ slot: Int, width: CGFloat, insets: EdgeInsets) -> some View {
        let active = slot == cardIndex
        ZStack {
            if cards.indices.contains(slot) {
                Color.black
                let item = cards[slot]
                let photos = entriesFor(item)
                let photo = active ? index : 0
                if photos.isEmpty {
                    Text("No photos in this memory").font(.subheadline).foregroundStyle(.white)
                } else if let image = images[cacheKey(item, photo)] {
                    StoryZoomImage(image: image, active: active, reduceMotion: reduceMotion, seconds: Self.seconds, clock: clock)
                } else if failed.contains(cacheKey(item, photo)) {
                    Label("This photo couldn't load", systemImage: "exclamationmark.icloud")
                        .font(.subheadline).foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .top) {
            // The open card's controls live in the safe area above. Neighbours carry their own so a swipe shows a header.
            if !active, cards.indices.contains(slot) {
                chrome(cards[slot], photos: entriesFor(cards[slot]), active: false, insets: insets)
            }
        }
        .accessibilityHidden(!active)
    }

    /// The open memory, in the shape of a highlight: one thin segment per photo, the cover, the title and the date.
    private func chrome(_ item: MemoriesModel.Card, photos: [GalleryEntry], active: Bool, insets: EdgeInsets) -> some View {
        let shown = active ? index : 0
        let cover = images[cacheKey(item, shown)]
        return VStack(alignment: .leading, spacing: 10) {
            StoryProgressSegments(count: photos.count, index: index, active: active, seconds: Self.seconds, clock: clock)
            HStack(alignment: .center, spacing: 8) {
                Group {
                    if let cover {
                        Image(platformImage: cover).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.2)
                    }
                }
                .frame(width: 32, height: 32)
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(item.subtitle).font(.caption).lineLimit(1)
                    }
                    if active {
                        Button("Show All") { showAll(item) }
                            .font(.subheadline.weight(.semibold))
                    }
                }
                Spacer(minLength: 8)
                if active {
                    Button { paused.toggle() } label: {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(paused ? "Play" : "Pause")
                    Button { close(animated: true) } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(width: 32, height: 32)
                            .background(.white.opacity(0.22), in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close")
                    .keyboardShortcut(.cancelAction)
                }
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            .shadow(radius: 3)
        }
        .padding(.leading, 12 + insets.leading)
        .padding(.trailing, 12 + insets.trailing)
        .padding(.top, 8 + insets.top)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .top)
        .background(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 160 + insets.top)
                .allowsHitTesting(false)
        }
    }

    /// The card follows the finger. Sideways reveals the next memory; down leaves. A short drag springs back.
    private func storyDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                guard !closing else { return }
                holding = true
                settling = false
                let dx = v.translation.width
                let dy = v.translation.height
                if dragAxis == nil {
                    settleID += 1
                    dragAxis = abs(dx) > abs(dy) ? .horizontal : .vertical
                }
                switch dragAxis {
                case .vertical:
                    dragX = 0
                    dragY = max(0, dy)
                case .horizontal:
                    dragY = 0
                    let dest = cardIndex + (dx < 0 ? 1 : -1)
                    dragX = cards.indices.contains(dest) ? dx : dx * 0.28
                case nil:
                    break
                }
            }
            .onEnded { v in
                guard !closing else { return }
                let axis = dragAxis
                dragAxis = nil
                holding = false
                let dx = v.translation.width
                let dy = v.translation.height
                let flickAcross = abs(v.predictedEndTranslation.width) > width * 0.55
                let flickDown = v.predictedEndTranslation.height > 280
                if axis == .vertical, dy > 0, dy > 110 || flickDown {
                    close(animated: true)
                    return
                }
                if axis == .horizontal, abs(dx) > width * 0.22 || flickAcross {
                    beginShift(dx < 0 ? 1 : -1)
                    return
                }
                springBack()
            }
    }

    /// Slide the rest of the way onto the next memory, then park there without moving the picture.
    private func beginShift(_ delta: Int) {
        let next = cardIndex + delta
        guard cards.indices.contains(next), !closing else { springBack(); return }
        let target = CGFloat(-delta) * (max(pageWidth, 1) + Self.gap)
        if reduceMotion {
            cardIndex = next
            index = 0
            clock.elapsed = 0
            dragX = 0
            dragY = 0
            return
        }
        settleID += 1
        let id = settleID
        settling = true
        Haptics.selection()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            dragX = target
            dragY = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
            guard id == settleID, !closing else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                cardIndex = next
                index = 0
                clock.elapsed = 0
                dragX = 0
                dragY = 0
                settling = false
            }
        }
    }

    private func springBack() {
        settleID += 1
        if reduceMotion {
            dragX = 0
            dragY = 0
            return
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            dragX = 0
            dragY = 0
        }
    }

    /// How much of the black behind the card is still there. A short pull keeps it; a close takes it to nothing.
    private var veil: Double { 1 - min(1, Double(max(0, dragY) / 320)) }

    private func close(animated: Bool = false) {
        guard !closing else { return }
        settleID += 1
        closing = true
        // The card has already left. Clearing the cover with the system animation would slide a
        // second black sheet down after it.
        let finish = {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { onClose() }
        }
        if animated && !reduceMotion {
            withAnimation(.easeOut(duration: 0.26)) { dragY = max(pageHeight, 900) + 40 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { finish() }
        } else {
            finish()
        }
    }

    /// One clock for the whole story: it stops while paused, held, or waiting for a photo that hasn't loaded yet.
    private func play() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(Self.tick * 1_000_000_000))
            guard !paused, !holding, !settling, fullLoaded.contains(cacheKey(card, index)) || failed.contains(cacheKey(card, index)) else { continue }
            clock.elapsed += Self.tick
            if clock.elapsed >= Self.seconds { move(1) }
        }
    }

    private func move(_ delta: Int) {
        let next = index + delta
        if next >= entries.count {
            if cardIndex < cards.count - 1 { beginShift(1) } else { close(animated: true) }
            return
        }
        if next < 0 {
            if cardIndex > 0 { beginShift(-1) } else { clock.elapsed = 0; index = 0 }
            return
        }
        clock.elapsed = 0
        index = next
    }

    private func cacheKey(_ item: MemoriesModel.Card, _ photo: Int) -> String { "\(item.id)#\(photo)" }

    /// Target pixel size for full-screen story frames, matching the display's native resolution.
    private var targetPixels: CGFloat {
        #if os(iOS)
        let scale = UITraitCollection.current.displayScale
        #else
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        #endif
        return min(2400, max(1600, max(pageWidth, pageHeight) * max(scale, 2)))
    }

    /// This photo, the next two, and the first frame of each neighbour, so a swipe never waits on a blank page.
    private func preload() async {
        var jobs: [(MemoriesModel.Card, Int, GalleryEntry, String)] = []
        var keep: Set<String> = []
        let add: (MemoriesModel.Card, Int) -> Void = { item, i in
            let photos = entriesFor(item)
            guard photos.indices.contains(i) else { return }
            let key = cacheKey(item, i)
            keep.insert(key)
            if !fullLoaded.contains(key) && !failed.contains(key) {
                jobs.append((item, i, photos[i], key))
            }
        }
        // Keep the previous slide in RAM briefly for instant back-tap; preload 2 slides ahead and the next memory's
        // cover at lower priority so neighbour loads never starve the slide on screen.
        if index > 0 { add(card, index - 1) }
        for i in [index, index + 1, index + 2] { add(card, i) }
        if cards.indices.contains(cardIndex + 1) { add(cards[cardIndex + 1], 0) }

        // Trim frames outside the active window so long stories don't grow RAM without bound.
        if images.count > keep.count + 4 {
            images = images.filter { keep.contains($0.key) }
            fullLoaded = fullLoaded.intersection(keep)
        }

        // Seed from RAM, disk thumbnail cache, or instant ThumbHash so a slide never flashes a black screen.
        let env = AppEnvironment.shared
        var seededThumb: Set<String> = []
        for (_, _, entry, key) in jobs where images[key] == nil {
            if let cached = ThumbnailPipeline.shared.cached(entry)?.image {
                images[key] = cached
                seededThumb.insert(key)
            } else if let item = entry.item, let cached = env.media.cachedThumbnail(for: item) ?? env.media.diskCachedThumbnail(for: item) {
                images[key] = cached
                seededThumb.insert(key)
            } else if let hash = entry.placeholderHash {
                if let blur = ThumbHashImages.shared.cached(hash) {
                    images[key] = blur
                } else if let blur = await ThumbHashImages.shared.image(for: hash) {
                    images[key] = blur
                }
            }
        }

        let maxPixel = targetPixels
        // Load the current slide first at highest priority, then preload neighbours at lower priority.
        let currentKey = cacheKey(card, index)
        if let first = jobs.first(where: { $0.3 == currentKey }) {
            let started = Date()
            if let asset = first.2.asset {
                // Local phone photo: show the on-device fast preview right away (never waiting on iCloud) so the
                // story never flashes a spinner, then upgrade to full screen resolution.
                if images[first.3] == nil,
                   let quick = await Self.localPreview(for: asset), !Task.isCancelled {
                    images[first.3] = quick
                }
            } else if !seededThumb.contains(first.3), let item = first.2.item,
                      !env.media.hasDisplayed(item), !env.media.hasCachedScreenCopy(item) {
                // For a cold cloud photo without a cached thumbnail, fetch the ~15 KB thumbnail at top priority first so
                // it appears in ~0.2 s instead of sitting behind a 3–4 MB original in TDLib's queue.
                if let thumb = try? await env.media.thumbnail(for: item, urgent: true, priority: 32), !Task.isCancelled {
                    if !fullLoaded.contains(first.3) { images[first.3] = thumb }
                    debugLog(String(format: "Memory slide thumb: card=%d slide=%d ms=%.0f", cardIndex, index, Date().timeIntervalSince(started) * 1000))
                }
            }
            if Task.isCancelled { return }
            if let image = await Self.image(for: first.2, maxPixel: maxPixel, priority: 32) {
                images[first.3] = image
                fullLoaded.insert(first.3)
                debugLog(String(format: "Memory slide: card=%d slide=%d cloudOnly=%d hasD=%d ms=%.0f", cardIndex, index, first.2.isCloudOnly ? 1 : 0, first.2.item?.hasScreenCopy == true ? 1 : 0, Date().timeIntervalSince(started) * 1000))
            } else if images[first.3] != nil {
                // Offline iCloud-optimized local photo: keep the on-device preview and let the story play.
                fullLoaded.insert(first.3)
            } else {
                failed.insert(first.3)
                debugLog("Memory slide failed: card=\(cardIndex) slide=\(index)")
            }
        }
        let rest = jobs.filter { $0.3 != currentKey }
        guard !rest.isEmpty else { return }
        await withTaskGroup(of: (String, PlatformImage?).self) { group in
            for (_, _, entry, key) in rest {
                group.addTask { (key, await Self.image(for: entry, maxPixel: maxPixel, priority: 12)) }
            }
            for await (key, image) in group {
                if Task.isCancelled { break }
                if let image {
                    images[key] = image
                    fullLoaded.insert(key)
                } else if images[key] != nil {
                    fullLoaded.insert(key)
                } else {
                    failed.insert(key)
                }
            }
        }
    }

    /// Instant on-device preview for a local PHAsset (never touches the network).
    private static func localPreview(for asset: PHAsset) async -> PlatformImage? {
        guard let raw = await AppEnvironment.shared.photos.image(
            for: asset, targetSize: CGSize(width: 900, height: 900), mode: .fastFormat, allowNetwork: false
        ) else { return nil }
        #if os(iOS)
        return await raw.byPreparingForDisplay() ?? raw
        #else
        return raw
        #endif
    }

    /// Screen-sized from the photo on this device; a cloud photo loads its screen copy (`d`) when present, else
    /// its full displayed file (`e`/`o`), falling back to the thumbnail only if the download fails.
    private static func image(for entry: GalleryEntry, maxPixel: CGFloat, priority: Int = 32) async -> PlatformImage? {
        let env = AppEnvironment.shared
        if let asset = entry.asset {
            let size = CGSize(width: maxPixel, height: maxPixel)
            // Try strictly on-device first so local photos never wait on iCloud; only hit the network if needed and online.
            let raw: PlatformImage?
            if let local = await env.photos.image(for: asset, targetSize: size, allowNetwork: false) {
                raw = local
            } else if NetworkStatus.shared.isOnline {
                raw = await env.photos.image(for: asset, targetSize: size, allowNetwork: true)
            } else {
                raw = await env.photos.image(for: asset, targetSize: CGSize(width: 900, height: 900), mode: .fastFormat, allowNetwork: false)
            }
            guard let raw else { return nil }
            #if os(iOS)
            return await raw.byPreparingForDisplay() ?? raw
            #else
            return raw
            #endif
        }
        guard let item = entry.item else { return nil }
        if let first = try? await env.media.shownFirst(for: item, priority: priority),
           let img = await Task.detached(priority: .userInitiated, operation: { CloudMediaService.downsampled(first.url, maxPixel: maxPixel) }).value {
            return img
        }
        return try? await env.media.thumbnail(for: item, urgent: priority >= 32, priority: priority)
    }
}
