import Foundation
import TDLibKit
import LelvoCore

/// Telegram behind the storage contract (docs/phase2/phase-2-storage-abstraction.md, task 2.4). A thin wrapper: every
/// call goes to the same `TDService` / `LibraryService` code the app already runs (stall watchdog, "load before delete").
/// `put` takes one of the engine's two upload slots (shared with the backup's lanes, 1.5 s apart, held during a
/// FLOOD_WAIT) unless its task already holds one. An object is one document message; its ref id is the message id.
actor TelegramProvider: StorageProvider {
    nonisolated let kind: StorageKind = .telegram
    /// Two uploads at most (AGENTS.md 3). Parts follow the account's per-file limit (CLOUD_FORMAT §5).
    nonisolated let limits: ProviderLimits
    /// The channel this provider acts on, fixed for its life: message ids only mean something in their own channel.
    nonisolated let chatId: Int64
    /// When `true` (default, primary library), every call verifies `library.chatId == chatId` so a stale provider
    /// refuses to act after a library switch. When `false`, this provider targets a secondary Multi-Copy channel
    /// while the user's primary library is on another provider (e.g. Google Drive).
    nonisolated let pinToCurrentLibrary: Bool

    private let td: TDService
    private let library: LibraryService
    private let pacer: TelegramUploadPacer
    /// TDLib file ids by message id, so ranged reads don't fetch the message every time.
    private var fileIds: [Int64: Int] = [:]

    init(td: TDService, library: LibraryService, chatId: Int64, pacer: TelegramUploadPacer,
         uploadLimit: Int64 = PartLayout.standardLimit, pinToCurrentLibrary: Bool = true) {
        self.td = td
        self.library = library
        self.chatId = chatId
        self.pacer = pacer
        self.pinToCurrentLibrary = pinToCurrentLibrary
        limits = ProviderLimits(parallelUploads: TelegramUploadPacer.parallelUploads, maxObjectSize: uploadLimit, partSize: uploadLimit)
    }

    // MARK: - Errors

    /// Canonical error for anything the Telegram layer throws. Unknown errors count as passing ones: when in doubt,
    /// retry and keep data rather than call a photo gone.
    static func storageError(_ error: Swift.Error) -> StorageError {
        if let e = error as? StorageError { return e }
        if error is CancellationError { return .cancelled }
        guard let td = error.asTD as? TDServiceError else { return .transientServerError }
        // The run-stopping ones first, so the engine still stops the whole run on them (I9).
        switch BackupEngine.runStopCause(for: td) {
        case .sessionEnded?: return .authRevoked
        case .channelUnavailable?: return .libraryUnavailable
        default: break
        }
        switch td {
        case .sizeMismatch: return .integrityMismatch
        case .cancelled: return .cancelled
        case .notReady: return .networkUnavailable
        case .missingCredentials: return .authExpired
        default: return StorageError(telegram: td.kind)
        }
    }

    private func mapped<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch {
            // This device's disk being full isn't a storage error: passed on as it is, it still stops the run (I20).
            if BackupEngine.runStopCause(for: error) == .deviceStorageFull { throw error }
            throw Self.storageError(error)
        }
    }

    /// The pinned channel. Primary providers refuse to act after a library switch; secondary Multi-Copy providers
    /// act on their dedicated copy channel while another provider is primary.
    private func chat() throws -> Int64 {
        if pinToCurrentLibrary {
            // Not `notFound`: that means "this object is gone", and no library must never read as a deleted photo.
            guard library.chatId == chatId else { throw StorageError.noLibrary }
        }
        return chatId
    }

    private func messageId(_ ref: ObjectRef) throws -> Int64 {
        guard ref.provider == .telegram, let id = Int64(ref.id) else { throw StorageError.notFound }
        return id
    }

    private func ref(_ messageId: Int64) -> ObjectRef { ObjectRef(provider: .telegram, id: String(messageId)) }

    // MARK: - Library

    func readHeader() async throws -> LibraryHeaderRecord? {
        let chatId = try chat()
        return try await mapped { try await library.readHeaderChecked(chatId: chatId).map { LibraryHeaderRecord(lines: [$0.line]) } }
    }

    func title() async throws -> String {
        if pinToCurrentLibrary {
            return await library.title()
        }
        let chatId = try chat()
        return try await mapped {
            try await td.waitUntilReady(timeout: 15)
            await td.ensureChat(chatId)
            let chat = try await td.api().getChat(chatId: chatId)
            return chat.title
        }
    }

    // MARK: - Objects

    func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject {
        let chatId = try chat()
        let slot = try await mapped { try await pacer.takeSlot() }
        defer { pacer.releaseSlot(slot) }
        let thumbnail = object.thumbnail.map { ($0.file, $0.width, $0.height) }
        let message = try await mapped {
            try await td.sendDocument(chatId: chatId, fileURL: object.file, caption: object.meta.caption, thumbnail: thumbnail) { sent, _ in
                progress(sent)
            }
        }
        guard let stored = Self.stored(message), case .messageDocument(let doc) = message.content else {
            // Telegram confirmed something that isn't a document: never count it, and don't leave it in the channel.
            try? await td.deleteMessages(chatId: chatId, ids: [message.id])
            throw StorageError.integrityMismatch
        }
        // TDLib keeps the upload's temporary file as this file's local copy, and the caller deletes that file next, so
        // the first read when playing from the cloud would fail and retry. Forget it now: reads go to Telegram directly.
        await td.deleteLocalCopy(fileId: doc.document.document.id)
        pacer.onSuccess()
        return stored
    }

    func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        let chatId = try chat()
        let from = cursor.flatMap { Int64($0.value) } ?? 0
        // A new listing (a scan) starts the file id cache over, so it never holds more than one pass of the channel.
        if cursor == nil { fileIds.removeAll(keepingCapacity: true) }
        let page = try await mapped {
            let api = try td.api()
            if cursor == nil { await td.ensureChat(chatId) }
            return try await api.searchChatMessages(chatId: chatId, filter: .searchMessagesFilterDocument, fromMessageId: from,
                                                    limit: min(max(pageSize, 1), 100), offset: 0, query: "", senderId: nil,
                                                    topicId: nil)
        }
        for message in page.messages {
            if case .messageDocument(let doc) = message.content { fileIds[message.id] = doc.document.document.id }
        }
        // Only TDLib's 0 means there is nothing older. An empty page with a cursor is not the end: Telegram can return
        // a few in a row, and a scan that took one for the end would think photos were gone.
        let next = page.nextFromMessageId == 0 ? nil : ListCursor(String(page.nextFromMessageId))
        return ObjectPage(objects: page.messages.compactMap(Self.stored), next: next)
    }

    func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        let fileId = try await fileId(for: ref)
        return try await mapped { try await td.read(fileId: fileId, offset: range.lowerBound, count: Int64(range.count), priority: priority) }
    }

    func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let fileId = try await fileId(for: ref)
        let cached = try await mapped { try await td.download(fileId: fileId) { done, _ in progress(done) } }
        try await mapped {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.copyItem(at: cached, to: url)
        }
    }

    func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef> {
        let chatId = try chat()
        let ids = refs.compactMap { try? messageId($0) }
        let there = try await mapped { try await td.existingMessages(chatId: chatId, ids: ids) }
        return Set(there.map(ref))
    }

    func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        let chatId = try chat()
        let id = try messageId(ref)
        // `documentFile` answers nil only for "message gone" (404/400); any other failure throws, so a passing error
        // can never read as a deleted photo.
        guard let (file, _) = try await mapped({ try await td.documentFile(chatId: chatId, messageId: id) }) else { return nil }
        // Still uploading from some device: not stored yet.
        guard file.remote.isUploadingCompleted || !file.remote.id.isEmpty else { return nil }
        fileIds[id] = file.id
        return ObjectInfo(size: Int64(file.size), sha256: nil)
    }

    /// Batched Telegram verification (50 messages per call, respecting FLOOD_WAIT and spacing) so Multi-Copy
    /// integrity audits and Free Up Space checks don't issue thousands of one-by-one `getMessage` calls.
    func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo] {
        let chatId = try chat()
        let unique = Array(Set(refs))
        guard !unique.isEmpty else { return [:] }
        var idToRef: [Int64: ObjectRef] = [:]
        idToRef.reserveCapacity(unique.count)
        for r in unique {
            if let id = try? messageId(r) { idToRef[id] = r }
        }
        let sortedIds = idToRef.keys.sorted()
        guard !sortedIds.isEmpty else { return [:] }

        try await mapped { try await td.waitUntilReady(timeout: 15) }
        await td.ensureChat(chatId)

        var out: [ObjectRef: ObjectInfo] = [:]
        out.reserveCapacity(sortedIds.count)
        let batchSize = CloudTrash.maxMessagesPerDelete

        for start in stride(from: 0, to: sortedIds.count, by: batchSize) {
            if start > 0 { try await Task.sleep(nanoseconds: 200_000_000) }
            let batch = Array(sortedIds[start..<min(start + batchSize, sortedIds.count)])
            do {
                let messages = try await mapped {
                    try await td.api().getMessages(chatId: chatId, messageIds: batch)
                }
                for msg in messages.messages ?? [] {
                    guard case .messageDocument(let doc) = msg.content else { continue }
                    let file = doc.document.document
                    guard file.remote.isUploadingCompleted || !file.remote.id.isEmpty else { continue }
                    fileIds[msg.id] = file.id
                    if let r = idToRef[msg.id] {
                        out[r] = ObjectInfo(size: Int64(file.size), sha256: nil)
                    }
                }
            } catch StorageError.rateLimited(let seconds) {
                try await Task.sleep(nanoseconds: UInt64(max(seconds, 1)) * 1_000_000_000)
                let messages = try await mapped {
                    try await td.api().getMessages(chatId: chatId, messageIds: batch)
                }
                for msg in messages.messages ?? [] {
                    guard case .messageDocument(let doc) = msg.content else { continue }
                    let file = doc.document.document
                    guard file.remote.isUploadingCompleted || !file.remote.id.isEmpty else { continue }
                    fileIds[msg.id] = file.id
                    if let r = idToRef[msg.id] {
                        out[r] = ObjectInfo(size: Int64(file.size), sha256: nil)
                    }
                }
            }
        }
        return out
    }

    func delete(_ refs: [ObjectRef]) async throws {
        let chatId = try chat()
        let ids = refs.compactMap { try? messageId($0) }
        try await mapped { try await td.deleteMessages(chatId: chatId, ids: ids) }
        for id in ids { fileIds[id] = nil }
    }

    // MARK: - Account

    func account() async throws -> AccountSummary {
        AccountSummary(displayName: await td.displayName() ?? "", freeBytes: nil)
    }

    func serverTime(timeout: TimeInterval) async -> Foundation.Date? {
        // Never the device clock: Recently Deleted's 30 days must not end early because a phone's date is wrong.
        await td.telegramTime(timeout: timeout)
    }

    func signOut() async throws { await td.logOut() }

    /// Deletes this library's channel for everyone (Settings › Delete library). Only `chatId`, the channel this
    /// provider is pinned to, ever (AGENTS.md 3); Telegram has no trash, so the confirmation screens say it's final.
    func removeLibrary() async throws {
        do { try await td.deleteChannel(chatId) } catch let e as LibraryDeletionError { throw e } catch { throw Self.storageError(error) }
    }

    // MARK: - Telegram only

    /// TDLib's local file id for an object, for the Telegram-only notes and snapshots the scan downloads at its own
    /// priority. Known without a request for everything `list` returned.
    func tdFileId(_ ref: ObjectRef) async throws -> Int { try await fileId(for: ref) }

    // MARK: - Helpers

    private func fileId(for ref: ObjectRef) async throws -> Int {
        let id = try messageId(ref)
        if let known = fileIds[id] { return known }
        let chatId = try chat()
        guard let (file, _) = try await mapped({ try await td.documentFile(chatId: chatId, messageId: id) }) else {
            throw StorageError.notFound
        }
        fileIds[id] = file.id
        return file.id
    }

    private static func stored(_ message: Message) -> StoredObject? {
        guard case .messageDocument(let doc) = message.content else { return nil }
        let file = doc.document.document
        return StoredObject(ref: ObjectRef(provider: .telegram, id: String(message.id)), size: Int64(file.size),
                            sha256: nil, date: Foundation.Date(timeIntervalSince1970: TimeInterval(message.date)),
                            meta: .caption(doc.caption.text), readHandle: file.remote.id, contentId: file.remote.uniqueId,
                            previewHandle: doc.document.thumbnail.map(\.file.remote.id).flatMap { $0.isEmpty ? nil : $0 })
    }
}

