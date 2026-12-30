import Foundation

/// Microsoft OneDrive Personal AppFolder (`/Apps/Lelvo`) behind the shared `StorageProvider` contract.
///
/// Design (docs/phase2/PRIOR_ART.md):
/// - Pinned to one library folder inside `/me/drive/special/approot`, addressed by Graph's immutable DriveItem `id`
///   so renaming the folder in OneDrive never breaks the library.
/// - `parallelUploads = 3` (well inside Microsoft Graph throttling limits).
/// - Verifies every upload with exact byte size AND Microsoft's `QuickXorHash` (or `sha256Hash` if returned).
/// - Stores encrypted captions in immutable `meta/<name>.cgm` before `put()` returns, accelerated by `catalog.cgc`.
public actor OneDriveProvider: StorageProvider {
    public static let parallelUploads = 3
    public static let partLimit = DriveFormat.partLimit

    public nonisolated let kind: StorageKind = .onedrive
    public nonisolated let limits = ProviderLimits(
        parallelUploads: OneDriveProvider.parallelUploads,
        maxObjectSize: OneDriveProvider.partLimit,
        partSize: OneDriveProvider.partLimit,
        requiresChecksum: true
    )

    /// Stable Microsoft Graph DriveItem id for this library folder.
    public nonisolated let folderId: String

    private let client: OneDriveClient
    private let hadItems: @Sendable () -> Bool
    private let forgetSignIn: @Sendable () async -> Void
    private var cachedMetaFolderId: String?
    private var running = 0
    private var waiting: [(id: UUID, cont: CheckedContinuation<Void, Error>)] = []

    public init(
        client: OneDriveClient,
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

    public static func libraries(_ client: OneDriveClient) async throws -> [CloudFolderCatalog.Library] {
        let root = try await client.appRoot()
        let rootChildren = try await listAll(client, folderId: root.id)
        let folders = rootChildren.filter(\.isFolder)
        var out: [CloudFolderCatalog.Library] = []
        for folder in folders {
            guard let headerData = try? await client.downloadChild(named: CloudFolderCatalog.headerFileName, in: folder.id),
                  !DriveFormat.headerLines(headerData).isEmpty else { continue }
            let libId: String
            if let idData = try? await client.downloadChild(named: CloudFolderCatalog.libraryIdFileName, in: folder.id),
               let raw = String(data: idData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               DriveFormat.isLibraryId(raw) {
                libId = raw
            } else {
                libId = String(IndexCodec.sha256Hex(Data(folder.id.utf8)).prefix(32))
            }
            out.append(CloudFolderCatalog.Library(kind: .onedrive, folderId: folder.id, libraryId: libId, title: folder.name))
        }
        return out
    }

    public static func createLibrary(_ client: OneDriveClient, title: String) async throws -> CloudFolderCatalog.Library {
        let root = try await client.appRoot()
        let clean = Self.sanitizedFolderName(title)
        var candidate = clean
        if (try await client.child(named: candidate, in: root.id)) != nil {
            candidate = "\(clean) \(String(DriveFormat.newLibraryId().prefix(6)))"
        }
        let folder = try await client.createFolder(named: candidate, in: root.id)
        let libraryId = DriveFormat.newLibraryId()
        _ = try await client.uploadData(Data(libraryId.utf8), named: CloudFolderCatalog.libraryIdFileName, in: folder.id)
        _ = try? await client.createFolder(named: CloudFolderCatalog.metaFolderName, in: folder.id)
        _ = try? await client.uploadData(
            Data(CloudFolderCatalog.readMeText(providerName: "Microsoft").utf8),
            named: CloudFolderCatalog.readMeName,
            in: folder.id
        )
        return CloudFolderCatalog.Library(kind: .onedrive, folderId: folder.id, libraryId: libraryId, title: folder.name)
    }

    public func writeHeader(_ lines: [String]) async throws {
        if try await readHeader() != nil { throw StorageError.refused }
        try await uploadVerifiedHeader(lines)
    }

    public func replaceHeader(_ lines: [String]) async throws {
        try await uploadVerifiedHeader(lines)
    }

    public func rename(to newTitle: String) async throws {
        let clean = Self.sanitizedFolderName(newTitle)
        _ = try await client.rename(itemId: folderId, to: clean)
    }

    private func uploadVerifiedHeader(_ lines: [String]) async throws {
        let data = DriveFormat.headerData(lines)
        let expectedXor = QuickXorHash.hash(data: data)
        let expectedSha = IndexCodec.sha256Hex(data)
        let stored = try await client.uploadData(data, named: CloudFolderCatalog.headerFileName, in: folderId)
        guard Self.matchesIntegrity(stored, expectedSize: Int64(data.count), expectedXor: expectedXor, expectedSha256: expectedSha) else {
            throw StorageError.integrityMismatch
        }
    }

    // MARK: - StorageProvider contract

    public func readHeader() async throws -> LibraryHeaderRecord? {
        guard let data = try await client.downloadChild(named: CloudFolderCatalog.headerFileName, in: folderId) else {
            return nil
        }
        let lines = DriveFormat.headerLines(data)
        return lines.isEmpty ? nil : LibraryHeaderRecord(lines: lines)
    }

    public func title() async throws -> String {
        guard let folder = try await client.item(id: folderId), folder.isFolder else {
            throw StorageError.libraryUnavailable
        }
        return folder.name
    }

    public func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject {
        let caption = object.meta.caption
        guard DriveFormat.captionFits(caption) else { throw StorageError.refused }
        let expectedXor = try QuickXorHash.hash(fileURL: object.file)
        let expectedSha256 = try object.sha256?.lowercased() ?? Deduplicator.sha256(of: object.file)

        try await takeSlot()
        defer { releaseSlot() }

        let metaId = try await metaFolderId()
        let stored = try await client.uploadFile(object.file, size: object.size, named: object.name, in: folderId, progress: progress)
        guard Self.matchesIntegrity(stored, expectedSize: object.size, expectedXor: expectedXor, expectedSha256: expectedSha256) else {
            try? await client.delete(itemId: stored.id)
            throw StorageError.integrityMismatch
        }

        // Write durable encrypted caption sidecar BEFORE returning.
        let captionData = Data(caption.utf8)
        let metaName = CloudFolderCatalog.metaFileName(for: object.name)
        let metaStored = try await client.uploadData(captionData, named: metaName, in: metaId)
        guard metaStored.size == Int64(captionData.count) else {
            try? await client.delete(itemId: stored.id)
            try? await client.delete(itemId: metaStored.id)
            throw StorageError.integrityMismatch
        }

        return StoredObject(
            ref: ObjectRef(provider: .onedrive, id: stored.id),
            size: stored.size,
            sha256: expectedSha256,
            date: stored.createdTime ?? Date(),
            meta: .caption(caption)
        )
    }

    public func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        let page = try await client.listChildren(folderId: folderId, nextLink: cursor?.value, pageSize: pageSize)
        let dataFiles = page.items.filter { !$0.isFolder && !CloudFolderCatalog.isSystemFile($0.name) }

        if cursor == nil && page.nextLink == nil && dataFiles.isEmpty && hadItems() {
            guard try await client.item(id: folderId) != nil else {
                throw StorageError.libraryUnavailable
            }
            throw StorageError.transientServerError
        }

        var catalog: [String: CloudFolderCatalog.Entry] = [:]
        if let rawCatalog = try? await client.downloadChild(named: CloudFolderCatalog.catalogFileName, in: folderId) {
            catalog = CloudFolderCatalog.decode(rawCatalog)
        }

        let missing = dataFiles.filter { catalog[$0.name]?.i != $0.id }
        var catalogDirty = false
        if !missing.isEmpty, let metaId = try? await metaFolderId() {
            let fetched: [(OneDriveItem, String)] = await withTaskGroup(of: (OneDriveItem, String)?.self) { group in
                var results: [(OneDriveItem, String)] = []
                var nextIdx = 0
                let maxInFlight = 6
                let client = self.client
                while nextIdx < min(maxInFlight, missing.count) {
                    let entry = missing[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let metaName = CloudFolderCatalog.metaFileName(for: entry.name)
                        guard let data = try? await client.downloadChild(named: metaName, in: metaId),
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
                            let metaName = CloudFolderCatalog.metaFileName(for: entry.name)
                            guard let data = try? await client.downloadChild(named: metaName, in: metaId),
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
                    date: entry.createdTime ?? Date(timeIntervalSince1970: 0),
                    caption: caption
                )
                catalogDirty = true
            }
        }

        if catalogDirty && !catalog.isEmpty {
            let encoded = CloudFolderCatalog.encode(catalog)
            _ = try? await client.uploadData(encoded, named: CloudFolderCatalog.catalogFileName, in: folderId)
        }

        let objects: [StoredObject] = dataFiles.compactMap { f in
            guard let cat = catalog[f.name] else { return nil }
            return StoredObject(
                ref: ObjectRef(provider: .onedrive, id: f.id),
                size: f.size,
                sha256: f.sha256Hash?.lowercased(),
                date: f.createdTime ?? Date(timeIntervalSince1970: cat.d),
                meta: .caption(cat.c)
            )
        }

        return ObjectPage(objects: objects, next: page.nextLink.map(ListCursor.init))
    }

    public func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        guard ref.provider == .onedrive, !ref.id.isEmpty else { throw StorageError.notFound }
        return try await client.download(itemId: ref.id, range: range, priority: DriveProvider.taskPriority(for: priority))
    }

    public func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard ref.provider == .onedrive, !ref.id.isEmpty else { throw StorageError.notFound }
        guard let meta = try await client.item(id: ref.id), !meta.isFolder else { throw StorageError.notFound }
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
                let end = min(size, offset + Int64(OneDriveClient.chunkSize))
                let data = try await client.download(itemId: ref.id, range: offset..<end, priority: 0.7)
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
        guard ref.provider == .onedrive, !ref.id.isEmpty else { return nil }
        guard let meta = try await client.item(id: ref.id), !meta.isFolder else { return nil }
        return ObjectInfo(size: meta.size, sha256: meta.sha256Hash?.lowercased())
    }

    public func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo] {
        let mine = Set(refs.filter { $0.provider == .onedrive && !$0.id.isEmpty })
        guard !mine.isEmpty else { return [:] }
        if mine.count < 25 {
            var out: [ObjectRef: ObjectInfo] = [:]
            for ref in mine {
                if let info = try await describe(ref) { out[ref] = info }
            }
            return out
        }
        let all = try await Self.listAll(client, folderId: folderId)
        let byId = Dictionary(uniqueKeysWithValues: all.filter { !$0.isFolder }.map { ($0.id, $0) })
        var out: [ObjectRef: ObjectInfo] = [:]
        for ref in mine {
            if let item = byId[ref.id] {
                out[ref] = ObjectInfo(size: item.size, sha256: item.sha256Hash?.lowercased())
            }
        }
        return out
    }

    public func delete(_ refs: [ObjectRef]) async throws {
        let mine = refs.filter { $0.provider == .onedrive && !$0.id.isEmpty }
        guard !mine.isEmpty else { return }
        let metaId = try? await metaFolderId()
        for ref in mine {
            if let metaId, let meta = try? await client.item(id: ref.id), !meta.isFolder {
                let sidecarName = CloudFolderCatalog.metaFileName(for: meta.name)
                if let sidecar = try? await client.child(named: sidecarName, in: metaId) {
                    try? await client.delete(itemId: sidecar.id)
                }
            }
            try await client.delete(itemId: ref.id)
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
        try await client.delete(itemId: folderId)
    }

    // MARK: - Internal helpers

    private func metaFolderId() async throws -> String {
        if let cachedMetaFolderId { return cachedMetaFolderId }
        if let existing = try await client.child(named: CloudFolderCatalog.metaFolderName, in: folderId), existing.isFolder {
            cachedMetaFolderId = existing.id
            return existing.id
        }
        let created = try await client.createFolder(named: CloudFolderCatalog.metaFolderName, in: folderId)
        cachedMetaFolderId = created.id
        return created.id
    }

    private static func matchesIntegrity(
        _ item: OneDriveItem,
        expectedSize: Int64,
        expectedXor: String,
        expectedSha256: String
    ) -> Bool {
        guard item.size == expectedSize else { return false }
        if let xor = item.quickXorHash, !xor.isEmpty {
            return xor == expectedXor
        }
        if let sha = item.sha256Hash, !sha.isEmpty {
            return sha.lowercased() == expectedSha256.lowercased()
        }
        // Personal OneDrive always returns quickXorHash; fail closed if neither hash is returned (AGENTS.md 1).
        return false
    }

    private static func listAll(_ client: OneDriveClient, folderId: String) async throws -> [OneDriveItem] {
        var page = try await client.listChildren(folderId: folderId, nextLink: nil, pageSize: 200)
        var all = page.items
        while let next = page.nextLink {
            page = try await client.listChildren(folderId: folderId, nextLink: next, pageSize: 200)
            all += page.items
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
