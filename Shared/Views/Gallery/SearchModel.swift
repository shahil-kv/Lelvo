import Combine
import SwiftUI
import LelvoCore

/// The search field's state: results (timeline entry ids) for the current text, computed off the main thread a moment
/// after typing stops, plus suggestions and how far the index has got.
@MainActor
final class SearchModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var results: Set<String> = []
    /// Still looking for the current text, so an empty `results` doesn't mean "no results" yet.
    @Published private(set) var isPending = false
    /// Free search found nothing, but Vision text/things would — show the Plus unlock row.
    @Published private(set) var needsPlusForQuery = false
    /// Places, months and kinds under an empty field.
    @Published private(set) var suggestions = SearchSuggestions.empty
    /// The entries suggestions use as covers, by id.
    @Published private(set) var covers: [String: GalleryEntry] = [:]
    /// Suggestions matching the text being typed, shown above the results.
    @Published private(set) var matches: [SearchSuggestions.Item] = []
    /// What was searched before, newest first (kept on this device only).
    @Published private(set) var recent: [String] = UserDefaults.standard.stringArray(forKey: SearchModel.recentKey) ?? []
    private static let recentKey = "recentSearches"
    @Published private(set) var status = ""
    private var task: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var plusCancellable: AnyCancellable?
    private var freeIndex = SearchIndex.empty
    private var fullIndex = SearchIndex.empty
    private var entries: [GalleryEntry] = []
    private var lastFingerprint: Int?
    private var lastIncludeFree: Bool?
    private var corpusTask: Task<Void, Never>?

    init() {
        observer = NotificationCenter.default.addObserver(forName: SearchService.didIndex, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStatus()
                self?.rebuild(force: true)
            }
        }
        // Re-run active queries and update status immediately when Plus unlocks or changes.
        plusCancellable = PlusStore.shared.$isPlus
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.refreshStatus()
                    self?.rebuild(force: true)
                }
            }
    }

    /// The timeline changed: rebuild the word list (off the main thread) only when searchable fields changed.
    func update(entries: [GalleryEntry]) {
        self.entries = entries
        rebuild(force: false)
    }

    nonisolated private static func fingerprint(_ entries: [GalleryEntry]) -> Int {
        var h = Hasher()
        h.combine(entries.count)
        for e in entries {
            h.combine(e.id)
            h.combine(e.date)
            h.combine(e.isFavorite)
            h.combine(e.item?.filename)
            if let albums = e.item?.albums, !albums.isEmpty { h.combine(albums) }
        }
        return h.finalize()
    }

    private func rebuild(force: Bool) {
        corpusTask?.cancel()
        let entries = self.entries
        let previous = self.lastFingerprint
        let previousIncludeFree = self.lastIncludeFree
        let includeFree = !PlusStore.shared.isPlus
        let search = AppEnvironment.shared.search!
        corpusTask = Task {
            let result = await Task.detached(priority: .utility) { () -> (Int, Bool, SearchService.Indexes, SearchSuggestions, [String: GalleryEntry])? in
                let fp = Self.fingerprint(entries)
                if !force, fp == previous, previousIncludeFree == includeFree { return nil }
                let suggested = search.suggestions(for: entries)
                let wanted = suggested.coverIds
                var covers: [String: GalleryEntry] = [:]
                covers.reserveCapacity(wanted.count)
                for e in entries where wanted.contains(e.id) { covers[e.id] = e }
                return (fp, includeFree, search.index(for: entries, includeFree: includeFree), suggested, covers)
            }.value
            guard !Task.isCancelled, let (fp, builtFree, built, suggested, covers) = result else { return }
            lastFingerprint = fp
            lastIncludeFree = builtFree
            freeIndex = built.free
            fullIndex = built.full
            if suggested != suggestions { suggestions = suggested }
            if covers != self.covers {
                self.covers = covers
                warmCovers(suggested: suggested, covers: covers)
            }
            run()
        }
    }

    /// Drops the in-memory inverted indexes under memory pressure when the user isn't actively searching;
    /// they rebuild automatically on the next Search tab visit or timeline update.
    func trimMemory() {
        guard !isSearching else { return }
        corpusTask?.cancel()
        corpusTask = nil
        freeIndex = .empty
        fullIndex = .empty
        lastFingerprint = nil
        lastIncludeFree = nil
    }

    private var warmTask: Task<Void, Never>?

    /// Quietly caches the visible Place and Month cover thumbnails so opening Search shows photos right away.
    private func warmCovers(suggested: SearchSuggestions, covers: [String: GalleryEntry]) {
        warmTask?.cancel()
        let ids = suggested.places.prefix(12).map(\.coverId) + suggested.months.prefix(8).map(\.coverId)
        let items = ids.compactMap { covers[$0]?.item }
        guard !items.isEmpty else { return }
        warmTask = Task.detached(priority: .utility) {
            guard let media = AppEnvironment.shared.media else { return }
            for item in items {
                if Task.isCancelled { break }
                if media.cachedThumbnail(for: item) != nil || media.diskCachedThumbnail(for: item) != nil { continue }
                _ = try? await media.thumbnail(for: item, urgent: false, priority: 16)
            }
        }
    }

    deinit {
        warmTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var isSearching: Bool { !SearchMatcher.words(query).isEmpty }

    /// Goes up each time a suggestion or recent search is chosen, so the screen can lower the keyboard to show the photos.
    @Published private(set) var choices = 0

    /// A suggestion was tapped: search for it immediately without typing debounce.
    func choose(_ text: String) {
        query = text
        remember(text)
        choices += 1
        run(immediate: true)
    }

    /// Keeps a search that found something, so it's offered next time.
    func remember(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        recent = [clean] + recent.filter { $0.caseInsensitiveCompare(clean) != .orderedSame }
        recent = Array(recent.prefix(20))
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    /// The Search key: keeps the search if it finds something. Results arrive a moment after the last letter, so a
    /// quick press has to wait for them, or it's judged by the previous letters' results.
    func submit() {
        let text = query, running = task
        Task {
            await running?.value
            guard text == query, !results.isEmpty else { return }
            remember(text)
        }
    }

    /// Takes one search off the recent list.
    func removeRecent(_ text: String) {
        recent.removeAll { $0 == text }
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }

    func run(immediate: Bool = false) {
        task?.cancel()
        let text = query
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A few hundred titles whose words were made in advance: quick enough to do on every letter.
        // Hide a suggestion row when the query already matches it verbatim (e.g. after tapping a Place or Month).
        let matched = suggestions.matching(text).filter { $0.title.caseInsensitiveCompare(trimmed) != .orderedSame }
        if matched != matches { matches = matched }
        guard !SearchMatcher.words(text).isEmpty else {
            results = []; isPending = false; needsPlusForQuery = false; return
        }
        isPending = true
        let free = freeIndex
        let full = fullIndex
        let isPlus = PlusStore.shared.isPlus
        if !isPlus, lastIncludeFree == false {
            rebuild(force: true)
            return
        }
        task = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
            }
            let (freeHits, fullHits) = await Task.detached(priority: .userInitiated) {
                isPlus ? ([], full.search(text)) : (free.search(text), full.search(text))
            }.value
            let semanticHits = SemanticSearchService.shared.isReady
                ? await SemanticSearchService.shared.search(query: text)
                : []
            guard !Task.isCancelled, text == query else { return }
            let ranked = HybridSearchRanker.rank(
                freeHits: freeHits,
                plusLayer1Hits: fullHits,
                semanticHits: semanticHits,
                isPlus: isPlus,
                plusOffered: PlusStore.offered && PlusReleaseFlags.smartSearch
            )
            let set = Set(ranked.orderedKeys)
            if set != results { results = set }
            needsPlusForQuery = ranked.needsPlusForQuery
            isPending = false
        }
    }

    func load() {
        let search = AppEnvironment.shared.search!
        refreshStatus()
        search.indexInForeground()
    }

    private func refreshStatus() {
        let s = AppEnvironment.shared.search.status
        let isPlus = PlusStore.shared.isPlus
        if s.total == 0 || s.indexed >= s.total {
            if isPlus {
                status = "Search looks at places, dates, text, and scenes in your photos, on this \(Device.name)."
            } else if PlusStore.offered && PlusReleaseFlags.smartSearch {
                status = "Places, dates, and media types are free. Text and scenes in photos are included with Lelvo Plus."
            } else {
                status = "Search looks at places, dates, albums, and media types, on this \(Device.name)."
            }
        } else {
            status = "\(s.indexed.formatted()) of \(s.total.formatted()) photos read for search. Reading continues while Lelvo is open."
        }
    }
}
