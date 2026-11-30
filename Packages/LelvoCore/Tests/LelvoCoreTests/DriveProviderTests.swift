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
            provider = DriveProvider(client: client, folderId: folder, sessions: sessions, hadItems: { hadItems }, forgetSignIn: {})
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

        #expect(try await DriveProvider.libraries(rig.client) == [DriveProvider.Library(folderId: lib.folderId, libraryId: lib.libraryId, title: "Our photos")])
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
        #expect(rig.provider.limits.parallelUploads == 2)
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
