import Foundation
import Testing
import LelvoCore

@Suite struct StorageProviderTests {
    func tempFile(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString).bin")
        try Data(bytes).write(to: url)
        return url
    }

    func object(_ url: URL, size: Int64, sha: String? = nil) -> OutgoingObject {
        OutgoingObject(name: "0123456789abcdef0123456789abcdef.cg", file: url, size: size, meta: .caption("CG1E:AAAA"), sha256: sha)
    }

    @Test func putListReadDeleteRoundTrip() async throws {
        let p = FakeStorageProvider()
        let url = try tempFile(Array(0..<100))
        let sent = object(url, size: 100)
        let stored = try await p.put(sent) { _ in }
        #expect(StorageConfirmation.confirms(stored, sent: sent))
        #expect(stored.ref.provider == .drive)
        #expect(stored.meta == .caption("CG1E:AAAA"))

        let page = try await p.list(after: nil, pageSize: 10)
        #expect(page.objects.map(\.ref) == [stored.ref])
        #expect(page.next == nil)
        #expect(try await p.read(stored.ref, range: 10..<14, priority: 32) == Data([10, 11, 12, 13]))

        try await p.delete([stored.ref])
        // Deleting again is not an error (CONTRACTS.md §1).
        try await p.delete([stored.ref])
        #expect(try await p.exists([stored.ref]).isEmpty)
        await #expect(throws: StorageError.notFound) { try await p.read(stored.ref, range: 0..<1, priority: 32) }
    }

    @Test func shortStoreIsNeverConfirmed() async throws {
        let p = FakeStorageProvider()
        await p.setTruncateNextPut(1)
        let sent = object(try tempFile(Array(repeating: 7, count: 50)), size: 50)
        let stored = try await p.put(sent) { _ in }
        #expect(stored.size == 49)
        #expect(!StorageConfirmation.confirms(stored, sent: sent))
    }

    @Test func checksumMustMatchWhenBothKnowIt() {
        let ref = ObjectRef(provider: .drive, id: "1")
        let sent = OutgoingObject(name: "x.cg", file: URL(fileURLWithPath: "/dev/null"), size: 4, meta: .caption("CG1E:"), sha256: "ABCD")
        func stored(_ sha: String?) -> StoredObject {
            StoredObject(ref: ref, size: 4, sha256: sha, date: .distantPast, meta: .caption("CG1E:"))
        }
        #expect(StorageConfirmation.confirms(stored("abcd"), sent: sent))
        #expect(!StorageConfirmation.confirms(stored("abce"), sent: sent))
        // Telegram reports no checksum: size alone decides.
        #expect(StorageConfirmation.confirms(stored(nil), sent: sent))
    }

    @Test func listPagesThroughEverything() async throws {
        let p = FakeStorageProvider()
        for i in 0..<5 { _ = try await p.put(object(try tempFile([UInt8(i)]), size: 1)) { _ in } }
        var seen: [String] = []
        var cursor: ListCursor?
        repeat {
            let page = try await p.list(after: cursor, pageSize: 2)
            seen += page.objects.map(\.ref.id)
            cursor = page.next
        } while cursor != nil
        #expect(seen == ["1", "2", "3", "4", "5"])
    }

    @Test func retryableErrors() {
        #expect(StorageError.rateLimited(retryAfterSeconds: 30).isRetryable)
        #expect(StorageError.networkUnavailable.isRetryable)
        #expect(StorageError.transientServerError.isRetryable)
        #expect(!StorageError.quotaExceeded.isRetryable)
        #expect(!StorageError.integrityMismatch.isRetryable)
        #expect(!StorageError.authRevoked.isRetryable)
    }

    @Test func telegramKindsMapToCanonicalErrors() {
        #expect(StorageError(telegram: .floodWait(seconds: 42)) == .rateLimited(retryAfterSeconds: 42))
        #expect(StorageError(telegram: .floodWait(seconds: 0)) == .rateLimited(retryAfterSeconds: 1))
        #expect(StorageError(telegram: .transient) == .transientServerError)
        #expect(StorageError(telegram: .auth) == .authExpired)
        #expect(StorageError(telegram: .permanent) == .refused)
        #expect(!StorageError.refused.isRetryable)
    }

    @Test func storageErrorsReadAsTelegramKinds() {
        // Round trip: a FLOOD_WAIT that went through the provider is still held for exactly as long.
        #expect(StorageError(telegram: .floodWait(seconds: 42)).telegramKind == .floodWait(seconds: 42))
        #expect(StorageError.transientServerError.telegramKind == .transient)
        #expect(StorageError.networkUnavailable.telegramKind == .transient)
        #expect(StorageError.authRevoked.telegramKind == .auth)
        #expect(StorageError.noLibrary.telegramKind == .permanent)
        #expect(StorageError.notFound.telegramKind == .permanent)
    }

    @Test func stopCauses() {
        #expect(StorageError.authRevoked.runStopCause == .sessionEnded)
        #expect(StorageError.authExpired.runStopCause == .sessionEnded)
        #expect(StorageError.libraryUnavailable.runStopCause == .channelUnavailable)
        // After a library switch: the switch stops the run, not a library problem.
        #expect(StorageError.noLibrary.runStopCause == nil)
        #expect(StorageError.rateLimited(retryAfterSeconds: 5).runStopCause == nil)
        // A full Drive stops the run; nothing on the device is touched.
        #expect(StorageError.quotaExceeded.runStopCause == .storageFull)
    }

    @Test func telegramRefs() {
        #expect(ObjectRef.telegram(4096) == ObjectRef(provider: .telegram, id: "4096"))
        #expect(ObjectRef.telegram(4096).telegramMessageId == 4096)
        #expect(ObjectRef(provider: .drive, id: "4096").telegramMessageId == nil)
    }

    @Test func errorsReachTheCaller() async throws {
        let p = FakeStorageProvider()
        await p.setFailNext(.rateLimited(retryAfterSeconds: 12))
        await #expect(throws: StorageError.rateLimited(retryAfterSeconds: 12)) { try await p.title() }
        #expect(try await p.title() == "Lelvo Library")
    }

    @Test func refsRoundTripAsJSON() throws {
        let ref = ObjectRef(provider: .telegram, id: "4096")
        let data = try JSONEncoder().encode(ref)
        #expect(String(decoding: data, as: UTF8.self).contains("\"telegram\""))
        #expect(try JSONDecoder().decode(ObjectRef.self, from: data) == ref)
    }
}

