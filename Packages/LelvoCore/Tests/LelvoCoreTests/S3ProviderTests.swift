import Foundation
import os
import Testing
@testable import LelvoCore

@Suite("S3Provider")
struct S3ProviderTests {
    private final class MockTransport: S3Provider.Transport, @unchecked Sendable {
        struct Stored {
            let body: Data
            let headers: [String: String]
        }
        private let lock = OSAllocatedUnfairLock()
        private var objects: [String: Stored] = [:]
        var headRequests: Int { lock.withLock { _headRequests } }
        private var _headRequests = 0
        var injectedStatus: Int? {
            get { lock.withLock { _injectedStatus } }
            set { lock.withLock { _injectedStatus = newValue } }
        }
        private var _injectedStatus: Int?
        var injectedHeaders: [String: String] {
            get { lock.withLock { _injectedHeaders } }
            set { lock.withLock { _injectedHeaders = newValue } }
        }
        private var _injectedHeaders: [String: String] = [:]

        func resetHeadCount() { lock.withLock { _headRequests = 0 } }
        func storedHeaders(for key: String) -> [String: String]? { lock.withLock { objects[key]?.headers } }
        func seed(key: String, body: Data, headers: [String: String]) {
            lock.withLock { objects[key] = Stored(body: body, headers: headers) }
        }

        func send(_ request: URLRequest, body: Data?) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
            if let status = injectedStatus {
                return (status, injectedHeaders, Data())
            }
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? "/"
            // Path-style: /bucket/<key>
            let parts = path.split(separator: "/", maxSplits: 1).map(String.init)
            let key = parts.count > 1 ? parts[1] : ""

            if method == "PUT" {
                let data = body ?? Data()
                var hdrs: [String: String] = ["content-length": "\(data.count)"]
                for (k, v) in request.allHTTPHeaderFields ?? [:] {
                    hdrs[k.lowercased()] = v
                }
                let finalHdrs = hdrs
                lock.withLock { objects[key] = Stored(body: data, headers: finalHdrs) }
                return (200, [:], Data())
            }

            if method == "GET", request.url?.query?.contains("list-type=2") == true {
                let keys = lock.withLock { objects.keys.sorted() }
                let items = keys.map { k -> String in
                    let sz = lock.withLock { objects[k]?.body.count ?? 0 }
                    return "<Contents><Key>\(k)</Key><Size>\(sz)</Size><LastModified>2026-12-27T10:00:00Z</LastModified></Contents>"
                }.joined()
                let xml = "<ListBucketResult><IsTruncated>false</IsTruncated>\(items)</ListBucketResult>"
                return (200, ["date": "Sun, 27 Dec 2026 12:30:00 GMT"], Data(xml.utf8))
            }

            if method == "HEAD" {
                lock.withLock { _headRequests += 1 }
                guard let stored = lock.withLock({ objects[key] }) else { return (404, [:], Data()) }
                return (200, stored.headers, Data())
            }

            if method == "GET" {
                guard let stored = lock.withLock({ objects[key] }) else { return (404, [:], Data()) }
                if let range = request.value(forHTTPHeaderField: "range"), range.hasPrefix("bytes=") {
                    let bounds = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
                    if bounds.count == 2 {
                        return (206, stored.headers, stored.body[bounds[0]...bounds[1]])
                    }
                }
                return (200, stored.headers, stored.body)
            }

