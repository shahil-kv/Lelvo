import Foundation

/// A node in an Apple Photos album hierarchy: either a folder (`PHCollectionList`) containing nested folders and
/// albums, or an album (`PHAssetCollection` or cloud-only album).
public enum AlbumTreeNode: Identifiable, Hashable, Sendable {
    case folder(id: String, title: String, children: [AlbumTreeNode])
    case album(id: String, title: String, localIds: Set<String>)

    public var id: String {
        switch self {
        case .folder(let id, _, _): return id
        case .album(let id, _, _): return id
        }
    }

    public var title: String {
        switch self {
        case .folder(_, let title, _): return title
        case .album(_, let title, _): return title
        }
    }

    public var isFolder: Bool {
        if case .folder = self { return true }
        return false
    }
}

/// Pure operations on `AlbumTreeNode` trees so iOS Collections and the macOS sidebar share the exact same
/// hierarchy rules, cloud-album merging, and pruning.
public enum AlbumFolderTree {
    /// Breadcrumb separator used for nested cloud album paths (`"2017 › chicago"`). Unambiguous against literal `/`
    /// in top-level album names (such as `"Work/Trips"` or `"Summer 24/25"`) and human-readable on older versions.
    public static let pathSeparator = " \u{203A} "

    public struct AlbumLeaf: Equatable, Sendable {
        public let id: String
        public let title: String
        /// Folder-qualified path stored in cloud metadata (`"2017 › chicago"` when nested, `"WhatsApp"` at top level).
        public let path: String
        public let localIds: Set<String>

        public init(id: String, title: String, path: String? = nil, localIds: Set<String>) {
            self.id = id
            self.title = title
            self.path = path ?? title
            self.localIds = localIds
        }
    }