/// Runs docs/test-vectors/provider-conformance.json. Android runs the same file and must get the same results (D-003).
@Suite struct StorageConformanceTests {
    struct Vectors: Decodable {
        let v: Int
        let scenarios: [ProviderConformance.Scenario]
        let confirmation: [Confirmation]
        let retry: [Retry]
    }
    struct Confirmation: Decodable { let sentSize, storedSize: Int64; let sentSha, storedSha: String?; let expect: Bool }
    struct Retry: Decodable { let error: String; let retryAfter: Int?; let attempt: Int; let jitter: Double; let expectSeconds: Double? }

    static let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/test-vectors/provider-conformance.json")

    static func load() throws -> Vectors { try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url)) }

    func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! })
    }
    func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    func error(_ name: String, retryAfter: Int?) -> StorageError {
        switch name {
        case "authExpired": .authExpired
        case "authRevoked": .authRevoked
        case "quotaExceeded": .quotaExceeded
        case "rateLimited": .rateLimited(retryAfterSeconds: retryAfter ?? 0)
        case "networkUnavailable": .networkUnavailable
        case "transientServerError": .transientServerError
        case "integrityMismatch": .integrityMismatch
        case "notFound": .notFound
        case "refused": .refused
        case "noLibrary": .noLibrary
        case "libraryUnavailable": .libraryUnavailable
        default: .cancelled
        }
    }

    @Test func fileIsVersionOne() throws { #expect(try Self.load().v == 1) }

    @Test func scenarios() async throws {
        for scenario in try Self.load().scenarios {
            let fake = FakeStorageProvider()
            try await play(scenario, on: fake) { await fake.setTruncateNextPut($0) }
        }
    }

    /// Plays one scenario with the shared player; real providers run the same one in Debug (task 3.4).
    func play(_ scenario: ProviderConformance.Scenario, on p: any StorageProvider,
              truncateNextPut: (Int64) async -> Void) async throws {
        let failures = try await ProviderConformance.play(scenario, on: p, scratch: FileManager.default.temporaryDirectory,
                                                          truncateNextPut: truncateNextPut)
        #expect(failures.isEmpty, Comment(rawValue: failures.joined(separator: "\n")))
    }

    @Test func confirmationRule() throws {
        let ref = ObjectRef(provider: .drive, id: "1")
        for c in try Self.load().confirmation {
            let out = OutgoingObject(name: "x.cg", file: URL(fileURLWithPath: "/dev/null"), size: c.sentSize,
                                     meta: .caption("CG1E:"), sha256: c.sentSha)
            let stored = StoredObject(ref: ref, size: c.storedSize, sha256: c.storedSha, date: .distantPast, meta: .caption("CG1E:"))
            #expect(StorageConfirmation.confirms(stored, sent: out) == c.expect, "\(c)")
        }
    }

    @Test func retryPolicy() throws {
        for r in try Self.load().retry {
            let got = StorageRetry.delay(for: error(r.error, retryAfter: r.retryAfter), attempt: r.attempt, jitter: r.jitter)
            #expect(got == r.expectSeconds, "\(r)")
        }
    }
}

@Suite struct LibraryDeletionTests {
    @Test func onlyTheExactNameConfirms() {
        let title = "Family Photos"
        #expect(LibraryDeletionCheck.nameMatches(typed: "Family Photos", title: title))
        // A keyboard's trailing space is fine; anything else isn't.
        #expect(LibraryDeletionCheck.nameMatches(typed: " Family Photos ", title: title))
        #expect(!LibraryDeletionCheck.nameMatches(typed: "family photos", title: title))
        #expect(!LibraryDeletionCheck.nameMatches(typed: "Family Photo", title: title))
        #expect(!LibraryDeletionCheck.nameMatches(typed: "Family  Photos", title: title))
        #expect(!LibraryDeletionCheck.nameMatches(typed: "", title: title))
        // A library with no name can't be confirmed by typing nothing.
        #expect(!LibraryDeletionCheck.nameMatches(typed: "", title: "  "))
        #expect(LibraryDeletionCheck.nameMatches(typed: "Lelvo 📷", title: "Lelvo 📷"))
    }

    @Test func removingALibraryEmptiesItAndCanRunTwice() async throws {
        let p = FakeStorageProvider()
        _ = try await p.put(OutgoingObject(name: "a", file: try Self.file(Data([1, 2, 3])), size: 3, meta: .caption("{}"))) { _ in }
        try await p.removeLibrary()
        #expect(await p.removed)
        #expect(try await p.list(after: nil, pageSize: 10).objects.isEmpty)
        try await p.removeLibrary()
    }

    private static func file(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }
}