            if method == "DELETE" {
                _ = lock.withLock { objects.removeValue(forKey: key) }
                return (204, [:], Data())
            }
            return (400, [:], Data())
        }
    }

    @Test func putListDescribeAllRangeReadDownloadAndRemoveLibraryRoundTrip() async throws {
        let cfg = S3Config(preset: .cloudflareR2, endpoint: "https://acct.r2.cloudflarestorage.com", region: "auto", bucket: "vault")
        let creds = S3Credentials(accessKeyId: "AKIA_TEST", secretAccessKey: "SECRET_TEST")
        let transport = MockTransport()
        let provider = S3Provider(config: cfg, credentials: creds, transport: transport)

        try await provider.writeHeader(["Lelvo E2E Library v2", "header-line-2"])
        let header = try await provider.readHeader()
        #expect(header?.lines == ["Lelvo E2E Library v2", "header-line-2"])

        let payload = Data("encrypted-cgfe-ciphertext-bytes".utf8)
        let tmpIn = FileManager.default.temporaryDirectory.appendingPathComponent("s3-in-\(UUID().uuidString).cg")
        let tmpOut = FileManager.default.temporaryDirectory.appendingPathComponent("s3-out-\(UUID().uuidString).cg")
        try payload.write(to: tmpIn)
        defer {
            try? FileManager.default.removeItem(at: tmpIn)
            try? FileManager.default.removeItem(at: tmpOut)
        }

        let sha = S3Signer.sha256Hex(payload)
        let outgoing = OutgoingObject(name: "obj1.cg", file: tmpIn, size: Int64(payload.count), meta: .caption("CG1E:cipher+utf8/✓"), sha256: sha)
        let stored = try await provider.put(outgoing) { _ in }
        #expect(StorageConfirmation.confirms(stored, sent: outgoing, requireChecksum: true))
        // Wire contract: Base64-encoded UTF-8 in `x-amz-meta-lelvo`.
        let expectedB64 = Data("CG1E:cipher+utf8/✓".utf8).base64EncodedString()
        #expect(transport.storedHeaders(for: stored.ref.id)?[S3Provider.captionMetaHeader] == expectedB64)

        // Legacy Android header fallback still decodes cleanly.
        transport.seed(
            key: "lelvo/legacy.cg",
            body: Data("legacy".utf8),
            headers: ["content-length": "6", "x-amz-meta-lelvo-caption": "CG1E:legacy"]
        )

        let page = try await provider.list(after: nil, pageSize: 100)
        #expect(page.objects.count == 2)
        let captions = Set(page.objects.map(\.meta.caption))
        #expect(captions == Set(["CG1E:cipher+utf8/✓", "CG1E:legacy"]))
        #expect(page.objects.allSatisfy { $0.date.timeIntervalSince1970 > 1_700_000_000 })

        // describeAll uses ListObjectsV2 with zero HEAD calls.
        transport.resetHeadCount()
        let all = try await provider.describeAll([stored.ref])
        #expect(all[stored.ref]?.size == Int64(payload.count))
        #expect(transport.headRequests == 0)

        let slice = try await provider.read(stored.ref, range: 0..<9, priority: 0)
        #expect(slice == Data("encrypted".utf8))

        try await provider.download(stored.ref, to: tmpOut) { _ in }
        #expect(try Data(contentsOf: tmpOut) == payload)

        // serverTime parses RFC 1123 HTTP Date header instead of returning device time.
        let serverNow = await provider.serverTime(timeout: 5)
        #expect(serverNow != nil)
        #expect(Int(serverNow?.timeIntervalSince1970 ?? 0) == 1_798_374_600)

        // removeLibrary deletes everything with zero HEAD calls.
        transport.resetHeadCount()
        try await provider.removeLibrary()
        #expect(transport.headRequests == 0)
        #expect(try await provider.describe(stored.ref) == nil)
        #expect(try await provider.readHeader() == nil)
    }

    @Test func rateLimitHonorsRetryAfterHeader() async {
        let cfg = S3Config(preset: .cloudflareR2, endpoint: "https://acct.r2.cloudflarestorage.com", region: "auto", bucket: "vault")
        let transport = MockTransport()
        transport.injectedStatus = 503
        transport.injectedHeaders = ["retry-after": "12"]
        let provider = S3Provider(config: cfg, credentials: S3Credentials(accessKeyId: "AK", secretAccessKey: "SK"), transport: transport)

        do {
            _ = try await provider.readHeader()
            Issue.record("Expected rateLimited error")
        } catch StorageError.rateLimited(let seconds) {
            #expect(seconds == 12)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