    /// Escapes a literal separator inside a single folder or album name when joining into a nested cloud path.
    private static func sanitizeSegment(_ raw: String) -> String {
        let trimmed = MetaLog.albumName(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.replacingOccurrences(of: pathSeparator, with: " > ")
    }

    /// Encodes a folder chain + album title into a backward-compatible Format 1 album string (`"2017 › chicago"`).
    /// Top-level albums stay completely unchanged (including literal `/` such as `"Work/Trips"`).
    public static func encodedPath(folders: [String], album: String) -> String {
        let cleanAlbum = MetaLog.albumName(album) ?? album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folders.isEmpty else { return cleanAlbum }
        let parts = folders.map(sanitizeSegment).filter { !$0.isEmpty } + [sanitizeSegment(cleanAlbum)]
        return parts.joined(separator: pathSeparator)
    }

    /// Splits a cloud album string into `(folders, album)`. Top-level strings (including `"Work/Trips"`) have empty
    /// `folders` and preserve their exact literal name.
    public static func splitPath(_ raw: String) -> (folders: [String], album: String) {
        let clean = MetaLog.albumName(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.contains(pathSeparator) else { return ([], clean) }
        let parts = clean.components(separatedBy: pathSeparator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = parts.last else { return ([], clean) }
        return (Array(parts.dropLast()), last)
    }

    /// True when `raw` represents a nested folder path rather than a top-level album name.
    public static func isNestedPath(_ raw: String) -> Bool {
        raw.contains(pathSeparator)
    }

    /// Flattens every album leaf in depth-first order with its full folder path so callers can count all albums in
    /// one `O(N)` pass.
    public static func allAlbums(in nodes: [AlbumTreeNode]) -> [AlbumLeaf] {
        var out: [AlbumLeaf] = []
        func walk(_ list: [AlbumTreeNode], folders: [String]) {
            for node in list {
                switch node {
                case .folder(_, let title, let children):
                    walk(children, folders: folders + [title])
                case .album(let id, let title, let localIds):
                    let path = encodedPath(folders: folders, album: title)
                    out.append(AlbumLeaf(id: id, title: title, path: path, localIds: localIds))
                }
            }
        }
        walk(nodes, folders: [])
        return out
    }

    /// Maps each PhotoKit album local identifier to its folder-qualified cloud path (`"2017 › chicago"` or `"WhatsApp"`).
    public static func pathByAlbumId(in nodes: [AlbumTreeNode]) -> [String: String] {
        var out: [String: String] = [:]
        for leaf in allAlbums(in: nodes) {
            out[leaf.id] = leaf.path
        }
        return out
    }

    /// Appends cloud-only album names (from `MediaItem.albums`) into `nodes`, reconstructing nested folders for
    /// encoded folder paths (`"2017 › chicago"`) while keeping legacy flat cloud names accessible if no exact
    /// top-level match exists.
    public static func mergingCloudAlbums(_ cloudNames: Set<String>, into nodes: [AlbumTreeNode]) -> [AlbumTreeNode] {
        let existingLeaves = allAlbums(in: nodes)
        var existingPaths = Set(existingLeaves.map { MetaLog.albumName($0.path) ?? $0.path })

        let candidates = Set(cloudNames.compactMap { MetaLog.albumName($0) })
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        var root = nodes
        for raw in candidates {
            let (folders, albumTitle) = splitPath(raw)
            let canonicalPath = encodedPath(folders: folders, album: albumTitle)
            if existingPaths.contains(canonicalPath) { continue }
            existingPaths.insert(canonicalPath)
            let leaf = AlbumTreeNode.album(id: "cloud-album|\(canonicalPath)", title: albumTitle, localIds: [])
            if folders.isEmpty {
                root.append(leaf)
            } else {
                root = insert(leaf, into: root, folders: folders, prefix: [])
            }
        }
        return root
    }

    private static func insert(_ leaf: AlbumTreeNode, into nodes: [AlbumTreeNode], folders: [String], prefix: [String]) -> [AlbumTreeNode] {
        guard let head = folders.first else { return nodes + [leaf] }
        let rest = Array(folders.dropFirst())
        let nextPrefix = prefix + [head]
        var updated = nodes
        if let idx = updated.firstIndex(where: {
            if case .folder(_, let title, _) = $0 {
                return (MetaLog.albumName(title) ?? title).caseInsensitiveCompare(head) == .orderedSame
            }
            return false
        }), case .folder(let id, let title, let children) = updated[idx] {
            updated[idx] = .folder(id: id, title: title, children: insert(leaf, into: children, folders: rest, prefix: nextPrefix))
            return updated
        }
        let folderId = "cloud-folder|\(nextPrefix.joined(separator: pathSeparator))"
        let newFolder = AlbumTreeNode.folder(id: folderId, title: head, children: insert(leaf, into: [], folders: rest, prefix: nextPrefix))
        updated.append(newFolder)
        return updated
    }

    /// Prunes empty albums (when `keepEmptyAlbums` is false) and any folders left with no children.
    public static func pruning(_ nodes: [AlbumTreeNode], albumCounts: [String: Int], keepEmptyAlbums: Bool) -> [AlbumTreeNode] {
        nodes.compactMap { node in
            switch node {
            case .album(let id, _, _):
                if keepEmptyAlbums || (albumCounts[id] ?? 0) > 0 { return node }
                return nil
            case .folder(let id, let title, let children):
                let kept = pruning(children, albumCounts: albumCounts, keepEmptyAlbums: keepEmptyAlbums)
                guard !kept.isEmpty else { return nil }
                return .folder(id: id, title: title, children: kept)
            }
        }
    }

    /// Total number of album leaves inside `children` (across nested subfolders).
    public static func albumCount(in children: [AlbumTreeNode]) -> Int {
        children.reduce(0) { sum, node in
            switch node {
            case .album: return sum + 1
            case .folder(_, _, let nested): return sum + albumCount(in: nested)
            }
        }
    }

    /// First non-nil cover found among descendant albums, depth-first.
    public static func firstCover<Cover>(in children: [AlbumTreeNode], coversByAlbumId: [String: Cover]) -> Cover? {
        for node in children {
            switch node {
            case .album(let id, _, _):
                if let cover = coversByAlbumId[id] { return cover }
            case .folder(_, _, let nested):
                if let cover = firstCover(in: nested, coversByAlbumId: coversByAlbumId) { return cover }
            }
        }
        return nil
    }
}