/// The library a backup run started in, for every task the run starts. Nil outside a run.
enum BackupRun {
    @TaskLocal static var location: LibraryLocation?
    /// The run's channel when it is a Telegram library.
    static var chatId: Int64? { location?.telegramChatId }
}

/// Whether the current task already holds one of the engine's two upload slots (a backup lane, a Recently Deleted
/// note, a Takeout import). A `put` inside it must not take a second slot: with both lanes busy it would wait for ever.
enum UploadSlotLease {
    @TaskLocal static var held = false
}

/// Telegram's upload pacing for every `TelegramProvider` (a new one is made per library). There is one counter for
/// every send: the engine's `UploadSlots`, so a `put` from outside the backup and the backup's own lanes together never
/// run more than two at once, starts stay `BackupEngine.uploadSpacing` apart, and a FLOOD_WAIT holds them all
/// (AGENTS.md 3).
struct TelegramUploadPacer: Sendable {
    static let parallelUploads = BackupEngine.maxConcurrentUploads

    /// Takes one of the engine's slots and waits for its start time; throws if cancelled.
    let acquire: @Sendable () async throws -> Void
    let release: @Sendable () -> Void
    /// Waits out a FLOOD_WAIT and spaces each send; runs right before every send.
    let beforeSend: @Sendable () async throws -> Void
    /// Called after a confirmed send so adaptive pacing can warm up and recover from FLOOD_WAIT backoff.
    let onSuccess: @Sendable () -> Void

    /// True when this call took a slot that `releaseSlot` must give back.
    func takeSlot() async throws -> Bool {
        let taken: Bool
        if UploadSlotLease.held {
            taken = false
        } else {
            try await acquire()
            taken = true
        }
        do {
            try await beforeSend()
        } catch {
            releaseSlot(taken)
            throw error
        }
        return taken
    }

    func releaseSlot(_ taken: Bool) {
        if taken { release() }
    }
}

extension Swift.Error {
    /// How backup treats this error, from `TDService` or from a storage provider alike, so FLOOD_WAIT handling stays
    /// the same as calls move to the provider. nil for any other error.
    var backupKind: TelegramErrorKind? {
        if let storage = self as? StorageError { return storage.telegramKind }
        return (self as? TDServiceError)?.kind
    }
}
