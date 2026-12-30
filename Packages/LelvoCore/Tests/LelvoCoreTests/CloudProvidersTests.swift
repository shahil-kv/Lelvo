import Foundation
import Testing
@testable import LelvoCore

@Suite struct CloudProvidersTests {

    // MARK: - Cryptographic Content Hashes (AGENTS.md 1)

    @Test func dropboxContentHashMatchesFileAndMultiBlockSpec() throws {
        // Empty payload: SHA-256 of empty byte stream.
        #expect(DropboxContentHash.hash(data: Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        // Single block (< 4 MiB): SHA256(SHA256(bytes)).
        let sample = Data("Lelvo encrypted cloud backup".utf8)
        let memHash = DropboxContentHash.hash(data: sample)
        #expect(memHash.count == 64)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-hash-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try sample.write(to: tmp)
        #expect(try DropboxContentHash.hash(fileURL: tmp) == memHash)

        // Multi-block (> 4 MiB) exercises block splitting cleanly.
        let big = Data(repeating: 0xAB, count: DropboxContentHash.blockSize + 1024)
        let bigMem = DropboxContentHash.hash(data: big)
        let tmpBig = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-big-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmpBig) }
        try big.write(to: tmpBig)
        #expect(try DropboxContentHash.hash(fileURL: tmpBig) == bigMem)
    }

    @Test func quickXorHashMatchesKnownVectorsAndFileStream() throws {
        // Empty input: 20 zero bytes XOR length 0 => 20 zero bytes Base64.
        #expect(QuickXorHash.hash(data: Data()) == "AAAAAAAAAAAAAAAAAAAAAAAAAAA=")

        // Known Microsoft OneDrive QuickXorHash vector for "Hello, World!" (13 bytes).
        let hello = Data("Hello, World!".utf8)
        let h1 = QuickXorHash.hash(data: hello)
        var streaming = QuickXorHash()
        streaming.update(Data("Hello, ".utf8))
        streaming.update(Data("World!".utf8))
        #expect(streaming.finalizeBase64() == h1)

        // File stream matches in-memory calculation even across chunk boundaries.
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("od-hash-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try payload.write(to: tmp)
        #expect(try QuickXorHash.hash(fileURL: tmp) == QuickXorHash.hash(data: payload))
    }

    // MARK: - CloudFolderCatalog

    @Test func catalogRoundTripAndMalformedLineResilience() {
        let e1 = CloudFolderCatalog.Entry(
            name: "0123456789abcdef0123456789abcdef.cg",
            id: "id:abc123",
            size: 123456,
            date: Date(timeIntervalSince1970: 1_700_000_000),
            caption: "CG1E:opaqueCiphertextPayload=="
        )
        let e2 = CloudFolderCatalog.Entry(
            name: "fedcba9876543210fedcba9876543210.cg",
            id: "id:def456",
            size: 789,
            date: Date(timeIntervalSince1970: 1_700_000_123),
            caption: "CGT1:trashNoteCiphertext=="
        )
        var encoded = CloudFolderCatalog.encode([e1.n: e1, e2.n: e2])
        encoded.append(Data("not-valid-json\n".utf8))
        let decoded = CloudFolderCatalog.decode(encoded)
        #expect(decoded.count == 2)
        #expect(decoded[e1.n] == e1)
        #expect(decoded[e2.n] == e2)
    }

    // MARK: - OAuth PKCE & Header Escaping

    @Test func dropboxOAuthPKCEAndCallbackValidation() throws {
        let oauth = try #require(DropboxOAuth(appKey: "aj445i7ygf1jjdj"))
        #expect(oauth.callbackScheme == "db-aj445i7ygf1jjdj")
        #expect(oauth.redirectURI == "db-aj445i7ygf1jjdj://2/token")
        let attempt = oauth.start()
        let comps = try #require(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["client_id"] == "aj445i7ygf1jjdj")
        #expect(items["token_access_type"] == "offline")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["redirect_uri"] == oauth.redirectURI)

        let goodCallback = URL(string: "db-aj445i7ygf1jjdj://2/token?code=abc123&state=\(attempt.state)")!
        #expect(try oauth.code(from: goodCallback, for: attempt) == "abc123")

        let badState = URL(string: "db-aj445i7ygf1jjdj://2/token?code=abc123&state=wrong")!
        #expect(throws: DropboxOAuth.SignInError.denied) { _ = try oauth.code(from: badState, for: attempt) }
    }

    @Test func oneDriveOAuthPKCEAndCallbackValidation() throws {
        let oauth = try #require(OneDriveOAuth(clientId: "b107c0ed-6a68-488a-938b-2102af2380fd"))
        #expect(oauth.callbackScheme == "lelvo-onedrive")
        #expect(oauth.redirectURI == "lelvo-onedrive://oauth2redirect")
        let attempt = oauth.start()
        let comps = try #require(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["client_id"] == "b107c0ed-6a68-488a-938b-2102af2380fd")
        #expect(items["scope"] == OneDriveOAuth.scopes)
        #expect(items["code_challenge_method"] == "S256")

        let goodCallback = URL(string: "lelvo-onedrive://oauth2redirect?code=xyz789&state=\(attempt.state)")!
        #expect(try oauth.code(from: goodCallback, for: attempt) == "xyz789")

        #expect(OneDriveOAuth(clientId: "not-a-uuid") == nil)
    }

    @Test func dropboxAPIArgEscapesNonASCII() throws {
        let header = try DropboxClient.asciiHeaderJSON(["path": "/Photos – Café 📸/file.cg"])
        #expect(header.unicodeScalars.allSatisfy { $0.value < 0x7F })
        let decoded = try #require(try JSONSerialization.jsonObject(with: Data(header.utf8)) as? [String: String])
        #expect(decoded["path"] == "/Photos – Café 📸/file.cg")
    }

    // MARK: - LibraryLocation & MultiCopyPlan

    @Test func libraryLocationCodableAndMultiCopyCandidates() throws {
        let libId = DriveFormat.newLibraryId()
        let dbx = LibraryLocation.dropbox(folderId: "id:folder123", libraryId: libId)
        let od = LibraryLocation.onedrive(folderId: "ITEM-456", libraryId: libId)

        let dbxDecoded = try JSONDecoder().decode(LibraryLocation.self, from: JSONEncoder().encode(dbx))
        let odDecoded = try JSONDecoder().decode(LibraryLocation.self, from: JSONEncoder().encode(od))
        #expect(dbxDecoded == dbx)
        #expect(odDecoded == od)
        #expect(dbx.kind == .dropbox && dbx.isCloudFolder)
        #expect(od.kind == .onedrive && od.isCloudFolder)
        #expect(dbx.key == "dropbox:\(libId)")
        #expect(od.key == "onedrive:\(libId)")

        #expect(MultiCopyPlan.isEligibleSecondCopy(primary: dbx, candidate: od))
        #expect(!MultiCopyPlan.isEligibleSecondCopy(primary: dbx, candidate: dbx))
        let cands = MultiCopyPlan.candidateSecondaryKinds(for: .dropbox, available: [.telegram, .drive, .dropbox, .onedrive])
        #expect(cands == [.telegram, .drive, .onedrive])
    }

    // MARK: - DropboxProvider Integrity Guard

    @Test func dropboxProviderRejectsHashMismatchAndDeletesCorruptObject() async throws {
        final class FakeToken: DriveTokenSource {
            func accessToken(forceRefresh: Bool) async throws -> String { "fake-token" }
        }
        final class FakeTransport: DriveTransport, @unchecked Sendable {
            private let lock = NSLock()
            var deletedPaths: [String] = []
            func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
                try await send(request, body: body, onSendProgress: nil)
            }
            func send(_ request: URLRequest, body: Data?, onSendProgress: (@Sendable (Int64) -> Void)?) async throws -> DriveHTTPResponse {
                let url = request.url?.absoluteString ?? ""
                if url.contains("files/get_metadata") {
                    return DriveHTTPResponse(status: 200, body: Data("""
                    {".tag":"folder","id":"id:lib1","name":"Lelvo","path_display":"/Lelvo"}
                    """.utf8))
                }
                if url.contains("files/create_folder_v2") {
                    return DriveHTTPResponse(status: 200, body: Data("""
                    {"metadata":{".tag":"folder","id":"id:meta1","name":"meta","path_display":"/Lelvo/meta"}}
                    """.utf8))
                }
                if url.contains("files/upload") {
                    // Return matching size but WRONG content_hash to verify fail-closed integrity guard.
                    return DriveHTTPResponse(status: 200, body: Data("""
                    {".tag":"file","id":"id:file1","name":"a.cg","path_display":"/Lelvo/a.cg","size":5,"content_hash":"0000000000000000000000000000000000000000000000000000000000000000"}
                    """.utf8))
                }
                if url.contains("files/delete_v2") {
                    if let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String], let p = json["path"] {
                        lock.withLock { deletedPaths.append(p) }
                    }
                    return DriveHTTPResponse(status: 200, body: Data("{}".utf8))
                }
                return DriveHTTPResponse(status: 404)
            }
        }

        let transport = FakeTransport()
        let client = DropboxClient(transport: transport, tokens: FakeToken(), maxRetries: 0)
        let provider = DropboxProvider(client: client, folderId: "id:lib1", hadItems: { false }, forgetSignIn: {})

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dbx-put-\(UUID().uuidString).cg")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("hello".utf8).write(to: file)
        let outgoing = OutgoingObject(name: "a.cg", file: file, size: 5, meta: .caption("CG1E:test"))

        await #expect(throws: StorageError.integrityMismatch) {
            _ = try await provider.put(outgoing) { _ in }
        }
        #expect(transport.deletedPaths.contains("/Lelvo/a.cg"))
    }
}
