import Foundation
import Testing
@testable import LelvoCore

/// DriveProvider and DriveClient against an in-memory Drive (phase-3-drive.md, task 3.4). Live Drive runs the same
/// conformance scenarios from the app's Debug check.
@Suite struct DriveProviderTests {
    final class Sleeps: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Double] = []
        func add(_ s: Double) { lock.withLock { list.append(s) } }
        var all: [Double] { lock.withLock { list } }
    }

    struct Rig {
        let server = FakeDriveServer()
        let sleeps = Sleeps()
        let sessions = InMemoryDriveUploadSessions()
        var client: DriveClient
        var provider: DriveProvider
        let folder: String

        init(chunk: Int = 4, maxRetries: Int = 8, hadItems: Bool = false) {
            let server = self.server
            let sleeps = self.sleeps
            client = DriveClient(transport: server, tokens: server, base: URL(string: "https://fake.test")!,
                                 maxRetries: maxRetries, chunkSize: chunk, jitter: { 0 }, sleep: { sleeps.add($0) })
            folder = server.add(name: DriveFormat.defaultLibraryTitle, parents: ["root"], mime: DriveClient.folderMime,
                                description: nil, data: Data()).id
            provider = DriveProvider(client: client, folderId: folder, sessions: sessions, hadItems: { hadItems }, forgetSignIn: {},
                                     ownDeletes: DriveProvider.IdSet())
        }
    }

    static func temp(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drive-\(UUID().uuidString).bin")
        try data.write(to: url)
        return url
    }

    static func outgoing(_ data: Data, caption: String = "CG1E:test", sha: Bool = true) throws -> OutgoingObject {
        OutgoingObject(name: "0123456789abcdef0123456789abcdef.cg", file: try temp(data), size: Int64(data.count),
                       meta: .caption(caption), sha256: sha ? IndexCodec.sha256Hex(data) : nil)
    }

    static let bytes = Data((0..<23).map { UInt8($0) })

    // MARK: - Shared scenarios

    @Test func conformanceScenarios() async throws {
        for scenario in try StorageConformanceTests.load().scenarios where scenario.fakeOnly != true {
            let rig = Rig()
            try await StorageConformanceTests().play(scenario, on: rig.provider) { rig.server.truncateNext = $0 }
        }
    }

    // MARK: - Confirmation (size + SHA-256)

    @Test func shortStoreIsRefusedAndRemoved() async throws {
        let rig = Rig()
        rig.server.truncateNext = 1
        await #expect(throws: StorageError.integrityMismatch) { try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in } }
        #expect(rig.server.files.values.filter { $0.parents == [rig.folder] }.isEmpty)
    }

    @Test func checksumMissingFromUploadAnswerIsFetched() async throws {
        let rig = Rig()
        rig.server.omitChecksumInUploadAnswer = true
        let out = try Self.outgoing(Self.bytes)
        let stored = try await rig.provider.put(out) { _ in }
        #expect(stored.sha256 == out.sha256)
        #expect(StorageConfirmation.confirms(stored, sent: out, requireChecksum: true))
    }

    /// EDGE_CASES F3: Drive can take a few seconds to work the checksum out. A good upload is never deleted for that.
    @Test func lateChecksumIsWaitedForNotDeleted() async throws {
        let rig = Rig()
        rig.server.omitChecksumInUploadAnswer = true
        rig.server.checksumLateForReads = 2
        let out = try Self.outgoing(Self.bytes)
        let stored = try await rig.provider.put(out) { _ in }
        #expect(stored.sha256 == out.sha256)
        #expect(rig.sleeps.all == [1, 2])
        #expect(rig.server.files.values.filter { $0.parents == [rig.folder] }.count == 1)
        #expect(!rig.server.requests.contains { $0.hasPrefix("DELETE") })
    }

    /// A checksum that never comes is still not a confirmation (CLOUD_FORMAT §10.3), after about 7 s of asking.
    @Test func checksumThatNeverComesIsNotAConfirmation() async throws {
        let rig = Rig()
        rig.server.omitChecksumInUploadAnswer = true
        rig.server.checksumLateForReads = 99
        await #expect(throws: StorageError.integrityMismatch) { try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in } }
        #expect(rig.sleeps.all == [1, 2, 4])
    }

    /// A wrong size is wrong at once: no waiting for a checksum.
    @Test func wrongSizeIsNotWaitedFor() async throws {
        let rig = Rig()
        rig.server.truncateNext = 1
        rig.server.omitChecksumInUploadAnswer = true
        await #expect(throws: StorageError.integrityMismatch) { try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in } }
        #expect(rig.sleeps.all.isEmpty)
    }

    @Test func confirmationNeedsChecksumWhenRequired() {
        let ref = ObjectRef(provider: .drive, id: "x")
        let out = OutgoingObject(name: "x.cg", file: URL(fileURLWithPath: "/dev/null"), size: 4, meta: .caption("CG1E:"))
        let stored = StoredObject(ref: ref, size: 4, sha256: nil, date: .distantPast, meta: .caption("CG1E:"))
        #expect(StorageConfirmation.confirms(stored, sent: out))
        #expect(!StorageConfirmation.confirms(stored, sent: out, requireChecksum: true))
        #expect(DriveProvider(client: Rig().client, folderId: "f", sessions: InMemoryDriveUploadSessions(),
                              hadItems: { false }, forgetSignIn: {}).limits.requiresChecksum)
    }

    @Test func providerHashesWhenCallerDidNot() async throws {
        let rig = Rig()
        let stored = try await rig.provider.put(try Self.outgoing(Self.bytes, sha: false)) { _ in }
        #expect(stored.sha256 == IndexCodec.sha256Hex(Self.bytes))
    }

    @Test func captionOverCapIsNeverUploaded() async throws {
        let rig = Rig()
        let big = "CG1E:" + String(repeating: "A", count: DriveProvider.maxCaptionBytes)
        await #expect(throws: StorageError.refused) { try await rig.provider.put(try Self.outgoing(Self.bytes, caption: big)) { _ in } }
        #expect(!rig.server.requests.contains { $0.contains("/upload/") })
    }

    @Test func captionTravelsInDescription() async throws {
        let rig = Rig()
        let stored = try await rig.provider.put(try Self.outgoing(Self.bytes, caption: "CG1E:abc")) { _ in }
        #expect(rig.server.files[stored.ref.id]?.description == "CG1E:abc")
        let page = try await rig.provider.list(after: nil, pageSize: 10)
        #expect(page.objects.first?.meta.caption == "CG1E:abc")
    }

    // MARK: - Resumable upload

    @Test func uploadResumesAfterKillWithSameBytes() async throws {
        let rig = Rig(chunk: 4, maxRetries: 0)
        // The third chunk fails like a killed app: the saved session must carry on from byte 8.
        let out = try Self.outgoing(Self.bytes)
        let killed = KillAfter(rig.server, sessionPuts: 2)
        let c1 = DriveClient(transport: killed, tokens: rig.server, base: URL(string: "https://fake.test")!, maxRetries: 0,
                             chunkSize: 4, jitter: { 0 }, sleep: { _ in })
        let p1 = DriveProvider(client: c1, folderId: rig.folder, sessions: rig.sessions, hadItems: { false }, forgetSignIn: {})
        await #expect(throws: (any Error).self) { try await p1.put(out) { _ in } }
        let startsBefore = rig.server.requests.filter { $0 == "POST /upload/drive/v3/files" }.count
        let sentBefore = rig.server.requests.filter { $0.hasPrefix("PUT /upload/session/") }.count

        let stored = try await rig.provider.put(out) { _ in }
        #expect(rig.server.requests.filter { $0 == "POST /upload/drive/v3/files" }.count == startsBefore)
        // One probe, then chunks from byte 8: (23 - 8) / 4 rounded up = 4.
        #expect(rig.server.requests.filter { $0.hasPrefix("PUT /upload/session/") }.count - sentBefore == 1 + 4)
        #expect(rig.server.files[stored.ref.id]?.data == Self.bytes)
    }

    @Test func otherBytesNeverResumeAnotherSession() async throws {
        let rig = Rig(chunk: 4)
        let a = try Self.outgoing(Self.bytes)
        var other = Self.bytes
        other[0] = 0xff
        let b = try Self.outgoing(other)
        rig.sessions.save("https://fake.test/upload/session/s999", for: "\(rig.folder):\(a.sha256!):\(a.size)")
        let stored = try await rig.provider.put(b) { _ in }
        #expect(rig.server.files[stored.ref.id]?.data == other)
    }

    @Test func driveKeepingLessThanSentStillFinishes() async throws {
        let rig = Rig(chunk: 8)
        rig.server.keepPerChunk = 3
        let stored = try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in }
        #expect(rig.server.files[stored.ref.id]?.data == Self.bytes)
    }

    @Test func failedChunkAsksTheSessionBeforeSendingMore() async throws {
        let rig = Rig(chunk: 4)
        rig.server.queued = [("/upload/session/", FakeDriveServer.response(503, "backendError"))]
        let stored = try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in }
        #expect(rig.server.files[stored.ref.id]?.data == Self.bytes)
        // Still one session: a passing failure never starts the upload over.
        #expect(rig.server.requests.filter { $0 == "POST /upload/drive/v3/files" }.count == 1)
        #expect(rig.sleeps.all == [1])
    }

    @Test func goneSessionStartsOver() async throws {
        let rig = Rig(chunk: 4)
        let out = try Self.outgoing(Self.bytes)
        rig.sessions.save("https://fake.test/upload/session/expired", for: "\(rig.folder):\(out.sha256!):\(out.size)")
        let stored = try await rig.provider.put(out) { _ in }
        #expect(rig.server.files[stored.ref.id]?.data == Self.bytes)
        #expect(rig.sessions.session(for: "\(rig.folder):\(out.sha256!):\(out.size)") == nil)
    }

    // MARK: - Backoff and errors

    @Test func rateLimitBacksOffExponentially() async throws {
        let rig = Rig()
        rig.server.queued = [("/about", FakeDriveServer.response(403, "userRateLimitExceeded")),
                             ("/about", FakeDriveServer.response(403, "rateLimitExceeded")),
                             ("/about", FakeDriveServer.response(503, "backendError"))]
        _ = try await rig.client.about()
        #expect(rig.sleeps.all == [1, 2, 4])
    }

    @Test func retryAfterIsKeptExactly() async throws {
        let rig = Rig()
        rig.server.queued = [("/about", FakeDriveServer.response(429, "rateLimitExceeded", retryAfter: 7))]
        _ = try await rig.client.about()
        #expect(rig.sleeps.all == [7])
    }

    @Test func backoffCapsAt64Seconds() async throws {
        let rig = Rig(maxRetries: 10)
        rig.server.queued = (0..<8).map { _ in ("/about", FakeDriveServer.response(500, "backendError")) }
        _ = try await rig.client.about()
        #expect(rig.sleeps.all == [1, 2, 4, 8, 16, 32, 64, 64])
    }

    @Test func offlineBacksOffThenWorks() async throws {
        let rig = Rig()
        rig.server.offlineCount = 2
        _ = try await rig.client.about()
        #expect(rig.sleeps.all == [1, 2])
    }

    @Test func dailyCapPausesWithoutSleeping() async throws {
        let rig = Rig()
        rig.server.queued = [("/upload/", FakeDriveServer.response(403, "userUploadLimitExceeded"))]
        await #expect(throws: StorageError.rateLimited(retryAfterSeconds: 86_400)) {
            try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in }
        }
        #expect(rig.sleeps.all.isEmpty)
    }

    @Test func fullDriveIsQuotaExceeded() async throws {
        let rig = Rig()
        rig.server.queued = [("/upload/", FakeDriveServer.response(403, "storageQuotaExceeded"))]
        await #expect(throws: StorageError.quotaExceeded) { try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in } }
        #expect(StorageError.quotaExceeded.errorDescription?.isEmpty == false)
    }

    @Test func expiredTokenRefreshesOnce() async throws {
        let rig = Rig()
        rig.server.expiredTokens = ["test-access-token"]
        _ = try await rig.client.about()
        #expect(rig.server.refreshCount == 1)
        rig.server.expiredTokens = ["test-access-token-1", "test-access-token-2"]
        await #expect(throws: StorageError.authExpired) { try await rig.client.about() }
    }

    @Test func revokedGrantStopsTheRun() async throws {
        let rig = Rig()
        rig.server.tokenError = .authRevoked
        await #expect(throws: StorageError.authRevoked) { try await rig.provider.account() }
        #expect(StorageError.authRevoked.runStopCause == .sessionEnded)
        #expect(DriveClient.error(status: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8), retryAfter: nil) == .authRevoked)
    }

    @Test func errorMapping() {
        func e(_ s: Int, _ r: String) -> StorageError { DriveClient.error(status: s, body: FakeDriveServer.err(r), retryAfter: nil) }
        #expect(e(404, "notFound") == .notFound)
        #expect(e(403, "appNotAuthorizedToFile") == .authRevoked)
        #expect(e(403, "dailyLimitExceeded") == .rateLimited(retryAfterSeconds: 86_400))
        #expect(e(400, "invalid") == .refused)
        #expect(e(502, "badGateway") == .transientServerError)
    }

    @Test func badRequestMidUploadStartsOverOnce() async throws {
        let rig = Rig(chunk: 4)
        rig.server.queued = [("/upload/session/", FakeDriveServer.response(400, "badRequest"))]
        let stored = try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in }
        #expect(rig.server.files[stored.ref.id]?.data == Self.bytes)
        #expect(rig.server.requests.filter { $0 == "POST /upload/drive/v3/files" }.count == 2)
    }

    // MARK: - Library folders (CLOUD_FORMAT §10.1)

    @Test func createLibraryMakesTaggedFoldersAndReadMe() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        let a = try await DriveProvider.createLibrary(rig.client, title: "  Family  ", staging: staging)
        let b = try await DriveProvider.createLibrary(rig.client, title: "", staging: staging)
        let roots = rig.server.files.values.filter { $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.root }
        #expect(roots.count == 1)
        #expect(roots.first?.name == "Lelvo" && roots.first?.color == DriveFormat.folderColor)
        #expect(a.title == "Family" && b.title == "Lelvo Library")
        #expect(DriveFormat.isLibraryId(a.libraryId) && a.libraryId != b.libraryId)
        let folderA = try #require(rig.server.files[a.folderId])
        #expect(folderA.parents == [roots.first!.id])
        #expect(folderA.appProperties == [DriveFormat.Tag.kind: DriveFormat.Tag.library, DriveFormat.Tag.libraryId: a.libraryId])
        let readMe = rig.server.files.values.filter { $0.parents == [a.folderId] && $0.name == DriveFormat.readMeName }
        #expect(readMe.count == 1 && String(decoding: readMe[0].data, as: UTF8.self) == DriveFormat.readMeText)
        #expect(try await DriveProvider.libraries(rig.client).map(\.libraryId) == [a.libraryId, b.libraryId])
    }

    /// EDGE_CASES F2: the network drops after Drive made the folder but before the answer arrived. The create is sent
    /// again and must not make a second folder (rclone: duplicate folders).
    @Test func lostAnswerOnCreateMakesNoDuplicateFolder() async throws {
        let rig = Rig()
        rig.server.loseAnswerOf = ["POST /drive/v3/files", "POST /drive/v3/files"]
        let lib = try await DriveProvider.createLibrary(rig.client, title: "Family", staging: FileManager.default.temporaryDirectory)
        let roots = rig.server.files.values.filter { $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.root }
        let libraries = rig.server.files.values.filter { $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.library }
        #expect(roots.count == 1)
        #expect(libraries.count == 1 && libraries.first?.id == lib.folderId)
        #expect(try await DriveProvider.libraries(rig.client).map(\.libraryId) == [lib.libraryId])
    }

    @Test func renamedOrMovedFoldersStillWork() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        let lib = try await DriveProvider.createLibrary(rig.client, title: "Family", staging: staging)
        let p = DriveProvider(client: rig.client, folderId: lib.folderId, sessions: rig.sessions, hadItems: { true }, forgetSignIn: {})
        try await p.writeHeader(["#cloudgallery-library cg:2;e2e:1"], staging: staging)
        let before = try await p.put(try Self.outgoing(Self.bytes)) { _ in }
        // The user renames both folders, moves the library to the top of My Drive and renames the header file.
        let root = rig.server.files.values.first { $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.root }!.id
        rig.server.edit(root) { $0.name = "Backups" }
        rig.server.edit(lib.folderId) { $0.name = "Our photos"; $0.parents = ["root"] }
        let header = rig.server.files.values.first { $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.header }!.id
        rig.server.edit(header) { $0.name = "renamed.txt" }

        #expect(try await DriveProvider.libraries(rig.client) == [DriveProvider.Library(folderId: lib.folderId, libraryId: lib.libraryId, title: "Our photos", createdTime: lib.createdTime, modifiedTime: lib.modifiedTime)])
        #expect(try await p.title() == "Our photos")
        #expect(try await p.readHeader()?.lines == ["#cloudgallery-library cg:2;e2e:1"])
        let after = try await p.put(try Self.outgoing(Data([9, 9]))) { _ in }
        var listed: [ObjectRef] = []
        var cursor: ListCursor?
        repeat {
            let page = try await p.list(after: cursor, pageSize: 100)
            listed += page.objects.map(\.ref)
            cursor = page.next
        } while cursor != nil
        // Only objects: no header, no read-me.
        #expect(listed == [before.ref, after.ref])
        // A new library goes into the renamed "Lelvo" folder, found by its tag.
        let second = try await DriveProvider.createLibrary(rig.client, title: "Work", staging: staging)
        #expect(rig.server.files[second.folderId]?.parents == [root])
    }

    @Test func librariesWithHeaderCopyReportsValidEncryptedInlineHeader() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        let lib = try await DriveProvider.createLibrary(rig.client, title: "FastList", staging: staging)
        // Before writeHeader, the folder has no inline header copy yet.
        let before = try await DriveProvider.librariesWithHeaderCopy(rig.client)
        #expect(before.count == 1)
        #expect(before.first?.library == lib)
        #expect(before.first?.hasValidEncryptedHeader == false)

        // After writeHeader with a real encrypted header, discovery validates it in a single request.
        let (header, _, _) = try LibraryHeader.newLibrary(passphrase: "correct horse battery staple")
        let lines = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        let p = DriveProvider(client: rig.client, folderId: lib.folderId, sessions: rig.sessions, hadItems: { true }, forgetSignIn: {})
        try await p.writeHeader(lines, staging: staging)

        let after = try await DriveProvider.librariesWithHeaderCopy(rig.client)
        #expect(after.count == 1)
        #expect(after.first?.library == lib)
        #expect(after.first?.hasValidEncryptedHeader == true)
    }

    @Test func libraryInTrashIsNeverWrittenOrReadAsEmpty() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        let lib = try await DriveProvider.createLibrary(rig.client, title: "Family", staging: staging)
        let p = DriveProvider(client: rig.client, folderId: lib.folderId, sessions: rig.sessions, hadItems: { true }, forgetSignIn: {})
        _ = try await p.put(try Self.outgoing(Self.bytes)) { _ in }
        rig.server.edit(lib.folderId) { $0.trashed = true }
        let fresh = DriveProvider(client: rig.client, folderId: lib.folderId, sessions: rig.sessions, hadItems: { true }, forgetSignIn: {})
        // Uploads into a trashed folder would be purged with it: refused before sending.
        await #expect(throws: StorageError.libraryUnavailable) { try await fresh.put(try Self.outgoing(Data([1]))) { _ in } }
        await #expect(throws: StorageError.libraryUnavailable) { try await fresh.list(after: nil, pageSize: 10) }
        await #expect(throws: StorageError.libraryUnavailable) { try await fresh.title() }
        #expect(try await DriveProvider.libraries(rig.client).isEmpty)
        #expect(try await DriveProvider.librariesInTrash(rig.client).map(\.libraryId) == [lib.libraryId])
    }

    @Test func removeLibraryMovesItsFolderToDriveTrash() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        let lib = try await DriveProvider.createLibrary(rig.client, title: "Family", staging: staging)
        let other = try await DriveProvider.createLibrary(rig.client, title: "Work", staging: staging)
        let p = DriveProvider(client: rig.client, folderId: lib.folderId, sessions: rig.sessions, hadItems: { true }, forgetSignIn: {})
        let stored = try await p.put(try Self.outgoing(Self.bytes)) { _ in }
        try await p.removeLibrary()
        // Trashed, not deleted (Q14): the folder and its objects can still be restored from Drive for 30 days.
        #expect(rig.server.files[lib.folderId]?.trashed == true)
        #expect(rig.server.files[stored.ref.id] != nil)
        #expect(try await DriveProvider.libraries(rig.client).map(\.libraryId) == [other.libraryId])
        #expect(try await DriveProvider.librariesInTrash(rig.client).map(\.libraryId) == [lib.libraryId])
        // Only this library's folder: the other one is untouched.
        #expect(rig.server.files[other.folderId]?.trashed == false)
        // Again, and for a folder that no longer exists at all: both succeed.
        try await p.removeLibrary()
        let gone = DriveProvider(client: rig.client, folderId: "no-such-folder", sessions: rig.sessions, hadItems: { true }, forgetSignIn: {})
        try await gone.removeLibrary()
    }

    @Test func quickListingReturnsOnlyNewerObjects() async throws {
        let rig = Rig()
        let old = try await rig.provider.put(try Self.outgoing(Data([1]))) { _ in }
        let mark = try #require(rig.server.files[old.ref.id]?.created)
        let new = try await rig.provider.put(try Self.outgoing(Data([2]))) { _ in }
        let page = try await rig.provider.listCreated(after: mark, cursor: nil, pageSize: 10)
        #expect(page.objects.map(\.ref) == [new.ref])
    }

    @Test func untaggedFoldersAreNotLibraries() async throws {
        let rig = Rig()
        rig.server.add(name: "Lelvo Library", parents: ["root"], mime: DriveClient.folderMime, description: nil, data: Data())
        #expect(try await DriveProvider.libraries(rig.client).isEmpty)
    }

    // MARK: - Listing, reading, deleting

    @Test func emptyListingOfALibraryWithItemsIsAnError() async throws {
        let rig = Rig(hadItems: true)
        await #expect(throws: StorageError.transientServerError) { try await rig.provider.list(after: nil, pageSize: 10) }
    }

    @Test func listingSkipsHeaderAndKeepsOldestFirst() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        try await rig.provider.writeHeader(["cg:2;e2e:1"], staging: staging)
        let a = try await rig.provider.put(try Self.outgoing(Data([1]))) { _ in }
        let b = try await rig.provider.put(try Self.outgoing(Data([2]))) { _ in }
        // The header takes a page slot, so a page can be empty and still have a next cursor.
        var all: [ObjectRef] = []
        var cursor: ListCursor?
        var pages = 0
        repeat {
            let page = try await rig.provider.list(after: cursor, pageSize: 1)
            all += page.objects.map(\.ref)
            cursor = page.next
            pages += 1
        } while cursor != nil
        #expect(all == [a.ref, b.ref])
        #expect(pages == 3)
    }

    @Test func headerRoundTripAndNeverReplaced() async throws {
        let rig = Rig()
        #expect(try await rig.provider.readHeader() == nil)
        try await rig.provider.writeHeader(["#cloudgallery-library cg:2;e2e:1", "cg:2;e2e:1"], staging: FileManager.default.temporaryDirectory)
        #expect(try await rig.provider.readHeader()?.lines == ["#cloudgallery-library cg:2;e2e:1", "cg:2;e2e:1"])
        await #expect(throws: StorageError.refused) {
            try await rig.provider.writeHeader(["cg:1"], staging: FileManager.default.temporaryDirectory)
        }
    }

    // MARK: - F9: deleted in Drive outside Lelvo

    @Test func changesFindFilesDeletedTrashedOrMovedOutsideThisApp() async throws {
        let rig = Rig()
        let start = try #require(try await rig.provider.goneSince(nil))
        #expect(start.gone.isEmpty)
        var refs: [ObjectRef] = []
        for i in 0..<5 { refs.append(try await rig.provider.put(try Self.outgoing(Data([UInt8(i)]))) { _ in }.ref) }
        rig.server.userDeletes(refs[0].id)
        rig.server.userTrashes(refs[1].id)
        rig.server.edit(refs[2].id) { $0.parents = ["root"] }
        try await rig.provider.delete([refs[3]])
        let found = try #require(try await rig.provider.goneSince(start.next))
        #expect(found.gone == Set([refs[0].id, refs[1].id, refs[2].id]))
        // Nothing new since: one call, nothing gone.
        let before = rig.server.requests.count
        let again = try #require(try await rig.provider.goneSince(found.next))
        #expect(again.gone.isEmpty && rig.server.requests.count - before == 1)
        // Trashed, then restored: not gone.
        rig.server.userTrashes(refs[4].id)
        rig.server.edit(refs[4].id) { $0.trashed = false }
        #expect(try await rig.provider.goneSince(again.next)?.gone.isEmpty == true)
    }

    @Test func aForgottenChangeTokenAsksForAFullScan() async throws {
        let rig = Rig()
        rig.server.forgottenChangeTokens = ["7"]
        #expect(try await rig.provider.goneSince("7") == nil)
    }

    // MARK: - F8: many files checked in a few calls

    @Test func manyFilesAreDescribedWithOneListingNotACallEach() async throws {
        let rig = Rig()
        var refs: [ObjectRef] = []
        for i in 0..<120 { refs.append(try await rig.provider.put(try Self.outgoing(Data([UInt8(i), 1, 2]))) { _ in }.ref) }
        let gone = refs[7], alsoGone = refs[80]
        rig.server.userDeletes(gone.id)
        rig.server.userTrashes(alsoGone.id)
        let before = rig.server.requests.count
        let found = try await rig.provider.describeAll(refs)
        let calls = rig.server.requests.count - before
        #expect(calls == 1)
        #expect(found.count == 118 && found[gone] == nil && found[alsoGone] == nil)
        #expect(found[refs[0]] == ObjectInfo(size: 3, sha256: IndexCodec.sha256Hex(Data([0, 1, 2]))))
        let existing = try await rig.provider.exists(refs)
        #expect(rig.server.requests.count - before == 2)
        #expect(existing == Set(refs).subtracting([gone, alsoGone]))
    }

    @Test func fewFilesAreStillAskedOneByOne() async throws {
        let rig = Rig()
        let a = try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in }.ref
        let before = rig.server.requests.count
        #expect(try await rig.provider.describeAll([a]) == [a: ObjectInfo(size: Int64(Self.bytes.count), sha256: IndexCodec.sha256Hex(Self.bytes))])
        #expect(rig.server.requests.count - before == 1)
        #expect(rig.server.requests.last?.hasPrefix("GET /drive/v3/files/") == true)
    }

    // MARK: - F1: the header's second copy (CLOUD_FORMAT §10.1)

    static let headerLines = ["#cloudgallery-library cg:2;e2e:1;a2:2,19456,1;s:QUFB;wk:" + String(repeating: "Qk", count: 40) + ";rk:" + String(repeating: "Q0", count: 40)]

    private func headerFileId(_ rig: Rig) -> String? {
        rig.server.files.values.first { $0.appProperties[DriveFormat.Tag.kind] == DriveFormat.Tag.header && !$0.trashed }?.id
    }

    @Test func libraryStillOpensAfterTheUserDeletesTheHeaderFile() async throws {
        let rig = Rig()
        try await rig.provider.writeHeader(Self.headerLines, staging: FileManager.default.temporaryDirectory)
        #expect(DriveFormat.HeaderCopy.lines(rig.server.files[rig.folder]!.appProperties) == Self.headerLines)
        rig.server.userDeletes(try #require(headerFileId(rig)))
        #expect(try await rig.provider.readHeader()?.lines == Self.headerLines)
        // A header is still there, so nobody may write a new one over it.
        await #expect(throws: StorageError.refused) {
            try await rig.provider.writeHeader(["cg:2;e2e:1;other"], staging: FileManager.default.temporaryDirectory)
        }
    }

    @Test func trashedHeaderFileIsPutBackByAnUnlockedDevice() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        try await rig.provider.writeHeader(Self.headerLines, staging: staging)
        rig.server.userTrashes(try #require(headerFileId(rig)))
        #expect(try await rig.provider.repairHeader(Self.headerLines, staging: staging) == .file)
        #expect(headerFileId(rig) != nil)
        #expect(try await rig.provider.readHeader()?.lines == Self.headerLines)
        // Nothing left to do the second time.
        #expect(try await rig.provider.repairHeader(Self.headerLines, staging: staging) == [])
    }

    @Test func olderLibraryGetsTheCopyOnOpen() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        try await rig.provider.writeHeader(Self.headerLines, staging: staging)
        // A library made before the copy existed.
        for key in DriveFormat.HeaderCopy.tags(Self.headerLines)!.keys { rig.server.userSetsTag(rig.folder, key, nil) }
        #expect(try await rig.provider.repairHeader(Self.headerLines, staging: staging) == .copy)
        #expect(DriveFormat.HeaderCopy.lines(rig.server.files[rig.folder]!.appProperties) == Self.headerLines)
    }

    @Test func repairNeverWritesADifferentHeader() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        try await rig.provider.writeHeader(Self.headerLines, staging: staging)
        let fileId = try #require(headerFileId(rig))
        // The file is there: a device holding other lines changes neither the file nor the copy.
        #expect(try await rig.provider.repairHeader(["cg:2;e2e:1;other"], staging: staging) == [])
        #expect(rig.server.files[fileId] != nil)
        #expect(try await rig.provider.readHeader()?.lines == Self.headerLines)
        // The file is gone and the copy holds another header: keep out.
        let rig2 = Rig()
        try await rig2.provider.writeHeader(Self.headerLines, staging: staging)
        rig2.server.userDeletes(try #require(headerFileId(rig2)))
        #expect(try await rig2.provider.repairHeader(["cg:2;e2e:1;other"], staging: staging) == [])
        #expect(headerFileId(rig2) == nil)
        #expect(try await rig2.provider.readHeader()?.lines == Self.headerLines)
    }

    /// A device rebuilds the header text with a new random decoy line each time; that is still the same header.
    @Test func repairWorksWithARealHeaderAndPutsBackTheSameText() async throws {
        let rig = Rig()
        let staging = FileManager.default.temporaryDirectory
        let cheap = Argon2id.Parameters(iterations: 1, memoryKiB: Argon2id.Parameters.minimumMemoryKiB)
        let (header, _, _) = try LibraryHeader.newLibrary(passphrase: "made up", argon: cheap)
        let written = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        try await rig.provider.writeHeader(written, staging: staging)
        rig.server.userDeletes(try #require(headerFileId(rig)))
        let held = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        #expect(held != written)
        #expect(try await rig.provider.repairHeader(held, staging: staging) == .file)
        let fileId = try #require(headerFileId(rig))
        #expect(DriveFormat.headerLines(rig.server.files[fileId]!.data) == written)
    }

    @Test func editedCopyIsNotReadAsAHeader() async throws {
        let rig = Rig()
        try await rig.provider.writeHeader(Self.headerLines, staging: FileManager.default.temporaryDirectory)
        rig.server.userDeletes(try #require(headerFileId(rig)))
        rig.server.userSetsTag(rig.folder, DriveFormat.HeaderCopy.key(1), "changed")
        #expect(try await rig.provider.readHeader() == nil)
    }

    @Test func downloadComesDownInRanges() async throws {
        let rig = Rig(chunk: 4)
        let data = Data((0..<100).map { UInt8($0) })
        let stored = try await rig.provider.put(try Self.outgoing(data)) { _ in }
        let to = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try await rig.provider.download(stored.ref, to: to) { _ in }
        #expect(try Data(contentsOf: to) == data)
        #expect(try await rig.provider.read(stored.ref, range: 3..<9, priority: 1) == data.subdata(in: 3..<9))
    }

    @Test func deleteIsIdempotentAndDescribeSaysGone() async throws {
        let rig = Rig()
        let s = try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in }
        #expect(try await rig.provider.describe(s.ref) == ObjectInfo(size: 23, sha256: IndexCodec.sha256Hex(Self.bytes)))
        try await rig.provider.delete([s.ref])
        try await rig.provider.delete([s.ref])
        #expect(try await rig.provider.describe(s.ref) == nil)
        #expect(try await rig.provider.exists([s.ref]).isEmpty)
        // A Telegram ref is never touched by a Drive provider.
        try await rig.provider.delete([.telegram(5)])
    }

    @Test func describeThrowsWhenDriveCannotSay() async throws {
        let rig = Rig(maxRetries: 0)
        let s = try await rig.provider.put(try Self.outgoing(Self.bytes)) { _ in }
        rig.server.queued = [("/drive/v3/files/", FakeDriveServer.response(500, "backendError"))]
        await #expect(throws: StorageError.transientServerError) { try await rig.provider.describe(s.ref) }
    }

    @Test func accountAndClock() async throws {
        let rig = Rig()
        let account = try await rig.provider.account()
        #expect(account == AccountSummary(displayName: "Test User", freeBytes: 10_000_000_000))
        let t = await rig.provider.serverTime(timeout: 5)
        #expect(t != nil && t! > Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test func parallelUploadsCapped() async throws {
        let rig = Rig()
        #expect(rig.provider.limits.parallelUploads == 4)
    }

    @Test func smallFilesUseSingleRequestMultipartUpload() async throws {
        let rig = Rig(chunk: DriveClient.chunkSize)
        let out = try Self.outgoing(Self.bytes)
        let stored = try await rig.provider.put(out) { _ in }
        #expect(rig.server.files[stored.ref.id]?.data == Self.bytes)
        #expect(rig.server.requests.filter { $0 == "POST /upload/drive/v3/files" }.count == 1)
        #expect(rig.server.requests.filter { $0.hasPrefix("PUT /upload/session/") }.isEmpty)
    }

    @Test func writeInitialHeaderAndFastDiscoveryMinimizeRoundTrips() async throws {
        let rig = Rig(chunk: DriveClient.chunkSize)
        let staging = FileManager.default.temporaryDirectory
        let lib = try await DriveProvider.createLibrary(rig.client, title: "FastCreate", staging: staging, writeReadMe: false)
        // Only one generateIds pool call was needed across root + library folder creation.
        #expect(rig.server.requests.filter { $0 == "GET /drive/v3/files/generateIds" }.count == 1)

        let p = DriveProvider(client: rig.client, folderId: lib.folderId, sessions: InMemoryDriveUploadSessions(),
                              hadItems: { false }, forgetSignIn: {})
        let (header, _, _) = try LibraryHeader.newLibrary(passphrase: "correct horse battery staple",
                                                          argon: .init(iterations: 1, memoryKiB: 19 * 1024, parallelism: 1))
        let lines = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
        rig.server.requests.removeAll()
        try await p.writeInitialHeader(lines, staging: staging)
        // Initial header write skips ensureFolderUsable() and readHeader(): only upload + PATCH appProperties.
        #expect(rig.server.requests.filter { $0.hasPrefix("GET /drive/v3/files") }.isEmpty)
        #expect(rig.server.requests.filter { $0 == "POST /upload/drive/v3/files" }.count == 1)
        #expect(rig.server.requests.filter { $0.hasPrefix("PATCH /drive/v3/files/") }.count == 1)

        let discovered = try await DriveProvider.librariesWithDiscoveryInfo(rig.client)
        #expect(discovered.count == 1)
        #expect(discovered.first?.header?.encrypted == true)

        // An empty/incomplete folder checked with knownAppProperties makes only 1 header query and never re-fetches the folder.
        let orphan = try await DriveProvider.createLibrary(rig.client, title: "Orphan", staging: staging, writeReadMe: false)
        let orphanProvider = DriveProvider(client: rig.client, folderId: orphan.folderId, sessions: InMemoryDriveUploadSessions(),
                                           hadItems: { false }, forgetSignIn: {})
        rig.server.requests.removeAll()
        #expect(try await orphanProvider.readHeader(knownAppProperties: [:]) == nil)
        #expect(rig.server.requests.count == 1)
        #expect(rig.server.requests.first == "GET /drive/v3/files")
    }

    @Test func redactsGoogleSecrets() {
        let line = "token ya29.a0AfH6SMBx-abc_def refresh 1//0gAbCdEfGhIjKlMn code 4/0AY0e-g7abcdefghij session https://x/upload?upload_id=ADPycdv_123"
        let out = Redactor.redact(line)
        #expect(!out.contains("ya29.a0"))
        #expect(!out.contains("1//0gAb"))
        #expect(!out.contains("4/0AY0e"))
        #expect(!out.contains("ADPycdv"))
    }
}

