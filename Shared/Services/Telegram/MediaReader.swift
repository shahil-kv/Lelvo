import Foundation
import CryptoKit
import TDLibKit
import LelvoCore

/// Random-access reads of cloud resources: maps plaintext ranges → CGFE chunks → split parts → TDLib
/// ranged downloads (docs/ARCHITECTURE.md "Streaming").
final class MediaReader: @unchecked Sendable {
    private let td: TDService
    private let library: LibraryService
    private let lock = NSLock()
    /// message id → TDLib file id (session-local).
    private var fileIds: [Int64: Int] = [:]
    /// item+role → CGFE header bytes.
    private var headers: [String: Data] = [:]
    /// In-flight header (+ chunk 0 on Drive) fetches, coalesced so `warmUp` and `AVPlayer` never double-fetch.
    private var headerTasks: [String: Task<Data, Swift.Error>] = [:]
    /// Per-key generation bumped by `forget`, so an in-flight read can never write a stale header back into the cache.
    private var headerGen: [String: Int] = [:]
    /// item+role → open players (`StreamingAsset`s) reading it.
    private var openStreams: [String: Int] = [:]
    /// In-flight 1-chunk read-ahead tasks for non-Telegram (Drive) encrypted streams, keyed by `"\(fileKey)#\(chunk)"`.
    /// Coalesced so `read()` awaits an already-running prefetch instead of issuing a duplicate HTTPS Range request.
    /// Each entry carries an ownership token so a cancelled task's cleanup never removes a newer reopened task.
    private var readAheadTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Decrypted chunks of E2E resources, keyed by item+role. 16 MiB holds a screenful of preloaded Drive video starts
    /// plus the active playhead, so reopening or tapping a preloaded Drive video starts without re-downloading.
    private let chunks = DecryptedChunkCache(limit: 16 << 20)

    init(td: TDService, library: LibraryService) {
        self.td = td
        self.library = library
    }

    enum ReadError: LocalizedError {
        case missing
        case locked
        var errorDescription: String? {
            switch self {
            case .missing: return "This file is no longer in \(StorageWords.current.yourLibrary)."
            case .locked: return "Unlock the library with your passphrase to view encrypted items."
            }
        }
    }

    // MARK: - Parts

    private func parts(_ item: MediaItem, role: String) -> [LelvoCore.RemoteFile] {
        if item.cloudParts != nil { return item.parts(role) }
        // Legacy 1.0 bot uploads: one message per role.
        switch role {
        case "o": return item.original.map { [$0] } ?? []
        case "pv": return item.pairedVideo.map { [$0] } ?? []
        case "t": return item.thumbnail.map { [$0] } ?? []
        default: return []
        }
    }

    private func tdFileId(for part: LelvoCore.RemoteFile) async throws -> Int {
        if let cached = lock.withLock({ fileIds[part.messageId] }) { return cached }
        guard let chatId = library.chatId, let (file, _) = try await td.documentFile(chatId: chatId, messageId: part.messageId) else {
            throw ReadError.missing
        }
        lock.withLock { fileIds[part.messageId] = file.id }
        return file.id
    }

    /// Size of the stored stream (ciphertext for E2E), summed over parts.
    func streamSize(_ item: MediaItem, role: String) -> Int64 {
        parts(item, role: role).reduce(0) { $0 + $1.size }
    }

