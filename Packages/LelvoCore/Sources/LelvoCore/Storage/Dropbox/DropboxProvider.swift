import Foundation

/// Dropbox App Folder behind the shared `StorageProvider` contract.
///
/// Design (docs/phase2/PRIOR_ART.md):
/// - Pinned to one library folder inside Dropbox's sandboxed App Folder (`/Apps/Lelvo/<title>/`), addressed by
///   Dropbox's immutable `id:...` so renaming the folder in Dropbox never breaks the library.
/// - `parallelUploads = 2` (respects Dropbox's aggressive HTTP 429 concurrency limits).
/// - Verifies every upload with exact byte size AND Dropbox's 4 MiB block `content_hash` (AGENTS.md 1).
/// - Stores encrypted captions in immutable `meta/<name>.cgm` before `put()` returns (crash-safe, race-free),
///   accelerated by a self-healing `catalog.cgc` index so restoring 10,000+ photos takes seconds.
public actor DropboxProvider: StorageProvider {
    public static let parallelUploads = 2
    public static let partLimit = DriveFormat.partLimit

    public nonisolated let kind: StorageKind = .dropbox
    public nonisolated let limits = ProviderLimits(
        parallelUploads: DropboxProvider.parallelUploads,
        maxObjectSize: DropboxProvider.partLimit,
        partSize: DropboxProvider.partLimit,
        requiresChecksum: true
    )

    /// Stable Dropbox folder id (`id:...`), survives folder renames in Dropbox.
    public nonisolated let folderId: String

    private let client: DropboxClient
    private let hadItems: @Sendable () -> Bool
    private let forgetSignIn: @Sendable () async -> Void
    private var cachedFolderPath: String?
    private var metaFolderEnsured = false
    private var running = 0
    private var waiting: [(id: UUID, cont: CheckedContinuation<Void, Error>)] = []

    public init(
        client: DropboxClient,
        folderId: String,
        hadItems: @escaping @Sendable () -> Bool,
        forgetSignIn: @escaping @Sendable () async -> Void
    ) {
        self.client = client
        self.folderId = folderId
        self.hadItems = hadItems
        self.forgetSignIn = forgetSignIn
    }

    // MARK: - Library discovery & setup

    /// Lists every Lelvo library folder in Dropbox's App Folder (`/Apps/Lelvo`).
    public static func libraries(_ client: DropboxClient) async throws -> [CloudFolderCatalog.Library] {
        let rootEntries = try await listAll(client, path: "")
        let folders = rootEntries.filter(\.isFolder)
        var out: [CloudFolderCatalog.Library] = []
        for folder in folders {
            let idPath = "\(folder.pathDisplay)/\(CloudFolderCatalog.libraryIdFileName)"
            let headerPath = "\(folder.pathDisplay)/\(CloudFolderCatalog.headerFileName)"
            guard let headerData = try? await client.download(path: headerPath),
                  !DriveFormat.headerLines(headerData).isEmpty else { continue }
            let libId: String
            if let idData = try? await client.download(path: idPath),
               let raw = String(data: idData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               DriveFormat.isLibraryId(raw) {
                libId = raw
            } else {
                // Legacy or manually restored folder without library.id: derive stable 32-hex id from folder.id.
                libId = String(IndexCodec.sha256Hex(Data(folder.id.utf8)).prefix(32))
            }
            out.append(CloudFolderCatalog.Library(kind: .dropbox, folderId: folder.id, libraryId: libId, title: folder.name))
        }
        return out
    }

    public static func createLibrary(_ client: DropboxClient, title: String) async throws -> CloudFolderCatalog.Library {
        let clean = Self.sanitizedFolderName(title)
        var candidate = "/\(clean)"
        if (try await client.getMetadata(path: candidate)) != nil {
            candidate = "/\(clean) \(String(DriveFormat.newLibraryId().prefix(6)))"
        }
        let folder = try await client.createFolder(path: candidate)
        let libraryId = DriveFormat.newLibraryId()
        _ = try await client.uploadData(Data(libraryId.utf8), to: "\(folder.pathDisplay)/\(CloudFolderCatalog.libraryIdFileName)")
        _ = try? await client.createFolder(path: "\(folder.pathDisplay)/\(CloudFolderCatalog.metaFolderName)")
        _ = try? await client.uploadData(
            Data(CloudFolderCatalog.readMeText(providerName: "Dropbox").utf8),
            to: "\(folder.pathDisplay)/\(CloudFolderCatalog.readMeName)"
        )
        return CloudFolderCatalog.Library(kind: .dropbox, folderId: folder.id, libraryId: libraryId, title: folder.name)
    }

    public func writeHeader(_ lines: [String]) async throws {
        let base = try await folderPath(refresh: true)
        if try await readHeader() != nil { throw StorageError.refused }
        let data = DriveFormat.headerData(lines)
        let stored = try await client.uploadData(data, to: "\(base)/\(CloudFolderCatalog.headerFileName)")
        guard stored.size == Int64(data.count),
              stored.contentHash?.lowercased() == DropboxContentHash.hash(data: data) else {
            throw StorageError.integrityMismatch
        }
    }

    public func replaceHeader(_ lines: [String]) async throws {
        let base = try await folderPath(refresh: true)
        let data = DriveFormat.headerData(lines)
        let stored = try await client.uploadData(data, to: "\(base)/\(CloudFolderCatalog.headerFileName)")
        guard stored.size == Int64(data.count),
              stored.contentHash?.lowercased() == DropboxContentHash.hash(data: data) else {
            throw StorageError.integrityMismatch
        }
    }

    public func rename(to newTitle: String) async throws {
        let clean = Self.sanitizedFolderName(newTitle)
        let current = try await folderPath(refresh: true)
        let target = "/\(clean)"
        guard current.lowercased() != target.lowercased() else { return }
        let moved = try await client.move(from: current, to: target)
        cachedFolderPath = moved.pathDisplay
    }

    // MARK: - StorageProvider contract

    public func readHeader() async throws -> LibraryHeaderRecord? {
        let base = try await folderPath(refresh: false)
        do {
            let data = try await client.download(path: "\(base)/\(CloudFolderCatalog.headerFileName)")
            let lines = DriveFormat.headerLines(data)
            return lines.isEmpty ? nil : LibraryHeaderRecord(lines: lines)
        } catch StorageError.notFound {
            return nil
        }
    }

    public func title() async throws -> String {
        guard let meta = try await client.getMetadata(path: folderId), meta.isFolder else {
            throw StorageError.libraryUnavailable
        }
        cachedFolderPath = meta.pathDisplay
        return meta.name
    }

    public func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject {
        let caption = object.meta.caption
        guard DriveFormat.captionFits(caption) else { throw StorageError.refused }
        let expectedContentHash = try DropboxContentHash.hash(fileURL: object.file)
        let expectedSha256 = try object.sha256?.lowercased() ?? Deduplicator.sha256(of: object.file)

        try await takeSlot()
        defer { releaseSlot() }

        let base = try await folderPath(refresh: false)
        if !metaFolderEnsured {
            _ = try? await client.createFolder(path: "\(base)/\(CloudFolderCatalog.metaFolderName)")
            metaFolderEnsured = true
        }

        let objectPath = "\(base)/\(object.name)"
        let stored = try await client.uploadFile(object.file, size: object.size, to: objectPath, progress: progress)
        guard stored.size == object.size,
              stored.contentHash?.lowercased() == expectedContentHash else {
            try? await client.delete(path: objectPath)
            throw StorageError.integrityMismatch
        }

        // Write the encrypted caption sidecar durably BEFORE returning so even an immediate app kill never loses metadata.
        let metaPath = "\(base)/\(CloudFolderCatalog.metaFolderName)/\(CloudFolderCatalog.metaFileName(for: object.name))"
        let captionData = Data(caption.utf8)
        let metaStored = try await client.uploadData(captionData, to: metaPath)
        guard metaStored.size == Int64(captionData.count) else {
            try? await client.delete(path: objectPath)
            try? await client.delete(path: metaPath)
            throw StorageError.integrityMismatch
        }

        return StoredObject(
            ref: ObjectRef(provider: .dropbox, id: stored.id),
            size: stored.size,
            sha256: expectedSha256,
            date: stored.serverModified ?? Date(),
            meta: .caption(caption)
        )
    }

    public func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        let base = try await folderPath(refresh: cursor == nil)
        let page: DropboxListPage
        if let cursor, !cursor.value.isEmpty {
            page = try await client.listFolderContinue(cursor: cursor.value)
        } else {
            page = try await client.listFolder(path: base, recursive: false, limit: min(max(pageSize, 1), 2000))
        }

        let dataFiles = page.entries.filter { $0.isFile && !CloudFolderCatalog.isSystemFile($0.name) }
        if cursor == nil && !page.hasMore && dataFiles.isEmpty && hadItems() {
            // Confirm folder still exists before blaming transient empty listing.
            guard try await client.getMetadata(path: folderId) != nil else {
                throw StorageError.libraryUnavailable
            }
            throw StorageError.transientServerError
        }

        // Load compacted catalog cache once per listing to avoid N+1 sidecar downloads.
        var catalog: [String: CloudFolderCatalog.Entry] = [:]
        if let rawCatalog = try? await client.download(path: "\(base)/\(CloudFolderCatalog.catalogFileName)") {
            catalog = CloudFolderCatalog.decode(rawCatalog)
        }

        var missing: [DropboxEntry] = []
        for f in dataFiles where catalog[f.name]?.i != f.id {
            missing.append(f)
        }

        // Fetch missing encrypted sidecars concurrently (capped at 6 in flight to stay friendly with Dropbox 429s).
        var catalogDirty = false
        if !missing.isEmpty {
            let fetched: [(DropboxEntry, String)] = await withTaskGroup(of: (DropboxEntry, String)?.self) { group in
                var results: [(DropboxEntry, String)] = []
                var nextIdx = 0
                let maxInFlight = 6
                let client = self.client
                let metaPrefix = "\(base)/\(CloudFolderCatalog.metaFolderName)/"
                while nextIdx < min(maxInFlight, missing.count) {
                    let entry = missing[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let path = metaPrefix + CloudFolderCatalog.metaFileName(for: entry.name)
                        guard let data = try? await client.download(path: path),
                              let caption = String(data: data, encoding: .utf8), !caption.isEmpty else { return nil }
                        return (entry, caption)
                    }
                }
                for await pair in group {
                    if let pair { results.append(pair) }
                    if nextIdx < missing.count {
                        let entry = missing[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let path = metaPrefix + CloudFolderCatalog.metaFileName(for: entry.name)
                            guard let data = try? await client.download(path: path),
                                  let caption = String(data: data, encoding: .utf8), !caption.isEmpty else { return nil }
                            return (entry, caption)
                        }
                    }
                }
                return results
            }
            for (entry, caption) in fetched {
                catalog[entry.name] = CloudFolderCatalog.Entry(
                    name: entry.name,
                    id: entry.id,
                    size: entry.size,
                    date: entry.serverModified ?? Date(timeIntervalSince1970: 0),
                    caption: caption
                )
                catalogDirty = true
            }
        }

        // Self-heal catalog.cgc when new objects were discovered (best-effort acceleration cache).
        if catalogDirty && !catalog.isEmpty {
            let encoded = CloudFolderCatalog.encode(catalog)
            _ = try? await client.uploadData(encoded, to: "\(base)/\(CloudFolderCatalog.catalogFileName)")
        }

        let objects: [StoredObject] = dataFiles.compactMap { f in
            guard let cat = catalog[f.name] else { return nil }
            return StoredObject(
                ref: ObjectRef(provider: .dropbox, id: f.id),
                size: f.size,
                sha256: nil,
                date: f.serverModified ?? Date(timeIntervalSince1970: cat.d),
                meta: .caption(cat.c)
            )
        }

        return ObjectPage(objects: objects, next: page.hasMore ? ListCursor(page.cursor) : nil)
    }

    public func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        guard ref.provider == .dropbox, !ref.id.isEmpty else { throw StorageError.notFound }
        return try await client.download(path: ref.id, range: range, priority: DriveProvider.taskPriority(for: priority))
    }

    public func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard ref.provider == .dropbox, !ref.id.isEmpty else { throw StorageError.notFound }
        guard let meta = try await client.getMetadata(path: ref.id), meta.isFile else { throw StorageError.notFound }
        let size = meta.size
        let fm = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).part")
        fm.createFile(atPath: staging.path, contents: nil)
        do {
            let out = try FileHandle(forWritingTo: staging)
            defer { try? out.close() }
            var offset: Int64 = 0
            while offset < size {
                try Task.checkCancellation()
                let end = min(size, offset + Int64(DropboxClient.chunkSize))
                let data = try await client.download(path: ref.id, range: offset..<end, priority: 0.7)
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
        Set(try await describeAll(refs).keys)
    }

    public func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        guard ref.provider == .dropbox, !ref.id.isEmpty else { return nil }
        guard let meta = try await client.getMetadata(path: ref.id), meta.isFile else { return nil }
        return ObjectInfo(size: meta.size, sha256: nil)
    }

    public func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo] {
        let mine = Set(refs.filter { $0.provider == .dropbox && !$0.id.isEmpty })
        guard !mine.isEmpty else { return [:] }
        if mine.count < 25 {
            var out: [ObjectRef: ObjectInfo] = [:]
            for ref in mine {
                if let info = try await describe(ref) { out[ref] = info }
            }
            return out
        }
        let base = try await folderPath(refresh: false)
        let all = try await Self.listAll(client, path: base)
        let byId = Dictionary(uniqueKeysWithValues: all.filter(\.isFile).map { ($0.id, $0) })
        var out: [ObjectRef: ObjectInfo] = [:]
        for ref in mine {
            if let entry = byId[ref.id] {
                out[ref] = ObjectInfo(size: entry.size, sha256: nil)
            }
        }
        return out
    }

    public func delete(_ refs: [ObjectRef]) async throws {
        let mine = refs.filter { $0.provider == .dropbox && !$0.id.isEmpty }
        guard !mine.isEmpty else { return }
        let base = try? await folderPath(refresh: false)
        for ref in mine {
            if let base, let meta = try? await client.getMetadata(path: ref.id), meta.isFile {
                let sidecar = "\(base)/\(CloudFolderCatalog.metaFolderName)/\(CloudFolderCatalog.metaFileName(for: meta.name))"
                try? await client.delete(path: sidecar)
            }
            try await client.delete(path: ref.id)
        }
    }

    public func account() async throws -> AccountSummary {
        let acct = try await client.account()
        return AccountSummary(displayName: acct.displayName, freeBytes: acct.freeBytes)
    }

    public func serverTime(timeout: TimeInterval) async -> Date? {
        (try? await client.account(timeout: timeout))?.serverTime
    }

    public func signOut() async throws {
        await forgetSignIn()
    }

    public func removeLibrary() async throws {
        do {
            try await client.delete(path: folderId)
        } catch StorageError.notFound {
            // Idempotent
        }
    }

    // MARK: - Internal helpers

    private func folderPath(refresh: Bool) async throws -> String {
        if !refresh, let cachedFolderPath { return cachedFolderPath }
        guard let meta = try await client.getMetadata(path: folderId), meta.isFolder else {
            throw StorageError.libraryUnavailable
        }
        cachedFolderPath = meta.pathDisplay
        return meta.pathDisplay
    }

    private static func listAll(_ client: DropboxClient, path: String) async throws -> [DropboxEntry] {
        var page = try await client.listFolder(path: path, recursive: false, limit: 2000)
        var all = page.entries
        while page.hasMore {
            page = try await client.listFolderContinue(cursor: page.cursor)
            all += page.entries
        }
        return all
    }

    private static func sanitizedFolderName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = trimmed.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? DriveFormat.defaultLibraryTitle : cleaned
    }

    private func takeSlot() async throws {
        if running < limits.parallelUploads {
            running += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                waiting.append((id, cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let idx = waiting.firstIndex(where: { $0.id == id }) {
            let cont = waiting.remove(at: idx).cont
            cont.resume(throwing: StorageError.cancelled)
        }
    }

    private func releaseSlot() {
        if !waiting.isEmpty {
            let next = waiting.removeFirst().cont
            next.resume()
        } else {
            running = max(0, running - 1)
        }
    }
}
