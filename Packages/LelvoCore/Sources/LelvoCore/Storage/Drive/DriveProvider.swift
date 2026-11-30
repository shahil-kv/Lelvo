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
    public static let parallelUploads = 2
    /// Same part size rule as Telegram's standard limit (CLOUD_FORMAT §5): one part on disk at a time next to the export
    /// stays as small as it is today. Drive itself would take up to 5 TB.
    public static let partLimit = DriveFormat.partLimit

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
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(client: DriveClient, folderId: String, sessions: DriveUploadSessionStore,
                hadItems: @escaping @Sendable () -> Bool, forgetSignIn: @escaping @Sendable () async -> Void) {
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

        public init(folderId: String, libraryId: String, title: String) {
            self.folderId = folderId
            self.libraryId = libraryId
            self.title = title
        }
    }

    /// Every library this app made, oldest first, wherever the user moved them and whatever they are called now.
    public static func libraries(_ client: DriveClient) async throws -> [Library] {
        try await client.tagged(DriveFormat.Tag.kind, DriveFormat.Tag.library).compactMap { f in
            guard let id = DriveFormat.libraryId(appProperties: f.appProperties) else { return nil }
            return Library(folderId: f.id, libraryId: id, title: f.name)
        }
    }

    /// Libraries in Drive's trash: nothing is lost yet, and the user can restore them from there.
    public static func librariesInTrash(_ client: DriveClient) async throws -> [Library] {
        try await client.tagged(DriveFormat.Tag.kind, DriveFormat.Tag.library, inTrash: true).compactMap { f in
            guard let id = DriveFormat.libraryId(appProperties: f.appProperties) else { return nil }
            return Library(folderId: f.id, libraryId: id, title: f.name)
        }
    }

    /// Makes a library folder inside the "Lelvo" folder (made too, the first time) with a read-me. The header is
    /// written next, by `writeHeader`, once the keys exist. Never touches an existing library.
    public static func createLibrary(_ client: DriveClient, title: String, staging: URL) async throws -> Library {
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
        // The read-me is a courtesy: a library works without it, so a failure here never stops setup.
        let note = staging.appendingPathComponent("readme-\(UUID().uuidString).txt")
        if (try? Data(DriveFormat.readMeText.utf8).write(to: note)) != nil {
            defer { try? FileManager.default.removeItem(at: note) }
            _ = try? await client.upload(file: note, size: Int64(DriveFormat.readMeText.utf8.count), name: DriveFormat.readMeName,
                                         description: nil, parent: folder.id, appProperties: [DriveFormat.Tag.kind: DriveFormat.Tag.readMe],
                                         sessions: nil, sessionKey: nil) { _ in }
        }
        return Library(folderId: folder.id, libraryId: libraryId, title: folder.name)
    }

    /// Writes `library.cg` (CLOUD_FORMAT §10.1). Never replaces one that is there: library flags never change.
    public func writeHeader(_ lines: [String], staging: URL) async throws {
        try await ensureFolderUsable()
        if try await readHeader() != nil { throw StorageError.refused }
        let data = DriveFormat.headerData(lines)
        let file = staging.appendingPathComponent("header-\(UUID().uuidString).cg")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var stored = try await client.upload(file: file, size: Int64(data.count), name: Self.headerName, description: nil,
                                             parent: folderId, appProperties: [DriveFormat.Tag.kind: DriveFormat.Tag.header],
                                             sessions: nil, sessionKey: nil) { _ in }
        if stored.sha256 == nil, let again = try await client.file(stored.id) { stored = again }
        guard DriveFormat.confirms(sentSize: Int64(data.count), sentSha256: IndexCodec.sha256Hex(data),
                                   storedSize: stored.size ?? -1, storedSha256: stored.sha256) else {
            try? await client.delete(stored.id)
            throw StorageError.integrityMismatch
        }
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
        // By its tag, then by name (a header written before tags). The oldest wins, like the lowest message id.
        let tagged = try await client.tagged(DriveFormat.Tag.kind, DriveFormat.Tag.header, in: folderId)
        let found = (tagged.isEmpty ? try await client.files(named: Self.headerName, in: folderId) : tagged)
            .sorted { DriveFormat.OrderKey(created: $0.createdTime ?? .distantPast, fileId: $0.id) < DriveFormat.OrderKey(created: $1.createdTime ?? .distantPast, fileId: $1.id) }
        guard let header = found.first,
              let size = header.size, size > 0 else { return nil }
        let data = try await client.read(header.id, range: 0..<size)
        let lines = DriveFormat.headerLines(data)
        return lines.isEmpty ? nil : LibraryHeaderRecord(lines: lines)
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
        await takeSlot()
        defer { releaseSlot() }
        try await ensureFolderUsable()
        // The key names the bytes: a session is only ever resumed with exactly the bytes it started with.
        let key = "\(folderId):\(sha):\(object.size)"
        var file = try await client.upload(file: object.file, size: object.size, name: object.name, description: caption,
                                           parent: folderId, sessions: sessions, sessionKey: key, progress: progress)
        // Drive computes the checksum after the upload; the answer can come without it.
        if file.sha256 == nil, let again = try await client.file(file.id) { file = again }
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

    public func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        try await client.read(try fileId(ref), range: range)
    }

    public func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let id = try fileId(ref)
        guard let info = try await client.file(id), let size = info.size else { throw StorageError.notFound }
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        fm.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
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
    }

    public func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef> {
        var out = Set<ObjectRef>()
        for ref in refs where ref.provider == .drive && !ref.id.isEmpty {
            if try await client.file(ref.id) != nil { out.insert(ref) }
        }
        return out
    }

    public func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        guard let f = try await client.file(try fileId(ref)), let size = f.size else { return nil }
        return ObjectInfo(size: size, sha256: f.sha256)
    }

    public func delete(_ refs: [ObjectRef]) async throws {
        for ref in refs where ref.provider == .drive && !ref.id.isEmpty {
            try await client.delete(ref.id)
        }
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

    // MARK: - Helpers

    private func fileId(_ ref: ObjectRef) throws -> String {
        guard ref.provider == .drive, !ref.id.isEmpty else { throw StorageError.notFound }
        return ref.id
    }

    private func stored(_ f: DriveFile, fallbackCaption: String) -> StoredObject {
        StoredObject(ref: ObjectRef(provider: .drive, id: f.id), size: f.size ?? -1, sha256: f.sha256,
                     date: f.createdTime ?? .distantPast, meta: .caption(f.description ?? fallbackCaption))
    }

    private func takeSlot() async {
        if running < Self.parallelUploads { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func releaseSlot() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}
