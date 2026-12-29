import Foundation
import CryptoKit
import TDLibKit
import LelvoCore

/// One resource of an item, exported to disk and ready to upload.
struct PreparedResource {
    /// Caption role: "o", "pv" or "t".
    let role: String
    let fileURL: URL
    /// Caption metadata without `p`/`e`; the uploader fills those in.
    let meta: CaptionMeta
}

/// Not enough free space for the part being uploaded. Kept as a failure the user can act on rather than retried at once:
/// the space has to be freed first.
struct NotEnoughSpaceError: LocalizedError {
    let needed: Int64

    var errorDescription: String? {
        "Not enough free space on this \(Device.name). Free up \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) on your \(Device.name) and tap Retry."
    }
}

/// Uploads resources in format 1: optional CGFE encryption, splitting above the account limit,
/// one confirmed stored object per part (through the library's `StorageProvider`), and a size check before anything
/// counts as uploaded.
/// Only one part is on disk at a time next to the export: encrypted files are encrypted straight into each part.
final class CloudUploader: @unchecked Sendable {
    private let td: TDService
    /// The provider for a library, nil once it is no longer the library. Set once at launch.
    var storage: ((LibraryLocation) -> (any StorageProvider)?)?
    private let library: LibraryService
    private let staging: URL

    init(td: TDService, library: LibraryService, staging: URL) {
        self.td = td
        self.library = library
        self.staging = staging
    }