    /// Raw stream bytes for `range`, spanning split parts.
    /// `streaming` uses the player's continuous download window instead of one request per range.
    func readStream(_ item: MediaItem, role: String, range: Range<Int64>, priority: Int = 32, streaming: Bool = false) async throws -> Data {
        let ps = parts(item, role: role)
        guard !ps.isEmpty else { throw ReadError.missing }
        let partSize = ps.count > 1 ? ps[0].size : max(ps[0].size, 1)
        let layout = PartLayout(partSize: partSize, totalSize: ps.reduce(0) { $0 + $1.size })
        var out = Data()
        for seg in layout.segments(for: range) {
            // TDLib's continuous window exists only for Telegram parts; Drive plays from plain ranged reads.
            if streaming, ps[seg.part].provider == .telegram {
                // A fast version arrives about four times faster than it plays: wait for nearby data. The continuous
                // window is TDLib's own, so playback stays on it rather than the provider's plain ranged read.
                let fileId = try await tdFileId(for: ps[seg.part])
                out.append(try await td.streamRead(fileId: fileId, offset: seg.offset, count: seg.length,
                                                   ahead: role == "sp" ? 4 << 20 : 2 << 20, smallReads: role != "sp"))
            } else {
                out.append(try await providerRead(ps[seg.part], range: seg.offset..<(seg.offset + seg.length), priority: priority))
            }
        }
        return out
    }

    /// One ranged read through the storage provider (Phase 2). "Gone" and "no library" keep the viewer's own message.
    private func providerRead(_ part: LelvoCore.RemoteFile, range: Range<Int64>, priority: Int) async throws -> Data {
        guard let storage = AppEnvironment.shared.storage else { throw ReadError.missing }
        do {
            // A part of another storage than the current library's can't be read here.
            guard part.provider == storage.kind else { throw ReadError.missing }
            return try await storage.read(part.ref, range: range, priority: priority)
        } catch StorageError.notFound, StorageError.noLibrary {
            throw ReadError.missing
        } catch StorageError.cancelled {
            // Players and callers check `CancellationError` to tell an ordinary cancel from a failure.
            throw CancellationError()
        }
    }

    // MARK: - Plaintext

    private func isEncrypted(_ item: MediaItem) -> Bool { item.encrypted && item.cloudParts != nil }

    private func cgfeHeader(_ item: MediaItem, role: String, streaming: Bool = false) async throws -> Data {
        let key = "\(item.id)/\(role)"
        if let h = lock.withLock({ headers[key] }) { return h }
        let ps = self.parts(item, role: role)
        let total = ps.reduce(Int64(0)) { $0 + $1.size }
        let isDrive = ps.first.map { $0.provider != .telegram } ?? false
        let (task, gen, created): (Task<Data, Swift.Error>, Int, Bool) = lock.withLock {
            let g = headerGen[key, default: 0]
            if let existing = headerTasks[key] { return (existing, g, false) }
            let t = Task<Data, Swift.Error> {
                // On Drive, fetch the 25-byte header and first 1 MiB sealed chunk in one HTTPS request, then seed
                // chunk 0 in the cache so AVPlayer's 2-byte probe and initial playback need zero extra round-trips.
                if isDrive, total > Int64(CGFELayout.headerLength) {
                    let probeEnd = min(total, Int64(CGFELayout.headerLength + (1 << 20) + CGFELayout.overhead))
                    let raw = try await self.readStream(item, role: role, range: 0..<probeEnd, priority: 32, streaming: streaming)
                    guard raw.count >= CGFELayout.headerLength else { throw CryptoError.truncated }
                    let h = Data(raw.prefix(CGFELayout.headerLength))
                    if let master = self.library.keys?.master,
                       let r = try? CGFERandomReader(header: h, cipherSize: total, master: master) {
                        let c0 = r.layout.cipherRange(ofChunk: 0)
                        if Int64(raw.count) >= c0.upperBound,
                           let plain0 = try? r.decryptChunk(0, sealed: raw.subdata(in: Int(c0.lowerBound)..<Int(c0.upperBound))),
                           self.lock.withLock({ self.headerGen[key, default: 0] == g }) {
                            self.chunks.store(key, 0, plain0)
                        }
                    }
                    return h
                }
                return try await self.readStream(item, role: role, range: 0..<Int64(CGFELayout.headerLength), streaming: streaming)
            }
            headerTasks[key] = t
            return (t, g, true)
        }
        // On Drive video startup, fire chunk 1 AND the final chunk (where iPhone MOVs keep `moov`) at t=0 in parallel
        // with chunk 0 instead of waiting 2+ s for chunk 0 first. `read()` coalesces on `readAheadTasks` automatically.
        if created, streaming, isDrive, total > Int64(CGFELayout.headerLength) {
            scheduleSpeculativeDriveStartupChunks(item: item, role: role, fileKey: key, total: total, headerTask: task, gen: gen)
        }
        defer {
            lock.withLock {
                if headerGen[key, default: 0] == gen { _ = headerTasks.removeValue(forKey: key) }
            }
        }
        let h = try await task.value
        lock.withLock {
            if headerGen[key, default: 0] == gen { headers[key] = h }
        }
        return h
    }

