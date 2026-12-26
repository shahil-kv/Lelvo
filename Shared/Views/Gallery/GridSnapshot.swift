#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// What a photo grid shows, built away from the main thread when the library is large: adding 100,000 ids to a
/// snapshot held the main thread for seconds, with the whole app frozen.
struct GridSnapshot: @unchecked Sendable {
    /// Below this, building is quick and the grid can stay in step with the view that asked for it.
    static let backgroundBuildAbove = 5_000

    /// Nil when section and item ids match the previous snapshot (e.g. only backup badges changed),
    /// skipping expensive `NSDiffableDataSourceSnapshot` construction and `CollectionViewCore` diffing.
    let snapshot: NSDiffableDataSourceSnapshot<String, String>?
    let entries: [String: GalleryEntry]
    let sections: [String: GallerySection]
    /// The sections in order. Asking the data source copies its whole snapshot, every id included, which at 100,000
    /// items is too slow to do for each header that scrolls into view.
    let sectionIds: [String]

    init(_ list: [GallerySection], existingSectionIds: [String] = [], existingSections: [String: GallerySection] = [:]) {
        let total = list.reduce(0) { $0 + $1.entries.count }
        var entries: [String: GalleryEntry] = [:]
        entries.reserveCapacity(total)
        var sections: [String: GallerySection] = [:]
        sections.reserveCapacity(list.count)
        let ids = list.map(\.id)
        let unchangedStructure = Self.hasSameStructure(list, ids: ids, existingSectionIds: existingSectionIds, existingSections: existingSections)

        var snapshot: NSDiffableDataSourceSnapshot<String, String>?
        if !unchangedStructure {
            var built = NSDiffableDataSourceSnapshot<String, String>()
            built.appendSections(ids)
            for s in list {
                sections[s.id] = s
                built.appendItems(s.entries.map(\.id), toSection: s.id)
                for e in s.entries { entries[e.id] = e }
            }
            snapshot = built
        } else {
            for s in list {
                sections[s.id] = s
                for e in s.entries { entries[e.id] = e }
            }
        }
        self.snapshot = snapshot
        self.entries = entries
        self.sections = sections
        self.sectionIds = ids
    }

    private static func hasSameStructure(
        _ list: [GallerySection],
        ids: [String],
        existingSectionIds: [String],
        existingSections: [String: GallerySection]
    ) -> Bool {
        // Always build a real snapshot on first load or when clearing to empty.
        guard !existingSectionIds.isEmpty, ids == existingSectionIds else { return false }
        for s in list {
            guard let old = existingSections[s.id], old.entries.count == s.entries.count else { return false }
            for i in s.entries.indices where s.entries[i].id != old.entries[i].id { return false }
        }
        return true
    }

    /// Builds `list` and hands it to `apply` on the main thread: at once when it's small, otherwise after building in
    /// the background. A newer build cancels an older one through `task`.
    @MainActor
    static func build(
        _ list: [GallerySection],
        existingSectionIds: [String] = [],
        existingSections: [String: GallerySection] = [:],
        task: inout Task<Void, Never>?,
        apply: @escaping @MainActor (GridSnapshot) -> Void
    ) {
        task?.cancel()
        task = nil
        guard list.reduce(0, { $0 + $1.entries.count }) > backgroundBuildAbove else {
            apply(GridSnapshot(list, existingSectionIds: existingSectionIds, existingSections: existingSections))
            return
        }
        task = Task { @MainActor in
            let built = await Task.detached(priority: .userInitiated) {
                GridSnapshot(list, existingSectionIds: existingSectionIds, existingSections: existingSections)
            }.value
            guard !Task.isCancelled else { return }
            apply(built)
        }
    }
}
