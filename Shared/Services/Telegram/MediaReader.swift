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
    /// item+role → open players (`StreamingAsset`s) reading it.
    private var openStreams: [String: Int] = [:]
    /// Decrypted chunks of E2E resources, keyed by item+role.
    private let chunks = DecryptedChunkCache()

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
        let h = try await readStream(item, role: role, range: 0..<Int64(CGFELayout.headerLength), streaming: streaming)
        lock.withLock { headers[key] = h }
        return h
    }

    private func reader(_ item: MediaItem, role: String, streaming: Bool = false) async throws -> CGFERandomReader {
        guard let master = library.keys?.master else { throw ReadError.locked }
        return try CGFERandomReader(header: try await cgfeHeader(item, role: role, streaming: streaming), cipherSize: streamSize(item, role: role), master: master)
    }

    /// Plaintext size of a resource.
    func plaintextSize(_ item: MediaItem, role: String) async throws -> Int64 {
        guard isEncrypted(item) else { return streamSize(item, role: role) }
        return try await reader(item, role: role).layout.plaintextSize
    }

    /// Plaintext bytes for `range` (decrypting only the chunks needed).
    func read(_ item: MediaItem, role: String, range: Range<Int64>, priority: Int = 32, streaming: Bool = false) async throws -> Data {
        guard isEncrypted(item) else { return try await readStream(item, role: role, range: range, priority: priority, streaming: streaming) }
        let r = try await reader(item, role: role, streaming: streaming)
        return try await r.read(range, cache: chunks, file: "\(item.id)/\(role)") { cipherRange in
            try await readStream(item, role: role, range: cipherRange, priority: priority, streaming: streaming)
        }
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
        if isEncrypted(item), ps.count == 1, ps[0].provider != .telegram, ps[0].size > 0, ps[0].size <= step {
            guard let master = library.keys?.master else { throw ReadError.locked }
            let cipher = try await readStream(item, role: role, range: 0..<ps[0].size, priority: priority)
            try Task.checkCancellation()
            let plain = try FileCrypto.decrypt(data: cipher, masterKey: master)
            try plain.write(to: destination, options: .atomic)
            progress?(1)
            return
        }
        let total = try await plaintextSize(item, role: role)
        fm.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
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

    /// Looks up the resource's Telegram files right away, so the player's first read doesn't wait for it.
    /// Returns how long the lookup took (for the timing log).
    func warmUp(_ item: MediaItem, role: String) async -> TimeInterval {
        let started = Date()
        for part in parts(item, role: role) { _ = try? await tdFileId(for: part) }
        return Date().timeIntervalSince(started)
    }

    // MARK: - Open players

    func streamOpened(_ item: MediaItem, role: String) {
        lock.withLock { openStreams["\(item.id)/\(role)", default: 0] += 1 }
    }

    /// The last player of this video closed: stop TDLib downloading the rest of it (the streaming window asks for
    /// the whole file), so the next video gets the bandwidth.
    func streamClosed(_ item: MediaItem, role: String) {
        let key = "\(item.id)/\(role)"
        lock.withLock {
            openStreams[key, default: 1] -= 1
            if openStreams[key] ?? 0 <= 0 { openStreams[key] = nil }
        }
        if lock.withLock({ openStreams[key] == nil }) { chunks.remove(file: key) }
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
        lock.withLock { _ = headers.removeValue(forKey: key) }
        chunks.remove(file: key)
    }

    func forgetCaches() {
        lock.withLock {
            fileIds.removeAll()
            headers.removeAll()
        }
        chunks.removeAll()
    }
}
