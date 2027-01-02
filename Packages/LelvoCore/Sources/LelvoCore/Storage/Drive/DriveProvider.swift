import Foundation
import CryptoKit

/// Google Drive behind the storage contract (phase-3-drive.md, task 3.4; CLOUD_FORMAT §10). Pinned to one library
/// folder, found by its hidden tag (never by name or place: the user may rename or move it), under the `drive.file`
/// scope: Lelvo sees only what it made. Every object is CGFE ciphertext with an opaque
/// name; its encrypted caption is the file's `description` (Q9, 16 KB cap). A part counts as stored only when Drive's
/// size and SHA-256 both match the bytes sent (`limits.requiresChecksum`).
///
/// PRIOR_ART.md, Drive rows: objects are file ids, never names (Drive allows duplicate names); an empty first listing
/// of a library that had items is an error, never "everything is gone"; deletes are real deletes, Lelvo keeps its own
/// 30 days; the 750 GB a day cap pauses backups for 24 h.
public actor DriveProvider: StorageProvider {
    public static let headerName = DriveFormat.headerFileName
    /// Spike 3.1: Drive keeps a 16 KB `description` and refuses 25 KB.
    public static let maxCaptionBytes = DriveFormat.maxCaptionBytes
    /// Two at once until 3.8 measures more, like Telegram (AGENTS.md 3).
    /// Parallel uploads for Google Drive (stays well under Google's ~10 req/s per-client rate limit; Telegram stays at 2).
    public static let parallelUploads = 4
    /// Same part size rule as Telegram's standard limit (CLOUD_FORMAT §5): one part on disk at a time next to the export
    /// stays as small as it is today. Drive itself would take up to 5 TB.
    public static let partLimit = DriveFormat.partLimit
    /// Seconds between asks for a checksum Drive hasn't worked out yet (0 = at once): about 7 s in all.
    static let checksumWaits: [Double] = [0, 1, 2, 4]

    public nonisolated let kind: StorageKind = .drive
    public nonisolated let limits = ProviderLimits(parallelUploads: DriveProvider.parallelUploads,
                                                   maxObjectSize: DriveProvider.partLimit,
                                                   partSize: DriveProvider.partLimit, requiresChecksum: true)
    /// The library folder this provider acts on, fixed for its life.
    public nonisolated let folderId: String

    private let client: DriveClient
    private let sessions: DriveUploadSessionStore
    private let hadItems: @Sendable () -> Bool
    private let forgetSignIn: @Sendable () async -> Void
    /// When the folder was last seen usable, so `put` checks it once a minute rather than every part.
    private var folderCheckedAt: Date?
    private var running = 0
    private var waiting: [(id: UUID, cont: CheckedContinuation<Void, Error>)] = []

    public init(client: DriveClient, folderId: String, sessions: DriveUploadSessionStore,
                hadItems: @escaping @Sendable () -> Bool, forgetSignIn: @escaping @Sendable () async -> Void,
                ownDeletes: IdSet = DriveProvider.sharedOwnDeletes) {
        self.ownDeletes = ownDeletes
        self.client = client
        self.folderId = folderId
        self.sessions = sessions
        self.hadItems = hadItems
        self.forgetSignIn = forgetSignIn
    }

    // MARK: - Library setup (not part of the contract: each provider sets up its own library)

    /// One library as Drive holds it. `title` is the folder's name right now: the user may have renamed it.
    public struct Library: Hashable, Sendable {
        public let folderId: String
        public let libraryId: String
        public let title: String
        public let createdTime: Date?
        public let modifiedTime: Date?

        public init(folderId: String, libraryId: String, title: String, createdTime: Date? = nil, modifiedTime: Date? = nil) {
            self.folderId = folderId
            self.libraryId = libraryId
            self.title = title
            self.createdTime = createdTime
            self.modifiedTime = modifiedTime
        }
    }

    /// Every library this app made, oldest first, wherever the user moved them and whatever they are called now.
    public static func libraries(_ client: DriveClient) async throws -> [Library] {
        try await librariesWithHeaderCopy(client).map(\.library)
    }

    /// Every library folder plus whether its `appProperties` already carries a valid encrypted header copy.
    /// Lets discovery verify modern Drive libraries in a single Drive API request instead of 2+ per folder.
    public static func librariesWithHeaderCopy(_ client: DriveClient) async throws -> [(library: Library, hasValidEncryptedHeader: Bool)] {
        try await librariesWithParsedHeader(client).map { ($0.library, $0.header != nil) }
    }

    /// Every library folder plus its parsed encrypted `LibraryHeader` from `appProperties` (nil only for legacy folders
    /// without an inline copy), allowing discovery and opening a library to skip redundant `library.cg` fetches.
    public static func librariesWithParsedHeader(_ client: DriveClient) async throws -> [(library: Library, header: LibraryHeader?)] {
        try await librariesWithDiscoveryInfo(client).map { ($0.library, $0.header) }
    }

    /// Same as `librariesWithParsedHeader` plus each folder's `appProperties`, so fallback `readHeader` checks on
    /// legacy or incomplete folders skip an extra `GET /files/{folderId}` round-trip.
    public static func librariesWithDiscoveryInfo(_ client: DriveClient) async throws -> [(library: Library, header: LibraryHeader?, appProperties: [String: String])] {
        try await client.tagged(DriveFormat.Tag.kind, DriveFormat.Tag.library).compactMap { f in
            guard let id = DriveFormat.libraryId(appProperties: f.appProperties) else { return nil }
            let copyLines = DriveFormat.HeaderCopy.lines(f.appProperties)
            let parsed: LibraryHeader?
            if !copyLines.isEmpty,
               case .found(let h) = LibraryHeader.parseResult(copyLines.joined(separator: "\n")),
               h.encrypted {
                parsed = h
            } else {
                parsed = nil
            }
            return (Library(folderId: f.id, libraryId: id, title: f.name, createdTime: f.createdTime, modifiedTime: f.modifiedTime), parsed, f.appProperties)
        }
    }

    /// Libraries in Drive's trash: nothing is lost yet, and the user can restore them from there.
    public static func librariesInTrash(_ client: DriveClient) async throws -> [Library] {
        try await client.tagged(DriveFormat.Tag.kind, DriveFormat.Tag.library, inTrash: true).compactMap { f in
            guard let id = DriveFormat.libraryId(appProperties: f.appProperties) else { return nil }
            return Library(folderId: f.id, libraryId: id, title: f.name, createdTime: f.createdTime, modifiedTime: f.modifiedTime)
        }
    }

    /// Makes a library folder inside the "Lelvo" folder (made too, the first time) with an optional read-me. The header
    /// is written next, by `writeHeader` or `writeInitialHeader`, once the keys exist. Never touches an existing library.
    public static func createLibrary(_ client: DriveClient, title: String, staging: URL, writeReadMe: Bool = true) async throws -> Library {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let root: DriveFile
        if let found = try await client.tagged(DriveFormat.Tag.kind, DriveFormat.Tag.root).first {
            root = found
        } else {
            root = try await client.createFolder(named: DriveFormat.rootFolderName, appProperties: [DriveFormat.Tag.kind: DriveFormat.Tag.root],
                                                 colorRgb: DriveFormat.folderColor)
        }
        let libraryId = DriveFormat.newLibraryId()
        let folder = try await client.createFolder(named: name.isEmpty ? DriveFormat.defaultLibraryTitle : name, parent: root.id,
                                                   appProperties: [DriveFormat.Tag.kind: DriveFormat.Tag.library,
                                                                   DriveFormat.Tag.libraryId: libraryId],
                                                   colorRgb: DriveFormat.folderColor)
        if writeReadMe {
            await Self.writeReadMe(client, folderId: folder.id, staging: staging)
        }
        return Library(folderId: folder.id, libraryId: libraryId, title: folder.name, createdTime: folder.createdTime, modifiedTime: folder.modifiedTime)
    }

    /// Uploads the courtesy read-me file into a library folder. A library works without it, so failures are ignored.
    public static func writeReadMe(_ client: DriveClient, folderId: String, staging: URL) async {
        let note = staging.appendingPathComponent("readme-\(UUID().uuidString).txt")
        if (try? Data(DriveFormat.readMeText.utf8).write(to: note)) != nil {
            defer { try? FileManager.default.removeItem(at: note) }
            _ = try? await client.upload(file: note, size: Int64(DriveFormat.readMeText.utf8.count), name: DriveFormat.readMeName,
                                         description: nil, parent: folderId, appProperties: [DriveFormat.Tag.kind: DriveFormat.Tag.readMe],
                                         sessions: nil, sessionKey: nil) { _ in }
        }
    }

    /// Writes `library.cg` and its `appProperties` copy to a freshly created folder in parallel, skipping the
    /// `ensureFolderUsable()` and `readHeader()` round-trips needed only when targeting an existing folder.
    public func writeInitialHeader(_ lines: [String], staging: URL) async throws {
        folderCheckedAt = Date()
        let client = self.client
        let folderId = self.folderId
        let tags = DriveFormat.HeaderCopy.tags(lines)
        async let copyWrite: Void = {
            if let tags { try? await client.setAppProperties(folderId, tags) }
        }()
        try await uploadHeaderFile(lines, staging: staging)
        await copyWrite
    }

    /// Writes `library.cg` and its copy in the folder's tags (CLOUD_FORMAT §10.1). Never replaces a header that is
    /// there: library flags never change.
    public func writeHeader(_ lines: [String], staging: URL) async throws {
        try await ensureFolderUsable()
        if try await readHeader() != nil { throw StorageError.refused }
        try await uploadHeaderFile(lines, staging: staging)
        // The copy is the spare: if this fails, `repairHeader` adds it the next time the library is opened.
        if let tags = DriveFormat.HeaderCopy.tags(lines) { try? await client.setAppProperties(folderId, tags) }
    }

    /// Replaces an existing library header (Change Passphrase / New Recovery Key): uploads the new `library.cg` first
    /// so the folder is never left without a header, deletes the old file(s), then updates the `appProperties` copy.
    /// If deleting an old file fails, removes the newly uploaded file so `library.cg` and `appProperties` stay aligned.
    public func replaceHeader(_ lines: [String], staging: URL) async throws {
        try await ensureFolderUsable()
        let tagged = try await client.tagged(DriveFormat.Tag.kind, DriveFormat.Tag.header, in: folderId)
        let existing = tagged.isEmpty ? try await client.files(named: Self.headerName, in: folderId) : tagged
        let oldIds = existing.map(\.id)
        let newId = try await uploadHeaderFile(lines, staging: staging)
        do {
            for id in oldIds { try await client.delete(id) }
        } catch {
            try? await client.delete(newId)
            throw error
        }
        if let tags = DriveFormat.HeaderCopy.tags(lines) { try? await client.setAppProperties(folderId, tags) }
    }

    /// Puts back whichever header copy is missing (§10.1): `library.cg` deleted or trashed in Drive, or a folder made
    /// before the copy existed. `lines` is the header this device unlocked the library with. Never replaces a
    /// `library.cg` that is there, never overwrites an intact `appProperties` spare copy with a corrupted file, and
    /// never writes a header that differs from the one Drive still holds.
    @discardableResult
    public func repairHeader(_ lines: [String], staging: URL) async throws -> HeaderRepair {
        guard !lines.isEmpty else { return [] }
        try await ensureFolderUsable()
        guard let folder = try await client.file(folderId) else { throw StorageError.libraryUnavailable }
        let copy = DriveFormat.HeaderCopy.lines(folder.appProperties)
        var file = try await headerFileLines()
        var done: HeaderRepair = []
        if file.isEmpty {
            // The copy is what other devices read now; a device holding another header keeps out of it. With the
            // same header, the copy's own text goes back (a format 2 header's decoy line differs on every write).
            guard copy.isEmpty || Self.sameHeader(copy, lines) else { return [] }
            file = copy.isEmpty ? lines : copy
            try await uploadHeaderFile(file, staging: staging)
            done.insert(.file)
        }
        let fileResult = LibraryHeader.parseResult(file.joined(separator: "\n"))
        let canWriteCopy: Bool
        if case .found = fileResult {
            canWriteCopy = Self.sameHeader(file, lines)
        } else {
            canWriteCopy = copy.isEmpty && file == lines
        }
        if canWriteCopy, copy != file, let tags = DriveFormat.HeaderCopy.tags(file) {
            try await client.setAppProperties(folderId, tags)
            done.insert(.copy)
        }
        return done
    }

    /// Same library header: the line readers use, not the text (the decoy line is random each time it's written).
    static func sameHeader(_ a: [String], _ b: [String]) -> Bool {
        guard let x = LibraryHeader.parse(a.joined(separator: "\n")), let y = LibraryHeader.parse(b.joined(separator: "\n")) else { return a == b }
        return x.line == y.line
    }

    public struct HeaderRepair: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let file = HeaderRepair(rawValue: 1)
        public static let copy = HeaderRepair(rawValue: 2)
    }

    @discardableResult
    private func uploadHeaderFile(_ lines: [String], staging: URL) async throws -> String {
        let data = DriveFormat.headerData(lines)
        let file = staging.appendingPathComponent("header-\(UUID().uuidString).cg")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var stored = try await client.upload(file: file, size: Int64(data.count), name: Self.headerName, description: nil,
                                             parent: folderId, appProperties: [DriveFormat.Tag.kind: DriveFormat.Tag.header],
                                             sessions: nil, sessionKey: nil) { _ in }
        stored = try await withChecksum(stored, size: Int64(data.count))
        guard DriveFormat.confirms(sentSize: Int64(data.count), sentSha256: IndexCodec.sha256Hex(data),
                                   storedSize: stored.size ?? -1, storedSha256: stored.sha256) else {
            try? await client.delete(stored.id)
            throw StorageError.integrityMismatch
        }
        return stored.id
    }

    /// Throws `libraryUnavailable` when the folder is gone or in Drive's trash: anything uploaded there would be purged
    /// with it, so nothing may count as backed up. Cached for a minute.
    private func ensureFolderUsable() async throws {
        if let at = folderCheckedAt, Date().timeIntervalSince(at) < 60 { return }
        guard try await client.file(folderId) != nil else { throw StorageError.libraryUnavailable }
        folderCheckedAt = Date()
    }

    // MARK: - Contract

    public func readHeader() async throws -> LibraryHeaderRecord? {
        try await readHeader(knownAppProperties: nil)
    }

    public func readHeader(knownAppProperties: [String: String]?) async throws -> LibraryHeaderRecord? {
        let file = try await headerFileLines()
        if !file.isEmpty {
            switch LibraryHeader.parseResult(file.joined(separator: "\n")) {
            case .found, .newer:
                return LibraryHeaderRecord(lines: file)
            case .missing, .damaged:
                let props: [String: String]
                if let knownAppProperties {
                    props = knownAppProperties
                } else {
                    props = try await client.file(folderId)?.appProperties ?? [:]
                }
                let copy = DriveFormat.HeaderCopy.lines(props)
                if !copy.isEmpty {
                    switch LibraryHeader.parseResult(copy.joined(separator: "\n")) {
                    case .found, .newer: return LibraryHeaderRecord(lines: copy)
                    case .missing, .damaged: break
                    }
                }
                return LibraryHeaderRecord(lines: file)
            }
        }
        // `library.cg` wins; the folder's copy is read when the file is gone or damaged (§10.1).
        let props: [String: String]
        if let knownAppProperties {
            props = knownAppProperties
        } else {
            props = try await client.file(folderId)?.appProperties ?? [:]
        }
        let copy = DriveFormat.HeaderCopy.lines(props)
        let lines = DriveFormat.chosenHeader(file: file, copy: copy)
        return lines.isEmpty ? nil : LibraryHeaderRecord(lines: lines)
    }

    /// `library.cg`'s lines; empty when there is no such file (deleted or in Drive's trash).
    private func headerFileLines() async throws -> [String] {
        // Single request matching either the hidden header tag or the legacy filename. Tagged files win over untagged;
        // oldest wins within each group, like the lowest message id.
        let all = try await client.headerFiles(named: Self.headerName, tagKey: DriveFormat.Tag.kind,
                                               tagValue: DriveFormat.Tag.header, in: folderId)
        let tagged = all.filter { $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.header }
        let found = (tagged.isEmpty ? all : tagged)
            .sorted { DriveFormat.OrderKey(created: $0.createdTime ?? .distantPast, fileId: $0.id) < DriveFormat.OrderKey(created: $1.createdTime ?? .distantPast, fileId: $1.id) }
        guard let header = found.first, let size = header.size, size > 0 else { return [] }
        return DriveFormat.headerLines(try await client.read(header.id, range: 0..<size))
    }

    /// The folder's name as it is now in Drive (the user may rename it there).
    public func title() async throws -> String {
        guard let folder = try await client.file(folderId) else { throw StorageError.libraryUnavailable }
        return folder.name
    }

    public func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject {
        let caption = object.meta.caption
        // A writer bug, never a reason to upload a file without its caption (format v2 cap).
        guard DriveFormat.captionFits(caption) else { throw StorageError.refused }
        let sha = try object.sha256?.lowercased() ?? Deduplicator.sha256(of: object.file)
        try await takeSlot()
        defer { releaseSlot() }
        try await ensureFolderUsable()
        // The key names the bytes: a session is only ever resumed with exactly the bytes it started with.
        let key = "\(folderId):\(sha):\(object.size)"
        var file = try await client.upload(file: object.file, size: object.size, name: object.name, description: caption,
                                           parent: folderId, sessions: sessions, sessionKey: key, progress: progress)
        file = try await withChecksum(file, size: object.size)
        guard file.size == object.size, file.sha256 == sha else {
            try? await client.delete(file.id)
            throw StorageError.integrityMismatch
        }
        return stored(file, fallbackCaption: caption)
    }

    public func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        let page = try await client.list(folder: folderId, pageToken: cursor?.value, pageSize: pageSize)
        // Lelvo's own non-object files (header, read-me) and anything that isn't a Lelvo object are skipped (§10.2).
        let objects = page.files.filter { f in
            !f.trashed && f.appProperties[DriveFormat.Tag.kind] == nil && f.name != Self.headerName
        }.map { stored($0, fallbackCaption: "") }
        if cursor == nil, page.nextPageToken == nil, objects.isEmpty, hadItems() {
            // A folder in the trash lists nothing: say so, never "everything was deleted".
            folderCheckedAt = nil
            try await ensureFolderUsable()
            // Google's listing can come back empty by mistake (rclone re-lists).
            throw StorageError.transientServerError
        }
        return ObjectPage(objects: objects, next: page.nextPageToken.map(ListCursor.init))
    }

    /// Objects created after `date`, for a quick look at what's new (the scan before each backup). Never used to decide
    /// that something is gone: only a full `list` may.
    public func listCreated(after date: Date, cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        let page = try await client.list(folder: folderId, pageToken: cursor?.value, pageSize: pageSize, createdAfter: date)
        let objects = page.files.filter { f in
            !f.trashed && f.appProperties[DriveFormat.Tag.kind] == nil && f.name != Self.headerName
        }.map { stored($0, fallbackCaption: "") }
        return ObjectPage(objects: objects, next: page.nextPageToken.map(ListCursor.init))
    }

    /// Maps Lelvo's `1...32` read priority to `URLSessionTask.priority` (`0...1`) so urgent viewer photos and active
    /// video playback preempt background thumbnails and neighbour prefetches on HTTP/2.
    public static func taskPriority(for priority: Int) -> Float {
        switch priority {
        case 28...: return 0.95
        case 18..<28: return 0.70
        case 12..<18: return 0.40
        default: return 0.20
        }
    }

    public func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        try await client.read(try fileId(ref), range: range, priority: Self.taskPriority(for: priority))
    }

    public func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let id = try fileId(ref)
        guard let info = try await client.file(id), let size = info.size else { throw StorageError.notFound }
        let fm = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).part")
        fm.createFile(atPath: staging.path, contents: nil)
        do {
            let out = try FileHandle(forWritingTo: staging)
            defer { try? out.close() }
            // Ranged reads, so a big video comes down in pieces with the same retry rules, and memory stays flat.
            var offset: Int64 = 0
            while offset < size {
                try Task.checkCancellation()
                let end = min(size, offset + Int64(DriveClient.chunkSize))
                let data = try await client.read(id, range: offset..<end)
                try out.write(contentsOf: data)
                offset = end
                progress(offset)
            }
            try out.close()
            try? fm.removeItem(at: url)
            try fm.moveItem(at: staging, to: url)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    public func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef> {
        let mine = refs.filter { $0.provider == .drive && !$0.id.isEmpty }
        if mine.count >= Self.listInsteadFrom {
            return Set(try await describeAll(mine).keys)
        }
        if mine.count <= 1 {
            guard let first = mine.first else { return [] }
            return try await client.file(first.id) != nil ? [first] : []
        }
        // Check small batches concurrently (up to 6 in flight, under Drive's ~10 req/s limit) so 8 Recently Deleted
        // notes confirm in ~0.5 s instead of ~4.0 s sequentially.
        var out = Set<ObjectRef>()
        try await withThrowingTaskGroup(of: ObjectRef?.self) { group in
            var next = 0
            let maxInFlight = 6
            while next < min(maxInFlight, mine.count) {
                let ref = mine[next]
                next += 1
                group.addTask { try await self.client.file(ref.id) != nil ? ref : nil }
            }
            while let found = try await group.next() {
                if let found { out.insert(found) }
                if next < mine.count {
                    let ref = mine[next]
                    next += 1
                    group.addTask { try await self.client.file(ref.id) != nil ? ref : nil }
                }
            }
        }
        return out
    }

    /// From this many refs, one folder listing (1,000 files a call) is cheaper than a call per file (EDGE_CASES F8).
    static let listInsteadFrom = 50

    public func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo] {
        let mine = Set(refs.filter { $0.provider == .drive && !$0.id.isEmpty })
        var out: [ObjectRef: ObjectInfo] = [:]
        guard mine.count >= Self.listInsteadFrom else {
            for ref in mine { if let info = try await describe(ref) { out[ref] = info } }
            return out
        }
        // A file that isn't in the folder counts as gone, even if the user moved it elsewhere in Drive (owner,
        // 2026-11-30: single files moved out are the user's care). That only ever keeps a phone copy.
        let listed = try await client.sizes(in: folderId)
        for ref in mine {
            if let f = listed[ref.id], let size = f.size { out[ref] = ObjectInfo(size: size, sha256: f.sha256) }
        }
        return out
    }

    public func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        guard let f = try await client.file(try fileId(ref)), let size = f.size else { return nil }
        return ObjectInfo(size: size, sha256: f.sha256)
    }

    public func delete(_ refs: [ObjectRef]) async throws {
        for ref in refs where ref.provider == .drive && !ref.id.isEmpty {
            ownDeletes.insert(ref.id)
            try await client.delete(ref.id)
        }
    }

    // MARK: - Changes made outside this device (EDGE_CASES F9)

    /// Files this app deleted: their changes aren't news. Shared by every provider of this app run (a provider is
    /// made per use), so a delete through one is known to the one that reads the changes.
    public static let sharedOwnDeletes = IdSet()
    private let ownDeletes: IdSet

    public final class IdSet: @unchecked Sendable {
        public init() {}
        private let lock = NSLock()
        private var ids = Set<String>()
        func insert(_ id: String) { lock.withLock { _ = ids.insert(id) } }
        /// Removes and returns the ones in `candidates`.
        func take(_ candidates: Set<String>) -> Set<String> { lock.withLock { let hit = ids.intersection(candidates); ids.subtract(hit); return hit } }
    }

    /// Files of this library deleted, trashed or moved out of its folder since `token`, by someone other than this app
    /// run (the Drive website, another device), from Drive's change list: one call when nothing changed, never a
    /// listing of the library. With no `token`, starts following from now. nil when Drive no longer knows the token:
    /// the caller then needs a full scan to catch up.
    public func goneSince(_ token: String?) async throws -> (gone: Set<String>, next: String)? {
        guard let token else { return ([], try await client.startPageToken()) }
        let found: (changes: [DriveClient.Change], next: String)
        do { found = try await client.changes(since: token) } catch StorageError.notFound { return nil } catch StorageError.refused { return nil }
        var gone = Set<String>()
        // Only the last change of a file counts (trashed, then restored, is there).
        var last: [String: DriveClient.Change] = [:]
        for c in found.changes { last[c.fileId] = c }
        for (id, c) in last where c.removed || c.trashed || (!c.parents.isEmpty && !c.parents.contains(folderId)) {
            gone.insert(id)
        }
        gone.subtract(ownDeletes.take(gone))
        return (gone, found.next)
    }

    public func account() async throws -> AccountSummary {
        let about = try await client.about()
        return AccountSummary(displayName: about.displayName, freeBytes: about.freeBytes)
    }

    public func serverTime(timeout: TimeInterval) async -> Date? {
        let client = client
        return await withTaskGroup(of: Date?.self) { group in
            group.addTask { try? await client.serverTime() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Forgets this device's sign-in only. Never revokes the grant: a revoke signs every device out (spike 3.1, Q13).
    public func signOut() async throws { await forgetSignIn() }

    /// To Drive's trash, not a real delete (Q14): a mistake can still be undone from drive.google.com for 30 days.
    /// A folder that is already gone or already in the trash counts as removed.
    public func removeLibrary() async throws {
        guard try await client.file(folderId) != nil else { return }
        do { try await client.setTrashed(folderId, true) } catch StorageError.notFound {}
    }

    // MARK: - Helpers

    /// Drive works the checksum out after the upload: the answer, and the first reads after it, can come without it.
    /// Asks again a few times before the caller calls it wrong, since deleting a good upload means sending it all again
    /// (rclone: SHA-256 missing on some files). A wrong size needs no waiting.
    private func withChecksum(_ file: DriveFile, size: Int64) async throws -> DriveFile {
        var file = file
        for wait in Self.checksumWaits {
            guard file.sha256 == nil, file.size == size else { break }
            if wait > 0 { try await client.sleep(wait) }
            if let again = try await client.file(file.id) { file = again }
        }
        return file
    }

    private func fileId(_ ref: ObjectRef) throws -> String {
        guard ref.provider == .drive, !ref.id.isEmpty else { throw StorageError.notFound }
        return ref.id
    }

    private func stored(_ f: DriveFile, fallbackCaption: String) -> StoredObject {
        StoredObject(ref: ObjectRef(provider: .drive, id: f.id), size: f.size ?? -1, sha256: f.sha256,
                     date: f.createdTime ?? .distantPast, meta: .caption(f.description ?? fallbackCaption))
    }

    private func takeSlot() async throws {
        try Task.checkCancellation()
        if running < Self.parallelUploads { running += 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                } else {
                    waiting.append((id, cont))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let idx = waiting.firstIndex(where: { $0.id == id }) {
            let entry = waiting.remove(at: idx)
            entry.cont.resume(throwing: CancellationError())
        }
    }

    private func releaseSlot() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().cont.resume() }
    }
}