    /// Speculatively fetches chunk 1 and the last chunk (trailing `moov` atom) at t=0 in parallel with chunk 0 on
    /// Google Drive using the standard 1 MiB CGFE chunk size; verifies the real header chunkSize before storing so any
    /// non-standard chunk size is safely ignored.
    private func scheduleSpeculativeDriveStartupChunks(item: MediaItem, role: String, fileKey: String, total: Int64,
                                                       headerTask: Task<Data, Swift.Error>, gen: Int) {
        let standardChunkSize = 1 << 20
        let spec = CGFELayout(chunkSize: standardChunkSize, cipherSize: total)
        guard spec.isWholeFile, spec.chunkCount >= 2 else { return }
        var targets: [Int64] = [1]
        let lastIdx = spec.chunkCount - 1
        if lastIdx > 1 { targets.append(lastIdx) }
        for chunkIndex in targets {
            guard chunks.chunk(fileKey, chunkIndex) == nil else { continue }
            let taskKey = "\(fileKey)#\(chunkIndex)"
            let token = UUID()
            let cipherRange = spec.cipherRange(ofChunk: chunkIndex)
            lock.withLock {
                guard openStreams[fileKey] != nil, readAheadTasks[taskKey] == nil else { return }
                let task = Task.detached(priority: .userInitiated) { [weak self] in
                    guard let self else { return }
                    defer {
                        self.lock.withLock {
                            if self.readAheadTasks[taskKey]?.token == token {
                                self.readAheadTasks.removeValue(forKey: taskKey)
                            }
                        }
                    }
                    guard let sealed = try? await self.readStream(item, role: role, range: cipherRange, priority: 30, streaming: true),
                          !Task.isCancelled,
                          let h = try? await headerTask.value,
                          !Task.isCancelled,
                          let master = self.library.keys?.master,
                          let r = try? CGFERandomReader(header: h, cipherSize: total, master: master),
                          r.layout.chunkSize == standardChunkSize,
                          r.layout.cipherRange(ofChunk: chunkIndex) == cipherRange,
                          let plain = try? r.decryptChunk(chunkIndex, sealed: sealed) else { return }
                    if self.lock.withLock({ self.headerGen[fileKey, default: 0] == gen }) {
                        self.chunks.store(fileKey, chunkIndex, plain)
                    }
                }
                readAheadTasks[taskKey] = (token: token, task: task)
            }
        }
    }

    private func reader(_ item: MediaItem, role: String, streaming: Bool = false) async throws -> CGFERandomReader {
        guard let master = library.keys?.master else { throw ReadError.locked }
        return try CGFERandomReader(header: try await cgfeHeader(item, role: role, streaming: streaming), cipherSize: streamSize(item, role: role), master: master)
    }

    /// Plaintext size of a resource.
    func plaintextSize(_ item: MediaItem, role: String, streaming: Bool = false) async throws -> Int64 {
        guard isEncrypted(item) else { return streamSize(item, role: role) }
        return try await reader(item, role: role, streaming: streaming).layout.plaintextSize
    }