    /// Uploads `resource`, skipping parts already confirmed in `existing` (resume after interruption); an encrypted
    /// file also needs the `resume` point saved with them. `checkpoint` is called after every confirmed part so progress
    /// survives a crash.
    func upload(itemId: String, resource: PreparedResource, encrypted: Bool, thumbnail: (URL, Int, Int)?,
                existing: [LelvoCore.RemoteFile], resume: FileCrypto.ResumePoint? = nil,
                checkpoint: @escaping ([LelvoCore.RemoteFile], Int, FileCrypto.ResumePoint?) throws -> Void,
                progress: @escaping (Int64, Int64) -> Void) async throws -> [LelvoCore.RemoteFile] {
        // Inside a backup run, the run's library: after a switch this refuses instead of uploading into the new channel.
        guard let location = BackupRun.location ?? library.location, let provider = storage?(location) else { throw LibraryError.noLibrary }
        // Never upload plaintext into an encrypted library, even if a stale item or caller passed encrypted == false.
        guard let header = library.header else { throw LibraryError.noLibrary }
        if header.encrypted && !encrypted { throw LibraryError.locked }
        let workDir = staging.appendingPathComponent("up-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        // 1. The stream to store: the original, or its CGFE ciphertext, made as the parts are written.
        let chunk = resource.role == "sp" ? FileCrypto.fastVersionChunkSize : FileCrypto.defaultChunkSize
        let plainSize = try Self.size(of: resource.fileURL)
        let streamSize = encrypted ? FileCrypto.encryptedSize(plaintextSize: plainSize, chunkSize: chunk) : plainSize
        // Telegram's limit depends on the account (Premium), which the provider's fixed limits don't know.
        let limit = provider.kind == .telegram ? await td.uploadLimit() : provider.limits.partSize
        let layout = PartLayout.forUpload(size: streamSize, limit: limit)

        // 2. Parts: only reuse existing parts when every one matches this upload's exact part sizes.
        // If the account's upload limit or the file size changed, existing parts can't be continued and must be
        // deleted before starting over (never truncated or overlapped).
        let existingMatchesLayout = existing.count <= layout.partCount
            && existing.enumerated().allSatisfy { $0.element.size == layout.size(ofPart: $0.offset) }
        var done: [LelvoCore.RemoteFile]
        if existingMatchesLayout && existing.count == layout.partCount {
            // Every part of this role is already confirmed with the exact expected size.
            return existing
        } else if existingMatchesLayout {
            done = existing
        } else {
            if !existing.isEmpty {
                try await provider.delete(existing.map(\.ref))
                try checkpoint([], layout.partCount, nil)
                appLog("Starting the upload of \(resource.role) for an item over: existing parts don't match the current part layout")
            }
            done = []
        }
        var encryptor: FileCrypto.Encryptor?
        var captionKey: SymmetricKeyBox?
        // Kept for the whole upload: a kept part must continue with the same key even if the library locks meanwhile.
        var masterKey: SymmetricKeyBox?
        if encrypted {
            guard let keys = library.keys else { throw LibraryError.locked }
            captionKey = SymmetricKeyBox(keys.captionKey)
            masterKey = SymmetricKeyBox(keys.master)
            if !done.isEmpty, let resume,
               resume.continues(partSizes: done.map(\.size), layout: layout, chunkSize: chunk, plaintextHash: resource.meta.h) {
                encryptor = try FileCrypto.Encryptor(input: resource.fileURL, masterKey: keys.master, resumingAt: resume)
                appLog("Resuming the encrypted upload of \(resource.role) for an item at part \(done.count + 1) of \(layout.partCount)")
            } else {
                if !done.isEmpty {
                    // No resume point that matches (saved by an older version, the file or the account limit changed):
                    // these parts can't be continued. Start this file over (the photo is still on the device). The old
                    // parts must go first: a scan keeps the lowest message id of each part, so a stale part 1 would win.
                    try await provider.delete(done.map(\.ref))
                    done = []
                    try checkpoint(done, layout.partCount, nil)
                    appLog("Starting the encrypted upload of \(resource.role) for an item over: an earlier try can't be continued")
                }
                encryptor = try FileCrypto.Encryptor(input: resource.fileURL, masterKey: keys.master, chunkSize: chunk)
            }
        }
        // The export is already on disk; a part beside it needs its own space (an unsplit plain file is a hard link).
        let needed = (encrypted || layout.isSplit) ? layout.size(ofPart: 0) : 0
        if needed > 0, let free = Self.freeSpace(at: workDir), free < needed + Self.spaceMargin {
            throw NotEnoughSpaceError(needed: needed + Self.spaceMargin - free)
        }
        // Providers that resume an upload across launches (Drive) need the very same bytes again: an encrypted part made
        // a second time has new nonces. So the part being sent is kept until it is confirmed, with where encryption got to.
        let keepsParts = provider.limits.requiresChecksum
        if keepsParts { KeptPart.prune(in: staging) }
        for index in 0..<layout.partCount {
            try Task.checkCancellation()
            let partName = Self.telegramName(itemId: itemId, role: resource.role, original: resource.meta.n,
                                             encrypted: encrypted, part: layout.isSplit ? index : nil)
            var partURL = workDir.appendingPathComponent(partName)
            let partSize = layout.size(ofPart: index)
            if index < done.count { continue }
            let base = Int64(index) * layout.partSize
            let keptKey = KeptPart.Key(itemId: itemId, role: resource.role, index: index)
            var partHash: String?
            var resumePoint: FileCrypto.ResumePoint?
            if keepsParts, let kept = KeptPart.load(keptKey, in: staging),
               kept.matches(size: partSize, base: base, partCount: layout.partCount, plaintextHash: resource.meta.h,
                            // Where this upload's ciphertext really stands now, not the saved point it was given:
                            // after a start-over that point belongs to an abandoned stream with another salt.
                            encrypted: encrypted,
                            continuing: index == 0 ? nil : encryptor?.resumePoint(plaintextHash: resource.meta.h)),
               !encrypted || kept.after != nil || index == layout.partCount - 1 {
                partURL = KeptPart.url(keptKey, in: staging)
                partHash = kept.sha256
                resumePoint = kept.after
                if encrypted, let after = kept.after {
                    // Go on after the kept bytes, with their salt: every part of a file shares one CGFE header. Never
                    // carry on with the old encryptor: it would send this part's range a second time as the next part.
                    guard let masterKey else { throw LibraryError.locked }
                    encryptor = try FileCrypto.Encryptor(input: resource.fileURL, masterKey: masterKey.key, resumingAt: after)
                }
                appLog("Continuing the upload of \(resource.role) for an item from part \(index + 1) of \(layout.partCount), kept from before")
            } else {
                var hasher: SHA256? = keepsParts ? SHA256() : nil
                if let encryptor {
                    try Self.write(partSize, from: encryptor, to: partURL, hasher: &hasher)
                } else {
                    if layout.isSplit {
                        try Self.copyRange(from: resource.fileURL, offset: base, length: partSize, to: partURL, hasher: &hasher)
                    } else {
                        try Self.linkOrCopy(resource.fileURL, to: partURL)
                        if keepsParts { partHash = try Deduplicator.sha256(of: partURL) }
                    }
                }
                if let digest = hasher?.finalize() { partHash = digest.map { String(format: "%02x", $0) }.joined() }
                resumePoint = encryptor?.resumePoint(plaintextHash: resource.meta.h)
                if keepsParts, let partHash {
                    partURL = try KeptPart.save(partURL, key: keptKey, in: staging,
                                                record: KeptPart(size: partSize, sha256: partHash, base: base,
                                                                 partCount: layout.partCount, plaintextHash: resource.meta.h,
                                                                 encrypted: encrypted, fileSalt: resumePoint?.fileSalt,
                                                                 after: resumePoint))
                }
            }

            var meta = resource.meta
            meta.p = layout.isSplit ? [Int64(index), Int64(layout.partCount), layout.partSize] : nil
            meta.e = encrypted ? 1 : nil
            meta.src = "ios"
            let caption = try CaptionCodec.encode(meta, captionKey: captionKey?.key)

            // An encrypted part never carries a preview: it would be plaintext.
            let preview = index == 0 && !encrypted ? thumbnail.map { OutgoingThumbnail(file: $0.0, width: $0.1, height: $0.2) } : nil
            // Opaque names on providers other than Telegram (D-010): no item id, role or file name reaches them.
            let storedName = provider.kind == .telegram ? partName : KeptPart.opaqueName()
            let outgoing = OutgoingObject(name: storedName, file: partURL, size: partSize, meta: .caption(caption),
                                          sha256: partHash, thumbnail: preview)
            // The provider waits out a FLOOD_WAIT right before sending: exporting and encrypting can take minutes.
            let stored: StoredObject
            do {
                stored = try await provider.put(outgoing) { sent in progress(base + sent, streamSize) }
            } catch StorageError.integrityMismatch {
                // Those bytes didn't arrive as sent: make them again next time.
                KeptPart.remove(keptKey, in: staging)
                throw StorageError.integrityMismatch
            }
            guard StorageConfirmation.confirms(stored, sent: outgoing, requireChecksum: provider.limits.requiresChecksum) else {
                try? await provider.delete([stored.ref])
                KeptPart.remove(keptKey, in: staging)
                if stored.ref.provider == .telegram {
                    throw TDServiceError.sizeMismatch(expected: partSize, actual: stored.size)
                }
                throw StorageError.integrityMismatch
            }
            let messageId: Int64
            if stored.ref.provider == .telegram {
                guard let id = Int64(stored.ref.id) else {
                    try? await provider.delete([stored.ref])
                    throw StorageError.integrityMismatch
                }
                messageId = id
            } else {
                messageId = 0
            }
            done.append(LelvoCore.RemoteFile(messageId: messageId, fileId: stored.readHandle ?? "",
                                             fileUniqueId: stored.contentId ?? "", size: stored.size,
                                             provider: stored.ref.provider, objectId: stored.ref.id))
            try checkpoint(done, layout.partCount, resumePoint)
            // When an active second copy is attached, hand off this already-confirmed encrypted `.cgfe` part
            // so Step 2 uploads it directly without re-downloading from the primary cloud.
            // 1-cloud users skip this completely (`isSecondCopyPipelineEnabledSnapshot == false`).
            var stagedForMirror = false
            if encrypted && MultiCopyService.shouldStageRoleForHandoff(resource.role) {
                let cap = LocalMirrorHandoff.adaptiveMaxTotalBytes(in: staging)
                stagedForMirror = LocalMirrorHandoff.stage(
                    from: partURL,
                    itemId: itemId,
                    role: resource.role,
                    partIndex: index,
                    expectedSize: partSize,
                    in: staging,
                    maxTotalBytes: cap,
                    maxSinglePartBytes: min(LocalMirrorHandoff.defaultMaxSinglePartBytes, cap)
                )
            }
            if !stagedForMirror {
                try? FileManager.default.removeItem(at: partURL)
            }
            if keepsParts { KeptPart.remove(keptKey, in: staging) }
            progress(Int64(index + 1) * layout.partSize, streamSize)
        }
        return done
    }

    /// File name stored on Telegram (docs/CLOUD_FORMAT.md §3).
    static func telegramName(itemId: String, role: String, original: String, encrypted: Bool, part: Int?) -> String {
        if encrypted {
            if let part { return "\(itemId).\(role).p\(String(format: "%03d", part + 1)).cge" }
            return "\(itemId).\(role).cge"
        }
        let safe = original.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "_")
        guard let part else { return safe.isEmpty ? "\(itemId)" : safe }
        return "\(safe).part\(String(format: "%03d", part + 1))"
    }

