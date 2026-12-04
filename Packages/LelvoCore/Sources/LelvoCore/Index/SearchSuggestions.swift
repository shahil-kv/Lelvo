import Foundation

/// What Search offers before and while typing: places, months and kinds of photo, each with the newest item it finds as
/// its cover. Made in one pass over the timeline, off the main thread, with the same words search uses, so choosing one
/// always finds photos.
public struct SearchSuggestions: Sendable, Equatable {
    public enum Category: String, Sendable, Hashable, CaseIterable {
        case place, month, kind
    }

    /// The kinds of photo search knows by name. Their titles are words the search index already has for them.
    public enum Kind: Int, Sendable, Hashable, CaseIterable {
        case videos, favorites, screenshots, livePhotos

        public var title: String {
            switch self {
            case .videos: "Videos"
            case .favorites: "Favorites"
            case .screenshots: "Screenshots"
            case .livePhotos: "Live Photos"
            }
        }
    }

    public struct Item: Sendable, Equatable, Hashable, Identifiable {
        public let category: Category
        /// Shown on the tile, and typed into the field when it's chosen.
        public let title: String
        /// How many items it found when the suggestions were made. Used for order only: the search that runs when it's
        /// chosen can also match file names and albums, so this isn't shown as a result count.
        public let count: Int
        /// The newest item it found.
        public let coverId: String
        /// Set for `.kind` items.
        public let kind: Kind?
        /// `title` through `SearchMatcher.words`, made once so matching while typing does no string work.
        let words: [String]

        public var id: String { "\(category.rawValue)|\(title)" }

        init(category: Category, title: String, count: Int, coverId: String, kind: Kind? = nil) {
            self.category = category
            self.title = title
            self.count = count
            self.coverId = coverId
            self.kind = kind
            words = SearchMatcher.words(title)
        }
    }

    /// Most items first.
    public private(set) var places: [Item] = []
    /// Newest first.
    public private(set) var months: [Item] = []
    /// In `Kind` order, only kinds that have items.
    public private(set) var kinds: [Item] = []

    public static let empty = SearchSuggestions()

    public init() {}

    /// Every cover, so the app can find just those entries.
    public var coverIds: Set<String> { Set((places + months + kinds).map(\.coverId)) }

    /// Places, kinds and months with a word starting with each typed word, most items first, at most `limit`. One that
    /// is exactly the typed text is left out: it was just chosen, and its photos are already showing.
    public func matching(_ query: String, limit: Int = 3) -> [Item] {
        let terms = SearchMatcher.words(query)
        guard !terms.isEmpty, limit > 0 else { return [] }
        // Ties keep places, kinds, months in their own order (newest month first), whatever the sort does.
        return (places + kinds + months).enumerated()
            .filter { $0.element.words != terms && SearchMatcher.matches(query: terms, known: $0.element.words) }
            .sorted { ($0.element.count, -$0.offset) > ($1.element.count, -$1.offset) }
            .prefix(limit)
            .map(\.element)
    }

    /// Collects suggestions from timeline entries given newest first.
    public struct Builder: Sendable {
        private var places: [String: (count: Int, cover: String)] = [:]
        private var monthOrder: [String] = []
        private var months: [String: (count: Int, cover: String)] = [:]
        private var kinds: [Kind: (count: Int, cover: String)] = [:]

        public init() {}

        /// One timeline entry. `place` is the city (the first part of the place name); `month` its month as shown
        /// ("December 2026"). Entries come newest first, so the first one seen is the cover.
        public mutating func add(id: String, place: String?, month: String?, kinds entryKinds: Set<Kind>) {
            if let name = place?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                places[name, default: (0, id)].count += 1
            }
            if let month, !month.isEmpty {
                if months[month] == nil { monthOrder.append(month) }
                months[month, default: (0, id)].count += 1
            }
            for kind in entryKinds { kinds[kind, default: (0, id)].count += 1 }
        }

        public func build() -> SearchSuggestions {
            var s = SearchSuggestions()
            s.places = places
                .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }
                .map { Item(category: .place, title: $0.key, count: $0.value.count, coverId: $0.value.cover) }
            s.months = monthOrder.map { Item(category: .month, title: $0, count: months[$0]!.count, coverId: months[$0]!.cover) }
            s.kinds = Kind.allCases.compactMap { kind in
                kinds[kind].map { Item(category: .kind, title: kind.title, count: $0.count, coverId: $0.cover, kind: kind) }
            }
            return s
        }
    }
}