    /// Plaintext bytes for `range` (decrypting only the chunks needed).
    func read(_ item: MediaItem, role: String, range: Range<Int64>, priority: Int = 32, streaming: Bool = false) async throws -> Data {
        guard isEncrypted(item) else { return try await readStream(item, role: role, range: range, priority: priority, streaming: streaming) }
        let r = try await reader(item, role: role, streaming: streaming)
        let fileKey = "\(item.id)/\(role)"
        let isDriveStream = streaming && parts(item, role: role).first?.provider != .telegram
        if isDriveStream {
            // If read-ahead is already fetching any chunk in `range`, wait for it instead of issuing a duplicate HTTPS call.
            for idx in r.layout.chunks(coveringPlaintext: range) {
                if let pending = lock.withLock({ readAheadTasks["\(fileKey)#\(idx)"]?.task }) {
                    try await awaitReadAhead(pending)
                }
            }
        }
        let data = try await r.read(range, cache: chunks, file: fileKey) { cipherRange in
            try await readStream(item, role: role, range: cipherRange, priority: priority, streaming: streaming)
        }
        if isDriveStream {
            // Keep up to 3 MiB (3 CGFE chunks) prefetched ahead in parallel on Drive so 4K/60fps (~7-10 MB/s)
            // never stalls waiting on a single HTTPS Range round-trip.
            let nextChunk = r.layout.chunks(coveringPlaintext: range).upperBound + 1
            for offset: Int64 in 0..<3 {
                scheduleDriveReadAhead(item: item, role: role, fileKey: fileKey, reader: r, chunkIndex: nextChunk + offset)
            }
        }
        return data
    }