    /// Room left for the system and TDLib's own files while a part is on disk.
    static let spaceMargin: Int64 = 200 << 20

    static func freeSpace(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Writes the next `length` ciphertext bytes into a new part file.
    static func write(_ length: Int64, from encryptor: FileCrypto.Encryptor, to dst: URL) throws {
        var none: SHA256?
        try write(length, from: encryptor, to: dst, hasher: &none)
    }

    /// Also feeds `hasher` the bytes written, so the part's SHA-256 costs no second read.
    static func write(_ length: Int64, from encryptor: FileCrypto.Encryptor, to dst: URL, hasher: inout SHA256?) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dst)
        fm.createFile(atPath: dst.path, contents: nil)
        let output = try FileHandle(forWritingTo: dst)
        defer { try? output.close() }
        var remaining = length
        while remaining > 0 {
            try autoreleasepool {
                let bytes = try encryptor.read(upToCount: Int(min(remaining, 4 << 20)))
                guard !bytes.isEmpty else { throw CryptoError.truncated }
                try output.write(contentsOf: bytes)
                hasher?.update(data: bytes)
                remaining -= Int64(bytes.count)
            }
        }
    }

    static func size(of url: URL) throws -> Int64 {
        ((try FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    static func linkOrCopy(_ src: URL, to dst: URL) throws {
        try? FileManager.default.removeItem(at: dst)
        do { try FileManager.default.linkItem(at: src, to: dst) } catch { try FileManager.default.copyItem(at: src, to: dst) }
    }

    static func copyRange(from src: URL, offset: Int64, length: Int64, to dst: URL) throws {
        var none: SHA256?
        try copyRange(from: src, offset: offset, length: length, to: dst, hasher: &none)
    }

    static func copyRange(from src: URL, offset: Int64, length: Int64, to dst: URL, hasher: inout SHA256?) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dst)
        fm.createFile(atPath: dst.path, contents: nil)
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: dst)
        defer { try? output.close() }
        try input.seek(toOffset: UInt64(offset))
        var remaining = length
        while remaining > 0 {
            let done: Bool = try autoreleasepool {
                let n = Int(min(remaining, 4 << 20))
                guard let chunk = try input.read(upToCount: n), !chunk.isEmpty else { return true }
                try output.write(contentsOf: chunk)
                hasher?.update(data: chunk)
                remaining -= Int64(chunk.count)
                return false
            }
            if done { break }
        }
    }
}

/// Sendable wrapper for a CryptoKit key captured across await points.
struct SymmetricKeyBox: @unchecked Sendable {
    let key: SymmetricKey
    init(_ key: SymmetricKey) { self.key = key }
}

