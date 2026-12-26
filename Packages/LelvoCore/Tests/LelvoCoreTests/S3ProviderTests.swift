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

        func send(_ request: URLRequest, body: Data?) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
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
                    return "<Contents><Key>\(k)</Key><Size>\(sz)</Size></Contents>"
                }.joined()
                let xml = "<ListBucketResult>\(items)</ListBucketResult>"
                return (200, [:], Data(xml.utf8))
            }

            if method == "HEAD" {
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

    @Test func putListDescribeRangeReadDownloadAndDeleteRoundTrip() async throws {
        let cfg = S3Config(preset: .cloudflareR2, endpoint: "https://acct.r2.cloudflarestorage.com", region: "auto", bucket: "vault")
        let creds = S3Credentials(accessKeyId: "AKIA_TEST", secretAccessKey: "SECRET_TEST")
        let provider = S3Provider(config: cfg, credentials: creds, transport: MockTransport())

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
        let outgoing = OutgoingObject(name: "obj1.cg", file: tmpIn, size: Int64(payload.count), meta: .caption("CG1E:cipher"), sha256: sha)
        let stored = try await provider.put(outgoing) { _ in }
        #expect(StorageConfirmation.confirms(stored, sent: outgoing, requireChecksum: true))

        let page = try await provider.list(after: nil, pageSize: 100)
        #expect(page.objects.count == 1)
        #expect(page.objects[0].meta.caption == "CG1E:cipher")

        let info = try await provider.describe(stored.ref)
        #expect(info?.size == Int64(payload.count))

        let slice = try await provider.read(stored.ref, range: 0..<9, priority: 0)
        #expect(slice == Data("encrypted".utf8))

        try await provider.download(stored.ref, to: tmpOut) { _ in }
        #expect(try Data(contentsOf: tmpOut) == payload)

        try await provider.delete([stored.ref])
        #expect(try await provider.describe(stored.ref) == nil)
    }
}