    /// Awaits a shared read-ahead task while honouring cancellation of the caller without cancelling the shared task.
    private func awaitReadAhead(_ pending: Task<Void, Never>) async throws {
        try Task.checkCancellation()
        final class State: @unchecked Sendable {
            let lock = NSLock()
            var continuation: CheckedContinuation<Void, Swift.Error>?
            var finished = false
            var cancelled = false
            func resume(_ result: Result<Void, Swift.Error>) {
                let c: CheckedContinuation<Void, Swift.Error>? = lock.withLock {
                    guard !finished else { return nil }
                    finished = true
                    let out = continuation
                    continuation = nil
                    return out
                }
                c?.resume(with: result)
            }
            func setContinuation(_ c: CheckedContinuation<Void, Swift.Error>) {
                let immediate: Result<Void, Swift.Error>? = lock.withLock {
                    if finished {
                        return cancelled ? .failure(CancellationError()) : .success(())
                    }
                    if cancelled {
                        finished = true
                        return .failure(CancellationError())
                    }
                    continuation = c
                    return nil
                }
                if let immediate { c.resume(with: immediate) }
            }
            func cancel() {
                let c: CheckedContinuation<Void, Swift.Error>? = lock.withLock {
                    cancelled = true
                    guard !finished else { return nil }
                    finished = true
                    let out = continuation
                    continuation = nil
                    return out
                }
                c?.resume(throwing: CancellationError())
            }
        }
        let state = State()
        let waiter = Task {
            await pending.value
            state.resume(.success(()))
        }
        defer { waiter.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Swift.Error>) in
                state.setContinuation(c)
            }
        } onCancel: {
            state.cancel()
        }
    }

    /// Prefetches and decrypts the next 1 MiB CGFE chunk on Google Drive while AVPlayer plays the current chunk,
    /// hiding per-request HTTPS Range latency so sequential playback hits RAM in 0 ms.
    private func scheduleDriveReadAhead(item: MediaItem, role: String, fileKey: String, reader r: CGFERandomReader, chunkIndex: Int64) {
        guard chunkIndex >= 0, chunkIndex < r.layout.chunkCount, chunks.chunk(fileKey, chunkIndex) == nil else { return }
        let taskKey = "\(fileKey)#\(chunkIndex)"
        let token = UUID()
        let gen: Int? = lock.withLock {
            guard openStreams[fileKey] != nil, readAheadTasks[taskKey] == nil else { return nil }
            let g = headerGen[fileKey, default: 0]
            let task = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.withLock {
                        if self.readAheadTasks[taskKey]?.token == token {
                            self.readAheadTasks.removeValue(forKey: taskKey)
                        }
                    }
                }
                let cipherRange = r.layout.cipherRange(ofChunk: chunkIndex)
                guard let sealed = try? await self.readStream(item, role: role, range: cipherRange, priority: 28, streaming: true),
                      !Task.isCancelled,
                      let plain = try? r.decryptChunk(chunkIndex, sealed: sealed) else { return }
                if self.lock.withLock({ self.headerGen[fileKey, default: 0] == g }) {
                    self.chunks.store(fileKey, chunkIndex, plain)
                }
            }
            readAheadTasks[taskKey] = (token: token, task: task)
            return g
        }
        _ = gen
    }

    private func cancelReadAhead(for fileKey: String? = nil) {
        let tasks: [Task<Void, Never>] = lock.withLock {
            if let fileKey {
                let prefix = "\(fileKey)#"
                let matching = readAheadTasks.filter { $0.key.hasPrefix(prefix) }
                for k in matching.keys { readAheadTasks.removeValue(forKey: k) }
                return matching.values.map(\.task)
            } else {
                let all = readAheadTasks.values.map(\.task)
                readAheadTasks.removeAll()
                return all
            }
        }
        tasks.forEach { $0.cancel() }
    }

    /// Fast RAM-direct fetch & decrypt for a single-part encrypted non-Telegram (Drive) file up to 8 MiB.
    /// Avoids blocking display on an atomic disk write + move + read-back; callers persist to disk asynchronously.
    /// Returns nil when the resource should use the normal file download path (Telegram, multi-part, or > 8 MiB).
    func readWholeDriveEncrypted(_ item: MediaItem, role: String, priority: Int = 32) async throws -> (data: Data, netSeconds: TimeInterval, decryptSeconds: TimeInterval)? {
        let ps = parts(item, role: role)
        let limit: Int64 = 8 << 20
        guard isEncrypted(item), ps.count == 1, ps[0].provider != .telegram, ps[0].size > 0, ps[0].size <= limit else {
            return nil
        }
        guard let master = library.keys?.master else { throw ReadError.locked }
        let netStart = Date()
        let cipher = try await readStream(item, role: role, range: 0..<ps[0].size, priority: priority)
        let netSeconds = Date().timeIntervalSince(netStart)
        try Task.checkCancellation()
        let decStart = Date()
        let plain = try FileCrypto.decrypt(data: cipher, masterKey: master)
        let decSeconds = Date().timeIntervalSince(decStart)
        return (plain, netSeconds, decSeconds)
    }

    /// Writes the whole plaintext resource to `destination` in 8 MiB steps (photos, share, save to library).
    /// `evict`: drop TDLib's cached copy afterwards (bulk export shouldn't fill the phone).
    func download(_ item: MediaItem, role: String, to destination: URL, evict: Bool = false, priority: Int = 16, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        defer {
            if evict {
                let ps = parts(item, role: role)
                Task { for p in ps { if let id = try? await tdFileId(for: p) { await td.deleteLocalCopy(fileId: id) } } }
            }
        }
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Fast path: a single unencrypted Telegram part — let TDLib fetch it in one go and copy it out.
        let ps = parts(item, role: role)
        if !isEncrypted(item), ps.count == 1, ps[0].provider == .telegram {
            // With `progress` the download can be followed and cancelled.
            let report: (@Sendable (Int64, Int64) -> Void)? = progress.map { p in { @Sendable done, total in p(Double(done) / Double(max(total, 1))) } }
            let path = try await td.download(fileId: try await tdFileId(for: ps[0]), priority: priority, progress: report)
            try fm.copyItem(at: path, to: destination)
            progress?(1)
            return
        }
        let step: Int64 = 8 << 20
        // Fast path for single-part encrypted non-Telegram (Drive) files up to 8 MiB: fetch and decrypt in one HTTPS
        // round trip instead of fetching the 25-byte CGFE header first and the body second.
        if let whole = try await readWholeDriveEncrypted(item, role: role, priority: priority) {
            try whole.data.write(to: destination, options: .atomic)
            progress?(1)
            return
        }
        let total = try await plaintextSize(item, role: role)
        fm.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        // Parallel chunked download for larger encrypted non-Telegram (Drive) files (> 8 MiB, e.g. 48 MP / ProRAW):
        // up to 3 concurrent 4 MiB slices saturate HTTP/2 without holding the whole file in RAM.
        if isEncrypted(item), ps.first?.provider != .telegram, total > step {
            let sliceSize: Int64 = 4 << 20
            var slices: [Range<Int64>] = []
            var pos: Int64 = 0
            while pos < total {
                let end = min(total, pos + sliceSize)
                slices.append(pos..<end)
                pos = end
            }
            var completed: Int64 = 0
            try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
                var nextIdx = 0
                let maxInFlight = 3
                while nextIdx < min(maxInFlight, slices.count) {
                    let slice = slices[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let data = try await self.read(item, role: role, range: slice, priority: priority)
                        return (slice.lowerBound, data)
                    }
                }
                while let (sliceOffset, data) = try await group.next() {
                    try Task.checkCancellation()
                    try out.seek(toOffset: UInt64(sliceOffset))
                    try out.write(contentsOf: data)
                    completed += Int64(data.count)
                    progress?(Double(completed) / Double(max(total, 1)))
                    if nextIdx < slices.count {
                        let slice = slices[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let data = try await self.read(item, role: role, range: slice, priority: priority)
                            return (slice.lowerBound, data)
                        }
                    }
                }
            }
            return
        }
        var offset: Int64 = 0
        while offset < total {
            try Task.checkCancellation()
            let data = try await read(item, role: role, range: offset ..< min(total, offset + step), priority: priority)
            try out.write(contentsOf: data)
            offset += Int64(data.count)
            progress?(Double(offset) / Double(max(total, 1)))
            if data.isEmpty { break }
        }
    }

    // MARK: - Thumbnails

    /// JPEG thumbnail bytes: the document thumbnail (plain), the encrypted `t` resource (E2E),
    /// or the legacy bot thumbnail message.
    func thumbnailData(_ item: MediaItem, priority: Int = 8) async throws -> Data {
        if isEncrypted(item) || item.cloudParts == nil {
            if isEncrypted(item) {
                // One download by the file's stored id, decrypted here. Going through `read` looked up the message,
                // then fetched the 25-byte header and then the rest: three trips to Telegram per tile, which left
                // a zoomed-out grid empty for a long time.
                if let data = try? await wholeEncryptedThumbnail(item, priority: priority) { return data }
                let size = try await plaintextSize(item, role: "t")
                return try await read(item, role: "t", range: 0..<size, priority: priority)
            }
            return try await readStream(item, role: "t", range: 0..<streamSize(item, role: "t"), priority: priority)
        }
        guard let chatId = library.chatId, let first = item.parts("o").first else { throw ReadError.missing }
        // Fast path: the thumbnail's remote id from the last scan, downloaded directly.
        if let remoteId = library.thumbnails.remoteId(messageId: first.messageId, chatId: chatId),
           let path = try? await td.download(remoteId: remoteId, priority: priority) {
            return try Data(contentsOf: path)
        }
        guard let (_, doc) = try await td.documentFile(chatId: chatId, messageId: first.messageId),
              let thumb = doc.thumbnail else { throw ReadError.missing }
        library.thumbnails.record([first.messageId: thumb.file.remote.id], chatId: chatId)
        let path = try await td.download(fileId: thumb.file.id, priority: priority)
        return try Data(contentsOf: path)
    }

    /// The encrypted thumbnail (role `t`, one small file) downloaded whole by its stored remote id, then decrypted.
    /// Throws when the remote id can't be used (e.g. an expired file reference); the caller then reads it the long way.
    private func wholeEncryptedThumbnail(_ item: MediaItem, priority: Int) async throws -> Data {
        guard let master = library.keys?.master else { throw ReadError.locked }
        guard let part = parts(item, role: "t").first, parts(item, role: "t").count == 1 else { throw ReadError.missing }
        let cipher: Data
        if part.provider == .telegram {
            guard !part.fileId.isEmpty else { throw ReadError.missing }
            cipher = try Data(contentsOf: try await td.download(remoteId: part.fileId, priority: priority))
        } else {
            // One ranged read of the whole small file: one request per tile.
            cipher = try await providerRead(part, range: 0..<part.size, priority: priority)
        }
        let reader = try CGFERandomReader(header: cipher.prefix(CGFELayout.headerLength), cipherSize: Int64(cipher.count), master: master)
        return try reader.read(0..<reader.layout.plaintextSize) { cipher.subdata(in: Int($0.lowerBound)..<Int($0.upperBound)) }
    }

    /// Fetches the start of a video, and its index when that sits at the end (iPhone camera videos keep `moov`
    /// after the media data), so playback begins without waiting when swiped to. Cancelling stops its download
    /// too, so it never takes bandwidth from the video on screen.
    /// True when the start was fetched (or was already on the device); false when the read failed or was cancelled.
    @discardableResult
    func prefetch(_ item: MediaItem, role: String = "o", bytes: Int64 = 2 << 20) async -> Bool {
        await withTaskCancellationHandler {
            let ps = parts(item, role: role)
            // On Drive, `cgfeHeader` already fetched + decrypted chunk 0 (1 MiB) in 1 RTT; read it from RAM to find
            // any trailing `moov` box and fetch remaining head bytes + trailing `moov` in parallel (1 RTT instead of 2).
            if isEncrypted(item), ps.first?.provider != .telegram {
                guard let r = try? await reader(item, role: role, streaming: true) else { return false }
                let size = r.layout.plaintextSize
                guard size > 0, !Task.isCancelled else { return false }
                let fileKey = "\(item.id)/\(role)"
                let head0: Data
                if let cached0 = chunks.chunk(fileKey, 0) {
                    head0 = cached0
                } else if let fetched = try? await read(item, role: role, range: 0..<min(size, Int64(1 << 20)), priority: 16, streaming: true) {
                    head0 = fetched
                } else {
                    return false
                }
                let headEnd = min(size, bytes)
                let tail = MovieLayout.trailingIndexRange(prefix: head0, totalSize: size).flatMap { $0.count <= 4 << 20 ? $0 : nil }
                async let extraHead: Void = {
                    if headEnd > Int64(head0.count) {
                        _ = try? await self.read(item, role: role, range: Int64(head0.count)..<headEnd, priority: 16, streaming: true)
                    }
                }()
                async let tailFetch: Void = {
                    if let tail {
                        _ = try? await self.read(item, role: role, range: tail, priority: 16, streaming: true)
                    }
                }()
                _ = await (extraHead, tailFetch)
                return !Task.isCancelled
            }
            let size = (try? await plaintextSize(item, role: role)) ?? 0
            // Same streaming path as the player, so opening this video shares the download instead of waiting
            // behind a separate low-priority one holding the file gate (AVPlayer timed out at 18 s).
            guard size > 0, let head = try? await read(item, role: role, range: 0..<min(size, bytes), streaming: true),
                  !Task.isCancelled else { return false }
            guard let tail = MovieLayout.trailingIndexRange(prefix: head, totalSize: size), tail.count <= 4 << 20 else { return true }
            _ = try? await read(item, role: role, range: tail, streaming: true)
            return true
        } onCancel: {
            self.stopDownloadsIfUnused(item, role: role)
        }
    }

    /// Looks up the resource's Telegram files (or starts the 1-RTT Drive header+chunk-0 read, then immediately
    /// kicks off trailing `moov` + chunk 1 in parallel), so the player's first read doesn't wait for an extra RTT.
    /// Returns how long initial header/lookup took (for the timing log).
    func warmUp(_ item: MediaItem, role: String) async -> TimeInterval {
        let started = Date()
        let ps = parts(item, role: role)
        if ps.first?.provider == .telegram {
            for part in ps { _ = try? await tdFileId(for: part) }
        } else if isEncrypted(item) {
            if let r = try? await reader(item, role: role, streaming: true) {
                let fileKey = "\(item.id)/\(role)"
                // Chunk 0 is already decrypted in `chunks`; inspect it to immediately schedule trailing `moov`
                // chunks AND chunk 1 in parallel while AVPlayer finishes setup.
                if let plain0 = chunks.chunk(fileKey, 0) {
                    if let tail = MovieLayout.trailingIndexRange(prefix: plain0, totalSize: r.layout.plaintextSize),
                       tail.count <= 4 << 20 {
                        for idx in r.layout.chunks(coveringPlaintext: tail) {
                            scheduleDriveReadAhead(item: item, role: role, fileKey: fileKey, reader: r, chunkIndex: idx)
                        }
                    }
                    scheduleDriveReadAhead(item: item, role: role, fileKey: fileKey, reader: r, chunkIndex: 1)
                } else {
                    // Header was still cached in RAM while chunk 0 was evicted from the 16 MiB LRU cache: re-warm
                    // chunk 0, chunk 1, and the final `moov` chunk in parallel immediately.
                    scheduleDriveReadAhead(item: item, role: role, fileKey: fileKey, reader: r, chunkIndex: 0)
                    scheduleDriveReadAhead(item: item, role: role, fileKey: fileKey, reader: r, chunkIndex: 1)
                    let lastIdx = r.layout.chunkCount - 1
                    if lastIdx > 1 {
                        scheduleDriveReadAhead(item: item, role: role, fileKey: fileKey, reader: r, chunkIndex: lastIdx)
                    }
                }
            }
        }
        return Date().timeIntervalSince(started)
    }

    // MARK: - Open players

    func streamOpened(_ item: MediaItem, role: String) {
        lock.withLock { openStreams["\(item.id)/\(role)", default: 0] += 1 }
    }

    /// The last player of this video closed: stop TDLib downloading the rest of it (the streaming window asks for
    /// the whole file), so the next video gets the bandwidth. Keep Drive chunks in the LRU cache (Telegram has TDLib's
    /// disk cache, Drive doesn't) so reopening the same video starts at once.
    func streamClosed(_ item: MediaItem, role: String) {
        let key = "\(item.id)/\(role)"
        lock.withLock {
            openStreams[key, default: 1] -= 1
            if openStreams[key] ?? 0 <= 0 { openStreams[key] = nil }
        }
        if lock.withLock({ openStreams[key] == nil }) {
            cancelReadAhead(for: key)
            if parts(item, role: role).first?.provider == .telegram {
                chunks.remove(file: key)
            }
        }
        stopDownloadsIfUnused(item, role: role)
    }

    private func stopDownloadsIfUnused(_ item: MediaItem, role: String) {
        let ids: [Int] = lock.withLock {
            guard openStreams["\(item.id)/\(role)"] == nil else { return [] }
            return parts(item, role: role).compactMap { fileIds[$0.messageId] }
        }
        for id in ids {
            td.cancelDownload(fileId: id)
            td.forgetStream(fileId: id)
        }
    }

    /// A resource was replaced (a remade fast version): its old header and decrypted chunks would be read against the new bytes.
    func forget(_ item: MediaItem, role: String) {
        let key = "\(item.id)/\(role)"
        cancelReadAhead(for: key)
        lock.withLock {
            headerGen[key, default: 0] += 1
            _ = headers.removeValue(forKey: key)
            headerTasks.removeValue(forKey: key)?.cancel()
        }
        chunks.remove(file: key)
    }

    func forgetCaches() {
        cancelReadAhead()
        lock.withLock {
            fileIds.removeAll()
            headers.removeAll()
            for k in headerGen.keys { headerGen[k, default: 0] += 1 }
            headerTasks.values.forEach { $0.cancel() }
            headerTasks.removeAll()
        }
        chunks.removeAll()
    }
}
