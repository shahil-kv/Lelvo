import Foundation
import CryptoKit
import Testing
@testable import LelvoCore

@Suite struct SecurityHardeningTests {
    // MARK: - 1. DriveClient

    @Test func driveClientChunkRetriesRespectMaxRetriesAcrossReprobe() async throws {
        let server = FakeDriveServer()
        let sleeps = DriveProviderTests.Sleeps()
        let client = DriveClient(transport: server, tokens: server, base: URL(string: "https://fake.test")!,
                                 maxRetries: 3, chunkSize: 4, jitter: { 0 }, sleep: { sleeps.add($0) })
        let folder = server.add(name: "Lib", parents: ["root"], mime: DriveClient.folderMime, description: nil, data: Data()).id
        let provider = DriveProvider(client: client, folderId: folder, sessions: InMemoryDriveUploadSessions(),
                                     hadItems: { false }, forgetSignIn: {}, ownDeletes: DriveProvider.IdSet())
        // Queue enough 503s to exhaust maxRetries=3; probe succeeds with 308 (no progress) between attempts.
        // Without attempt tracking across reprobes this would loop forever sleeping 1s each time.
        let failTransport = AlwaysFailChunkPut(inner: server)
        let failClient = DriveClient(transport: failTransport, tokens: server, base: URL(string: "https://fake.test")!,
                                     maxRetries: 3, chunkSize: 4, jitter: { 0 }, sleep: { sleeps.add($0) })
        let failProvider = DriveProvider(client: failClient, folderId: folder, sessions: InMemoryDriveUploadSessions(),
                                         hadItems: { false }, forgetSignIn: {}, ownDeletes: DriveProvider.IdSet())
        _ = provider
        await #expect(throws: StorageError.transientServerError) {
            try await failProvider.put(try DriveProviderTests.outgoing(DriveProviderTests.bytes)) { _ in }
        }
        #expect(sleeps.all == [1, 2, 4])
    }

    @Test func driveClientReceivedGuardsBounds() {
        #expect(DriveClient.received(nil) == 0)
        #expect(DriveClient.received("bytes=0-\(Int64.max)") == 0)
        #expect(DriveClient.received("bytes=0--5") == 0)
        #expect(DriveClient.received("bytes=0-0") == 1)
        #expect(DriveClient.received("bytes=0-9") == 10)
    }

    @Test func driveClientHandlesProbeOffsetAtOrBeyondSize() async throws {
        let server = FakeDriveServer()
        let transport = OversizedProbeOnce(inner: server)
        let sessions = InMemoryDriveUploadSessions()
        let client = DriveClient(transport: transport, tokens: server, base: URL(string: "https://fake.test")!,
                                 maxRetries: 2, chunkSize: 4, jitter: { 0 }, sleep: { _ in })
        let folder = server.add(name: "Lib", parents: ["root"], mime: DriveClient.folderMime, description: nil, data: Data()).id
        let provider = DriveProvider(client: client, folderId: folder, sessions: sessions,
                                     hadItems: { false }, forgetSignIn: {}, ownDeletes: DriveProvider.IdSet())
        let out = try DriveProviderTests.outgoing(DriveProviderTests.bytes)
        sessions.save("https://fake.test/upload/session/bogus", for: "\(folder):\(out.sha256!):\(out.size)")
        let stored = try await provider.put(out) { _ in }
        #expect(server.files[stored.ref.id]?.data == DriveProviderTests.bytes)
        #expect(!transport.sawInvalidRange)
    }

    // MARK: - 2. DriveProvider

    @Test func driveProviderCorruptedHeaderFileFallsBackToCopyAndRepairProtectsCopy() async throws {
        let rig = DriveProviderTests.Rig()
        let staging = FileManager.default.temporaryDirectory
        let cheap = Argon2id.Parameters(iterations: 1, memoryKiB: Argon2id.Parameters.minimumMemoryKiB)
        let (header, _, _) = try LibraryHeader.newLibrary(passphrase: "secret", argon: cheap)
        let written = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        try await rig.provider.writeHeader(written, staging: staging)

        let headerFileId = try #require(rig.server.files.values.first {
            $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.header
        }?.id)
        // Corrupt library.cg in Drive while appProperties copy stays intact.
        rig.server.edit(headerFileId) { $0.data = Data("#cloudgallery-library cg:2;corrupted".utf8) }

        #expect(try await rig.provider.readHeader()?.lines == written)
        let held = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        #expect(try await rig.provider.repairHeader(held, staging: staging) == [])
        // Spare copy in appProperties must remain intact.
        #expect(DriveFormat.HeaderCopy.lines(rig.server.files[rig.folder]!.appProperties) == written)
    }

    @Test func driveProviderNewerHeaderFileIsNotOverriddenByCopy() async throws {
        let rig = DriveProviderTests.Rig()
        let staging = FileManager.default.temporaryDirectory
        let cheap = Argon2id.Parameters(iterations: 1, memoryKiB: Argon2id.Parameters.minimumMemoryKiB)
        let (header, _, _) = try LibraryHeader.newLibrary(passphrase: "secret", argon: cheap)
        let written = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        try await rig.provider.writeHeader(written, staging: staging)
        let headerFileId = try #require(rig.server.files.values.first {
            $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.header
        }?.id)
        let newerLine = "#cloudgallery-library cg:99;e2e:1"
        rig.server.edit(headerFileId) { $0.data = Data(newerLine.utf8) }
        #expect(try await rig.provider.readHeader()?.lines == [newerLine])
    }

    @Test func driveProviderReplaceHeaderRollsBackIfDeleteFails() async throws {
        let rig = DriveProviderTests.Rig(maxRetries: 0)
        let staging = FileManager.default.temporaryDirectory
        let cheap = Argon2id.Parameters(iterations: 1, memoryKiB: Argon2id.Parameters.minimumMemoryKiB)
        let (h1, keys, _) = try LibraryHeader.newLibrary(passphrase: "first", argon: cheap)
        let h2 = try h1.changingPassphrase(keys, to: "second")
        let lines1 = h1.messageText.split(whereSeparator: \.isNewline).map(String.init)
        let lines2 = h2.messageText.split(whereSeparator: \.isNewline).map(String.init)
        try await rig.provider.writeHeader(lines1, staging: staging)

        // Fail the DELETE of the old header file.
        rig.server.queued = [("/drive/v3/files/", FakeDriveServer.response(500, "backendError"))]
        // Note: replaceHeader calls tagged (GET /drive/v3/files) + uploadHeaderFile (POST /upload/...) + delete (DELETE /drive/v3/files/<oldId>).
        // Use a targeted transport that fails only DELETE on the old header id.
        let oldId = try #require(rig.server.files.values.first {
            $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.header
        }?.id)
        rig.server.queued = []
        let failDelete = FailDeleteTransport(inner: rig.server, failId: oldId)
        let c = DriveClient(transport: failDelete, tokens: rig.server, base: URL(string: "https://fake.test")!,
                            maxRetries: 0, chunkSize: 4, jitter: { 0 }, sleep: { _ in })
        let p = DriveProvider(client: c, folderId: rig.folder, sessions: rig.sessions, hadItems: { false }, forgetSignIn: {})

        await #expect(throws: StorageError.transientServerError) {
            try await p.replaceHeader(lines2, staging: staging)
        }
        // Old header file and appProperties copy remain aligned and new orphan header was rolled back.
        let remainingHeaders = rig.server.files.values.filter {
            $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.header && !$0.trashed
        }
        #expect(remainingHeaders.map(\.id) == [oldId])
        #expect(DriveFormat.HeaderCopy.lines(rig.server.files[rig.folder]!.appProperties) == lines1)
        #expect(try await p.readHeader()?.lines == lines1)
    }

    @Test func driveProviderDownloadDeletesPartialFileOnError() async throws {
        let rig = DriveProviderTests.Rig(chunk: 4, maxRetries: 0)
        let data = Data((0..<20).map { UInt8($0) })
        let stored = try await rig.provider.put(try DriveProviderTests.outgoing(data)) { _ in }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("dl-fail-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: dst) }
        // Fail the media GET (alt=media) while letting the metadata GET succeed.
        let failRead = FailMediaRead(inner: rig.server)
        let c = DriveClient(transport: failRead, tokens: rig.server, base: URL(string: "https://fake.test")!,
                            maxRetries: 0, chunkSize: 4, jitter: { 0 }, sleep: { _ in })
        let p = DriveProvider(client: c, folderId: rig.folder, sessions: rig.sessions, hadItems: { false }, forgetSignIn: {})
        await #expect(throws: StorageError.transientServerError) {
            try await p.download(stored.ref, to: dst) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: dst.path))
    }

    // MARK: - 3. ZipArchive

    @Test func zipArchiveExtractEnforcesMaxBytesAndValidatesOffsets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("test.zip")
        try Self.writeMinimalStoredZip(to: zipURL, name: "payload.bin", data: Data(repeating: 0x41, count: 200))
        let archive = try ZipArchive(url: zipURL)
        let entry = try #require(archive.entries.first)

        let dst = dir.appendingPathComponent("out.bin")
        #expect(throws: ZipError.tooLarge("payload.bin")) {
            try archive.extract(entry, to: dst, maxBytes: 100)
        }
        #expect(!FileManager.default.fileExists(atPath: dst.path))

        // Negative fields must throw ZipError.truncated instead of trapping on UInt64 / Data(capacity:).
        let negOffset = ZipEntry(path: "bad.bin", compressedSize: 10, size: 10, crc32: 0, method: 0, localHeaderOffset: -1, modified: nil)
        let negSize = ZipEntry(path: "bad.bin", compressedSize: 10, size: -5, crc32: 0, method: 0, localHeaderOffset: 0, modified: nil)
        let negComp = ZipEntry(path: "bad.bin", compressedSize: -5, size: 10, crc32: 0, method: 0, localHeaderOffset: 0, modified: nil)
        #expect(throws: ZipError.truncated) { try archive.extract(negOffset, to: dst) }
        #expect(throws: ZipError.truncated) { try archive.extract(negSize, to: dst) }
        #expect(throws: ZipError.truncated) { try archive.extract(negComp, to: dst) }
        #expect(throws: ZipError.truncated) { try archive.data(negSize, limit: 100) }
    }

    // MARK: - 4. LibraryIndexer & RemoteFile.partIndex

    @Test func incompleteSplitPartPreservesPartIndexWhenMissingPartArrives() throws {
        let id = "0b7c0e3e-6f1e-4c55-9a33-1f3f0c0a9d10"
        func splitMsg(_ mid: Int64, part: [Int64]) -> CloudMessage {
            var m = CaptionMeta(id: id, role: .original, kind: .video, sha256: String(repeating: "a", count: 64),
                                name: "CLIP.MOV", size: 200)
            m.p = part
            return CloudMessage(messageId: mid, meta: m, fileId: "f\(mid)", uniqueId: "u\(mid)", size: 100)
        }
        // Only part 1 of 2 is present initially.
        let partial = LibraryIndexer.build([splitMsg(20, part: [1, 2, 100])])
        #expect(partial.items.count == 1)
        let incomplete = partial.items[0]
        #expect(incomplete.status == .failed)
        #expect(incomplete.parts("o").first?.partIndex == 1)

        // Later, part 0 arrives in a recent scan.
        let known = LibraryIndexer.knownMessages(of: incomplete, excluding: [30])
        #expect(known.count == 1)
        #expect(known[0].meta.part?.index == 1)
        let completed = LibraryIndexer.build(known + [splitMsg(30, part: [0, 2, 100])])
        #expect(completed.orphanMessageIds.isEmpty)
        #expect(completed.items.count == 1)
        #expect(completed.items[0].status == .backedUp)
        #expect(completed.items[0].parts("o").map(\.messageId) == [30, 20])
        #expect(completed.items[0].parts("o").map(\.partIndex) == [0, 1])

        // Codable backward compatibility: nil partIndex is omitted; non-nil round-trips.
        let unsplit = RemoteFile(messageId: 1, fileId: "f", fileUniqueId: "u", size: 10)
        let unsplitJSON = String(decoding: try JSONEncoder().encode(unsplit), as: UTF8.self)
        #expect(!unsplitJSON.contains("partIndex"))
        let split = RemoteFile(messageId: 2, fileId: "f", fileUniqueId: "u", size: 10, partIndex: 1)
        #expect(try JSONDecoder().decode(RemoteFile.self, from: JSONEncoder().encode(split)).partIndex == 1)
    }

    // MARK: - 5. RandomAccess

    @Test func randomReaderOutOfBoundsAndLayoutOverflowGuards() async throws {
        let key = SymmetricKey(size: .bits256)
        let plain = Data("hello world".utf8)
        let cipher = try FileCrypto.encrypt(data: plain, masterKey: key, chunkSize: 4096)
        let reader = try CGFERandomReader(header: cipher.prefix(25), cipherSize: Int64(cipher.count), master: key)

        // Out-of-bounds ranges must return empty Data instead of trapping.
        #expect(try reader.read(100..<200) { _ in Data() }.isEmpty)
        #expect(try reader.read((-50)..<(-10)) { _ in Data() }.isEmpty)
        let cache = DecryptedChunkCache()
        #expect(try await reader.read(100..<200, cache: cache, file: "f") { _ in Data() }.isEmpty)
        #expect(try await reader.read((-50)..<(-10), cache: cache, file: "f") { _ in Data() }.isEmpty)

        // Overflow guards near Int64.max.
        #expect(CGFELayout(chunkSize: 1 << 20, cipherSize: Int64.max).chunkCount > 0)
        #expect(PartLayout(partSize: 1 << 20, totalSize: Int64.max).partCount > 0)
    }

    // MARK: - 6. CaptionMeta

    @Test func captionDecodeValidatesPartMetadata() throws {
        let id = "0b7c0e3e-6f1e-4c55-9a33-1f3f0c0a9d10"
        let h = String(repeating: "a", count: 64)
        func caption(_ p: [Int64]) throws -> String {
            var meta = CaptionMeta(id: id, role: .original, kind: .video, sha256: h, name: "a.mov", size: 100)
            meta.p = p
            return try CaptionCodec.encode(meta)
        }
        #expect(try CaptionCodec.decode(try caption([0, 2, 100])).part?.count == 2)
        for bad: [Int64] in [[0, 2], [0, 0, 100], [0, 10_001, 100], [-1, 2, 100], [2, 2, 100], [0, 2, -1], [0, 2, 1_000_000_000_001]] {
            #expect(throws: CaptionError.malformed) {
                try CaptionCodec.decode(try caption(bad))
            }
        }
    }

    // MARK: - 7. TakeoutMatcher

    @Test func takeoutMatcherHandlesVeryLongParenthesizedNumber() {
        let path = "Takeout/IMG(\(String(repeating: "9", count: 50))).jpg"
        let candidates = TakeoutMatcher.sidecarCandidates(forMediaPath: path)
        #expect(!candidates.isEmpty)
    }

    // MARK: - 8. FileCrypto & IndexSnapshot

    @Test func nonZeroStartIndexSlicesAndDecryptCleanupAndEncryptorValidation() throws {
        let key = SymmetricKey(size: .bits256)
        let paddedPlain = Data([0xAA, 0xBB, 0xCC, 0xDD]) + Data("slice payload!".utf8)
        let plainSlice = paddedPlain.dropFirst(4)
        #expect(plainSlice.startIndex == 4)

        let cipher = try FileCrypto.encrypt(data: plainSlice, masterKey: key, chunkSize: 4)
        let paddedCipher = Data([0x11, 0x22, 0x33]) + cipher
        let cipherSlice = paddedCipher.dropFirst(3)
        #expect(cipherSlice.startIndex == 3)
        #expect(try FileCrypto.decrypt(data: cipherSlice, masterKey: key) == Data("slice payload!".utf8))

        // IndexSnapshot.decode on a non-zero startIndex Data slice.
        let body = IndexSnapshot.Body(upto: 1, messages: [])
        let encoded = try IndexSnapshot.encode(body)
        let paddedSnapshot = Data([0x99, 0x88]) + encoded
        #expect(try IndexSnapshot.decode(paddedSnapshot.dropFirst(2)) == body)

        // FileCrypto.decrypt(input:output:) removes partial output file on failure.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fc-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.bin")
        let enc = dir.appendingPathComponent("enc.cgfe")
        let dec = dir.appendingPathComponent("dec.bin")
        try Data(repeating: 0x55, count: 100).write(to: src)
        try FileCrypto.encrypt(input: src, output: enc, masterKey: key, chunkSize: 32)
        var corrupted = try Data(contentsOf: enc)
        corrupted[corrupted.count - 1] ^= 0xFF
        try corrupted.write(to: enc)
        #expect(throws: CryptoError.wrongPassphraseOrCorrupt) {
            try FileCrypto.decrypt(input: enc, output: dec, masterKey: key)
        }
        #expect(!FileManager.default.fileExists(atPath: dec.path))

        // Encryptor validates chunkSize and fileSalt.count.
        #expect(throws: CryptoError.badFormat) {
            _ = try FileCrypto.Encryptor.forTesting(input: src, masterKey: key, chunkSize: 0, fileSalt: Data(count: 16), nonces: [])
        }
        #expect(throws: CryptoError.badFormat) {
            _ = try FileCrypto.Encryptor.forTesting(input: src, masterKey: key, chunkSize: (64 << 20) + 1, fileSalt: Data(count: 16), nonces: [])
        }
        #expect(throws: CryptoError.badFormat) {
            _ = try FileCrypto.Encryptor.forTesting(input: src, masterKey: key, chunkSize: 4096, fileSalt: Data(count: 15), nonces: [])
        }
    }

    // MARK: - 9. LibraryStore

    @Test func libraryStoreHardeningTransactionsAndSidecars() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("store-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("library.sqlite")
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")
        try Data("not a sqlite db".utf8).write(to: dbURL)
        try Data("stale wal".utf8).write(to: walURL)
        try Data("stale shm".utf8).write(to: shmURL)

        let store = LibraryStore.openOrFallback(url: dbURL)
        #expect(try store.itemCount() == 0)
        // Stale sidecar content was cleared before opening a fresh DB.
        if let walData = try? Data(contentsOf: walURL) {
            #expect(walData != Data("stale wal".utf8))
        }

        // deleteIfQueued also removes aliases and thumbhashes.
        let queued = MediaItem(id: "item-q", localIdentifier: "loc-q", sha256: String(repeating: "1", count: 64),
                               filename: "a.jpg", kind: .photo, creationDate: Date(), fileSize: 10, status: .queued)
        try store.upsert(queued)
        try store.addAlias(localIdentifier: "loc-q-dup", itemId: queued.id)
        store.setThumbHash(Data([1, 2, 3]), for: queued.id)
        #expect(try store.deleteIfQueued(id: queued.id) == true)
        #expect(try store.item(id: queued.id) == nil)
        #expect(try store.aliases().isEmpty)
        #expect(store.thumbHash(itemId: queued.id) == nil)

        // forgetDeletedItem records primary + aliased local IDs and deletes item/aliases/thumbhashes atomically.
        let backed = MediaItem(id: "item-b", localIdentifier: "loc-b", sha256: String(repeating: "2", count: 64),
                               filename: "b.jpg", kind: .photo, creationDate: Date(), fileSize: 10, status: .backedUp)
        try store.upsert(backed)
        try store.addAlias(localIdentifier: "loc-b-dup", itemId: backed.id)
        store.setThumbHash(Data([4, 5, 6]), for: backed.id)
        try store.forgetDeletedItem(backed)
        #expect(try store.item(id: backed.id) == nil)
        #expect(store.thumbHash(itemId: backed.id) == nil)
        let off = try store.offBackupLocalIdentifiers()
        #expect(off.contains("loc-b") && off.contains("loc-b-dup"))

        // setPhotosFavorites sets and clears in one transaction.
        try store.setPhotosFavorites(["a": true, "b": false])
        try store.setPhotosFavorites(["a": nil, "c": true])
        #expect(try store.photosFavorites() == ["b": false, "c": true])
    }

    // MARK: - 10. GoogleTokenSource

    @Test func googleTokenSourceForgetInvalidatesInFlightRefresh() async throws {
        let oauth = GoogleOAuth(clientId: "123-abc.apps.googleusercontent.com")!
        let slow = SlowTokenTransport()
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            var saved = false
            func mark() { lock.withLock { saved = true } }
        }
        let flag = Flag()
        let source = GoogleTokenSource(oauth: oauth, transport: slow, loadRefresh: { "1//old" }, saveRefresh: { _ in flag.mark() })

        let task = Task { try await source.accessToken(forceRefresh: true) }
        await slow.waitUntilStarted()
        await source.forget()
        slow.release()

        await #expect(throws: StorageError.authExpired) { _ = try await task.value }
        #expect(!flag.saved)
    }

    // MARK: - 11. Redactor

    @Test func redactorCoversPercentEncodedOAuthBearerParamsAndRecoveryKeys() {
        let keyWithEnDash = Array(repeating: "ABCD", count: 13).joined(separator: "\u{2013}")
        let keyUnhyphenated = String(repeating: "A", count: 52)
        let text = [
            "Authorization: Bearer eyJhbGciOiJSUzI1NiJ9.secretPayload",
            "refresh=1%2F%2F0gAbCdEfGhIjKlMn",
            "cb=4%2F0AY0e-g7abcdefghij",
            "https://x/t?access_token=tok1&refresh_token=tok2&code=c3&code_verifier=v4&upload_id=u5",
            "rk1=\(keyWithEnDash)",
            "rk2=\(keyUnhyphenated)",
        ].joined(separator: " ")

        let out = Redactor.redact(text)
        #expect(!out.contains("secretPayload"))
        #expect(!out.contains("0gAbCdEf"))
        #expect(!out.contains("0AY0e"))
        #expect(!out.contains("tok1"))
        #expect(!out.contains("tok2"))
        #expect(!out.contains("=c3"))
        #expect(!out.contains("=v4"))
        #expect(!out.contains("=u5"))
        #expect(!out.contains(keyWithEnDash))
        #expect(!out.contains(keyUnhyphenated))
    }

    // MARK: - 12. Argon2id & KeyDerivation

    @Test func argon2AndPBKDF2GuardInvalidParameters() {
        let salt = Data(repeating: 1, count: 16)
        #expect(throws: CryptoError.derivationFailed) {
            _ = try Argon2id.derive(passphrase: "pw", salt: salt, parameters: .init(iterations: 1, memoryKiB: 1024, parallelism: 0))
        }
        #expect(throws: CryptoError.derivationFailed) {
            _ = try Argon2id.derive(passphrase: "pw", salt: salt, parameters: .init(iterations: 1, memoryKiB: 8, parallelism: 2))
        }
        #expect(throws: CryptoError.derivationFailed) {
            _ = try Argon2id.derive(passphrase: "pw", salt: salt, parameters: .init(iterations: 1, memoryKiB: 64, parallelism: 1), length: 3)
        }
        #expect(throws: CryptoError.derivationFailed) {
            _ = try KeyDerivation.pbkdf2(passphrase: "pw", salt: salt, iterations: 1000, keyLength: 0)
        }
    }

    // MARK: - 13. LRUDiskCache

    @Test func diskCacheProtectsStoredFilesAtRest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cache-sec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LRUDiskCache(directory: dir, capacity: 1024 * 1024)
        let stored = try cache.store(data: Data("sensitive".utf8), for: "item-1", ext: "jpg")
        #if os(macOS)
        let perms = try FileManager.default.attributesOfItem(atPath: stored.path)[.posixPermissions] as? NSNumber
        #expect(perms?.intValue == 0o600)
        #endif
    }

    // MARK: - Test helpers

    private final class AlwaysFailChunkPut: DriveTransport, @unchecked Sendable {
        let inner: FakeDriveServer
        init(inner: FakeDriveServer) { self.inner = inner }
        func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
            if request.httpMethod == "PUT", body != nil {
                return FakeDriveServer.response(503, "backendError")
            }
            return try await inner.send(request, body: body)
        }
    }

    private final class OversizedProbeOnce: DriveTransport, @unchecked Sendable {
        let inner: FakeDriveServer
        private let lock = NSLock()
        private var returnedBogus = false
        var sawInvalidRange = false
        init(inner: FakeDriveServer) { self.inner = inner }
        func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
            if let cr = request.value(forHTTPHeaderField: "Content-Range"), cr.hasPrefix("bytes 23-22/") {
                lock.withLock { sawInvalidRange = true }
            }
            if request.httpMethod == "PUT", body == nil {
                let bogus = lock.withLock {
                    if !returnedBogus { returnedBogus = true; return true }
                    return false
                }
                if bogus {
                    return DriveHTTPResponse(status: 308, headers: ["Range": "bytes=0-999"])
                }
            }
            return try await inner.send(request, body: body)
        }
    }

    private final class FailDeleteTransport: DriveTransport, @unchecked Sendable {
        let inner: FakeDriveServer
        let failId: String
        init(inner: FakeDriveServer, failId: String) { self.inner = inner; self.failId = failId }
        func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
            if request.httpMethod == "DELETE", request.url?.path.hasSuffix("/\(failId)") == true {
                return FakeDriveServer.response(500, "backendError")
            }
            return try await inner.send(request, body: body)
        }
    }

    private final class FailMediaRead: DriveTransport, @unchecked Sendable {
        let inner: FakeDriveServer
        init(inner: FakeDriveServer) { self.inner = inner }
        func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
            if request.httpMethod == "GET", request.url?.query?.contains("alt=media") == true {
                return FakeDriveServer.response(500, "backendError")
            }
            return try await inner.send(request, body: body)
        }
    }

    private final class SlowTokenTransport: DriveTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var started = false
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func waitUntilStarted() async {
            await withCheckedContinuation { c in
                lock.withLock {
                    if started { c.resume() } else { startWaiters.append(c) }
                }
            }
        }

        func release() {
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                released = true
                let w = releaseWaiters
                releaseWaiters = []
                return w
            }
            waiters.forEach { $0.resume() }
        }

        func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
            let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
                started = true
                let w = startWaiters
                startWaiters = []
                return w
            }
            waiters.forEach { $0.resume() }
            await withCheckedContinuation { c in
                lock.withLock {
                    if released { c.resume() } else { releaseWaiters.append(c) }
                }
            }
            return DriveHTTPResponse(status: 200, body: Data(#"{"access_token":"ya29.stale","refresh_token":"1//new","expires_in":3600}"#.utf8))
        }
    }

    private static func writeMinimalStoredZip(to url: URL, name: String, data: Data) throws {
        var crc = CRC32()
        crc.update(data)
        let nameBytes = Data(name.utf8)
        func u16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
        func u32(_ v: UInt32) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }

        var out = Data()
        // Local file header
        out += u32(0x04034b50) + u16(20) + u16(0) + u16(0) + u16(0) + u16(0)
        out += u32(crc.value) + u32(UInt32(data.count)) + u32(UInt32(data.count))
        out += u16(UInt16(nameBytes.count)) + u16(0) + nameBytes + data
        let cdOffset = UInt32(out.count)
        // Central directory header
        out += u32(0x02014b50) + u16(20) + u16(20) + u16(0) + u16(0) + u16(0) + u16(0)
        out += u32(crc.value) + u32(UInt32(data.count)) + u32(UInt32(data.count))
        out += u16(UInt16(nameBytes.count)) + u16(0) + u16(0) + u16(0) + u16(0) + u32(0) + u32(0) + nameBytes
        let cdSize = UInt32(out.count) - cdOffset
        // EOCD
        out += u32(0x06054b50) + u16(0) + u16(0) + u16(1) + u16(1) + u32(cdSize) + u32(cdOffset) + u16(0)
        try out.write(to: url)
    }
}