@Suite struct GoogleOAuthTests {
    let oauth = GoogleOAuth(clientId: "123-abc.apps.googleusercontent.com")!

    @Test func clientIdShapeAndRedirect() {
        #expect(GoogleOAuth(clientId: "") == nil)
        #expect(GoogleOAuth(clientId: "not-a-client") == nil)
        #expect(oauth.callbackScheme == "com.googleusercontent.apps.123-abc")
        #expect(oauth.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2redirect")
    }

    @Test func authorizationURLUsesPKCEAndDriveFileOnly() throws {
        let a = oauth.start()
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: a.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["code_challenge"] == GoogleOAuth.challenge(a.verifier))
        #expect(items["scope"] == "https://www.googleapis.com/auth/drive.file")
        #expect(items["state"] == a.state)
        #expect(items["client_secret"] == nil)
        // RFC 7636 test vector.
        #expect(GoogleOAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func callbackChecks() throws {
        let a = oauth.start()
        let scope = "https://www.googleapis.com/auth/drive.file"
        func cb(_ q: String) -> URL { URL(string: "\(oauth.redirectURI)?\(q)")! }
        let encoded = scope.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        #expect(try oauth.code(from: cb("state=\(a.state)&code=4/abc&scope=\(encoded)"), for: a) == "4/abc")
        #expect(throws: GoogleOAuth.SignInError.denied) { try oauth.code(from: cb("state=other&code=4/abc"), for: a) }
        #expect(throws: GoogleOAuth.SignInError.denied) { try oauth.code(from: cb("state=\(a.state)&error=access_denied"), for: a) }
        #expect(throws: GoogleOAuth.SignInError.denied) {
            try oauth.code(from: cb("state=\(a.state)&code=4/abc&scope=email"), for: a)
        }
    }

    @Test func tokenAnswers() throws {
        let now = Date(timeIntervalSince1970: 0)
        let ok = DriveHTTPResponse(status: 200, body: Data(#"{"access_token":"ya29.x","expires_in":3600,"refresh_token":"1//r"}"#.utf8))
        let t = try GoogleOAuth.tokens(ok, keepRefresh: nil, now: now)
        #expect(t == GoogleOAuth.Tokens(access: "ya29.x", refresh: "1//r", expires: now.addingTimeInterval(3480)))
        let noRefresh = DriveHTTPResponse(status: 200, body: Data(#"{"access_token":"ya29.y","expires_in":3600}"#.utf8))
        #expect(try GoogleOAuth.tokens(noRefresh, keepRefresh: "1//old", now: now).refresh == "1//old")
        let gone = DriveHTTPResponse(status: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8))
        #expect(throws: StorageError.authRevoked) { try GoogleOAuth.tokens(gone, keepRefresh: nil, now: now) }
        let down = DriveHTTPResponse(status: 503, body: Data())
        #expect(throws: StorageError.transientServerError) { try GoogleOAuth.tokens(down, keepRefresh: nil, now: now) }
    }

    /// EDGE_CASES F4: a hotel or airport Wi-Fi login page answers in Google's place. That is "offline", never "signed out".
    @Test func captivePortalIsOfflineNotSignedOut() throws {
        let now = Date(timeIntervalSince1970: 0)
        let portal = DriveHTTPResponse(status: 200, body: Data("<html><body>Accept the terms</body></html>".utf8))
        #expect(throws: StorageError.networkUnavailable) { try GoogleOAuth.tokens(portal, keepRefresh: nil, now: now) }
        let redirected = DriveHTTPResponse(status: 403, body: Data("<html>Blocked</html>".utf8))
        #expect(throws: StorageError.networkUnavailable) { try GoogleOAuth.tokens(redirected, keepRefresh: nil, now: now) }
        let empty = DriveHTTPResponse(status: 200, body: Data())
        #expect(throws: StorageError.networkUnavailable) { try GoogleOAuth.tokens(empty, keepRefresh: nil, now: now) }
        // Google's own JSON error still means the sign-in is wrong.
        let bad = DriveHTTPResponse(status: 400, body: Data(#"{"error":"invalid_client"}"#.utf8))
        #expect(throws: StorageError.authExpired) { try GoogleOAuth.tokens(bad, keepRefresh: nil, now: now) }
    }

    final class TokenServer: DriveTransport, @unchecked Sendable {
        private let lock = NSLock()
        var calls = 0
        func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
            try await Task.sleep(nanoseconds: 20_000_000)
            let n = lock.withLock { calls += 1; return calls }
            return DriveHTTPResponse(status: 200, body: Data(#"{"access_token":"ya29.t\#(n)","expires_in":3600}"#.utf8))
        }
    }

    @Test func oneRefreshForManyCallers() async throws {
        let server = TokenServer()
        let source = GoogleTokenSource(oauth: oauth, transport: server, loadRefresh: { "1//saved" }, saveRefresh: { _ in })
        let tokens = try await withThrowingTaskGroup(of: String.self) { g in
            for _ in 0..<5 { g.addTask { try await source.accessToken(forceRefresh: false) } }
            return try await g.reduce(into: [String]()) { $0.append($1) }
        }
        #expect(Set(tokens) == ["ya29.t1"])
        #expect(server.calls == 1)
    }

    /// EDGE_CASES F5: before the first unlock after a restart the Keychain can't be read. That is a wait, never a
    /// sign-out (which would stop the backup and ask the user to sign in again for nothing).
    @Test func unreadableKeychainIsAWaitNotASignOut() async {
        struct Locked: Error {}
        let source = GoogleTokenSource(oauth: oauth, transport: TokenServer(), loadRefresh: { throw Locked() }, saveRefresh: { _ in })
        await #expect(throws: StorageError.transientServerError) { try await source.accessToken(forceRefresh: false) }
        #expect(StorageError.transientServerError.runStopCause == nil)
    }

    @Test func noRefreshTokenMeansSignedOut() async {
        let source = GoogleTokenSource(oauth: oauth, transport: TokenServer(), loadRefresh: { nil }, saveRefresh: { _ in })
        await #expect(throws: StorageError.authExpired) { try await source.accessToken(forceRefresh: false) }
    }
}

/// Lets `sessionPuts` chunk uploads through, then fails every call like an app that was killed.
final class KillAfter: DriveTransport, @unchecked Sendable {
    let inner: FakeDriveServer
    private var left: Int
    private let lock = NSLock()
    init(_ inner: FakeDriveServer, sessionPuts: Int) { self.inner = inner; left = sessionPuts }
    func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
        let isPut = request.httpMethod == "PUT"
        let dead: Bool = lock.withLock {
            if isPut { if left == 0 { return true }; left -= 1 }
            return false
        }
        if dead { throw CancellationError() }
        return try await inner.send(request, body: body)
    }
}

/// EDGE_CASES F7: the real transport against a server that ignores `Range` and sends the whole file in pieces.
@Suite(.serialized) struct DriveRangeTransportTests {
    final class WholeFileServer: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var file = Data()
        nonisolated(unsafe) static var status = 200
        nonisolated(unsafe) static var piecesSent = 0
        static let piece = 1_000
        private let stopped = NSLock()
        private var isStopped = false

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global().async { [self] in
                var at = 0
                while at < Self.file.count {
                    if stopped.withLock({ isStopped }) { return }
                    let end = min(at + Self.piece, Self.file.count)
                    client?.urlProtocol(self, didLoad: Self.file.subdata(in: at..<end))
                    Self.piecesSent += 1
                    at = end
                    Thread.sleep(forTimeInterval: 0.01)
                }
                client?.urlProtocolDidFinishLoading(self)
            }
        }

        override func stopLoading() { stopped.withLock { isStopped = true } }
    }

    func transport() -> URLSessionDriveTransport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WholeFileServer.self]
        return URLSessionDriveTransport(configuration: config)
    }

    @Test func wholeFileAnswerKeepsOnlyTheRangeAndStopsEarly() async throws {
        WholeFileServer.file = Data((0..<100_000).map { UInt8($0 % 251) })
        WholeFileServer.status = 200
        WholeFileServer.piecesSent = 0
        let r = try await transport().receive(URLRequest(url: URL(string: "https://fake.test/f")!), keeping: 1_500..<4_200)
        #expect(r.status == 200)
        #expect(r.body == WholeFileServer.file.subdata(in: 1_500..<4_200))
        // 100 pieces in the file; the range ends in the 5th. A few more may be in flight when the task is cancelled.
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(WholeFileServer.piecesSent < 20)
    }

    @Test func rangeBeyondTheFileComesBackShort() async throws {
        WholeFileServer.file = Data(repeating: 7, count: 2_500)
        WholeFileServer.status = 200
        let r = try await transport().receive(URLRequest(url: URL(string: "https://fake.test/f")!), keeping: 2_000..<3_000)
        #expect(r.body.count == 500)
    }

    @Test func partialAnswerIsKeptAsSent() async throws {
        WholeFileServer.file = Data(repeating: 3, count: 1_200)
        WholeFileServer.status = 206
        let r = try await transport().receive(URLRequest(url: URL(string: "https://fake.test/f")!), keeping: 5_000..<6_200)
        #expect(r.status == 206 && r.body.count == 1_200)
    }

    @Test func driveReadForwardsHTTPPriorityToTransport() async throws {
        #expect(DriveProvider.taskPriority(for: 32) > DriveProvider.taskPriority(for: 20))
        #expect(DriveProvider.taskPriority(for: 20) > DriveProvider.taskPriority(for: 16))
        #expect(DriveProvider.taskPriority(for: 16) > DriveProvider.taskPriority(for: 8))

        final class PriorityProbe: DriveTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var seen: [Float] = []
            var priorities: [Float] { lock.withLock { seen } }
            func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
                DriveHTTPResponse(status: 200, body: Data())
            }
            func receive(_ request: URLRequest, keeping range: Range<Int64>) async throws -> DriveHTTPResponse {
                DriveHTTPResponse(status: 206, body: Data(repeating: 9, count: Int(range.count)))
            }
            func receive(_ request: URLRequest, keeping range: Range<Int64>, priority: Float) async throws -> DriveHTTPResponse {
                lock.withLock { seen.append(priority) }
                return DriveHTTPResponse(status: 206, body: Data(repeating: 9, count: Int(range.count)))
            }
        }
        final class StaticToken: DriveTokenSource, @unchecked Sendable {
            func accessToken(forceRefresh: Bool) async throws -> String { "tok" }
        }
        let probe = PriorityProbe()
        let client = DriveClient(transport: probe, tokens: StaticToken())
        let provider = DriveProvider(client: client, folderId: "folder-1", sessions: InMemoryDriveUploadSessions(),
                                     hadItems: { false }, forgetSignIn: {})
        _ = try await provider.read(ObjectRef(provider: .drive, id: "file-1"), range: 0..<16, priority: 32)
        _ = try await provider.read(ObjectRef(provider: .drive, id: "file-1"), range: 0..<16, priority: 8)
        #expect(probe.priorities == [0.95, 0.20])
    }
}
