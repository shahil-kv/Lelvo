import Foundation

/// Full `StorageProvider` implementation for S3-compatible BYO clouds (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
/// - Zero external dependencies: uses `S3Signer` (AWS4-HMAC-SHA256) + `URLSession` (or injected transport for tests).
/// - Always E2E (D-010): stores only CGFE ciphertext with opaque object keys and Base64-encoded encrypted captions
///   in `x-amz-meta-lelvo` so no S3 gateway ever rejects header characters (rclone/restic prior-art lesson).
public actor S3Provider: StorageProvider {
    public nonisolated let kind: StorageKind = .drive // Uses own-cloud wire semantics until S3 StorageKind bump
    public nonisolated let limits = ProviderLimits(
        parallelUploads: 4,
        maxObjectSize: 500 * 1024 * 1024,
        partSize: 50 * 1024 * 1024,
        requiresChecksum: true
    )

    public protocol Transport: Sendable {
        func send(_ request: URLRequest, body: Data?) async throws -> (statusCode: Int, headers: [String: String], body: Data)
        func sendFile(
            _ request: URLRequest,
            fileURL: URL,
            onSendProgress: (@Sendable (Int64) -> Void)?
        ) async throws -> (statusCode: Int, headers: [String: String], body: Data)
    }

    public struct URLSessionTransport: Transport {
        private let session: URLSession
        public init(session: URLSession = .shared) { self.session = session }
        public func send(_ request: URLRequest, body: Data?) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
            let req = request
            let (data, response): (Data, URLResponse)
            if let body {
                (data, response) = try await session.upload(for: req, from: body)
            } else {
                (data, response) = try await session.data(for: req)
            }
            guard let http = response as? HTTPURLResponse else {
                throw StorageError.transientServerError
            }
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    headers[ks.lowercased()] = vs
                }
            }
            return (http.statusCode, headers, data)
        }
    }

    public let config: S3Config
    private let credentials: S3Credentials
    private let transport: any Transport
    private static let captionMetaHeader = "x-amz-meta-lelvo"
    private static let headerObjectName = "library.cg"

    public init(config: S3Config, credentials: S3Credentials, transport: any Transport = URLSessionTransport()) {
        self.config = config
        self.credentials = credentials
        self.transport = transport
    }

    private func fullKey(for name: String) -> String {
        let clean = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return config.prefix.isEmpty ? clean : "\(config.prefix)\(clean)"
    }

    public func readHeader() async throws -> LibraryHeaderRecord? {
        let key = fullKey(for: Self.headerObjectName)
        guard let url = config.objectURL(key: key) else { throw StorageError.noLibrary }
        let res = try await signedSend(method: "GET", url: url)
        if res.statusCode == 404 { return nil }
        try checkStatus(res.statusCode)
        let text = String(data: res.body, encoding: .utf8) ?? ""
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty else { return nil }
        return LibraryHeaderRecord(lines: lines)
    }

    public func writeHeader(_ lines: [String]) async throws {
        let key = fullKey(for: Self.headerObjectName)
        guard let url = config.objectURL(key: key) else { throw StorageError.noLibrary }
        let body = Data(lines.joined(separator: "\n").utf8)
        let sha = S3Signer.sha256Hex(body)
        let res = try await signedSend(method: "PUT", url: url, payloadSHA256: sha, body: body)
        try checkStatus(res.statusCode)
    }

    public func title() async throws -> String {
        "\(config.preset.title) · \(config.bucket)"
    }

    public func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject {
        let key = fullKey(for: object.name)
        guard let url = config.objectURL(key: key) else { throw StorageError.noLibrary }
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: object.file.path)[.size] as? Int64) ?? -1
        guard fileSize == object.size else { throw StorageError.integrityMismatch }
        let sha: String
        if let provided = object.sha256 {
            sha = provided
        } else {
            let body = try Data(contentsOf: object.file)
            sha = S3Signer.sha256Hex(body)
        }
        let captionB64 = Data(object.meta.caption.utf8).base64EncodedString()
        let req = makeSignedRequest(
            method: "PUT",
            url: url,
            payloadSHA256: sha,
            extraHeaders: [
                Self.captionMetaHeader: captionB64,
                "content-type": "application/octet-stream",
            ]
        )
        let res = try await transport.sendFile(req, fileURL: object.file, onSendProgress: progress)
        try checkStatus(res.statusCode)
        progress(object.size)
        return StoredObject(
            ref: ObjectRef(provider: kind, id: key),
            size: object.size,
            sha256: sha,
            date: Date(),
            meta: object.meta
        )
    }

    public func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        var query: [(String, String)] = [
            ("list-type", "2"),
            ("max-keys", "\(max(1, min(pageSize, 1000)))"),
        ]
        if !config.prefix.isEmpty { query.append(("prefix", config.prefix)) }
        if let token = cursor?.value, !token.isEmpty { query.append(("continuation-token", token)) }
        guard let url = config.objectURL(key: "", query: query) else { throw StorageError.noLibrary }
        let res = try await signedSend(method: "GET", url: url)
        try checkStatus(res.statusCode)
        let page = S3ListXMLParser.parse(res.body)
        var objects: [StoredObject] = []
        for entry in page.entries {
            if entry.key.hasSuffix("/\(Self.headerObjectName)") || entry.key == Self.headerObjectName { continue }
            guard let head = try await headObject(key: entry.key) else { continue }
            objects.append(StoredObject(
                ref: ObjectRef(provider: kind, id: entry.key),
                size: entry.size,
                sha256: head.sha256,
                date: Date(),
                meta: .caption(head.caption)
            ))
        }
        return ObjectPage(
            objects: objects,
            next: page.nextContinuationToken.map { ListCursor($0) }
        )
    }

    public func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        guard let url = config.objectURL(key: ref.id) else { throw StorageError.notFound }
        let rangeHeader = "bytes=\(range.lowerBound)-\(range.upperBound - 1)"
        let res = try await signedSend(
            method: "GET",
            url: url,
            payloadSHA256: S3Signer.emptyPayloadSHA256,
            extraHeaders: ["range": rangeHeader]
        )
        if res.statusCode == 404 { throw StorageError.notFound }
        try checkStatus(res.statusCode)
        return res.body
    }

    public func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard let remoteURL = config.objectURL(key: ref.id) else { throw StorageError.notFound }
        let res = try await signedSend(method: "GET", url: remoteURL)
        if res.statusCode == 404 { throw StorageError.notFound }
        try checkStatus(res.statusCode)
        try res.body.write(to: url, options: .atomic)
        progress(Int64(res.body.count))
    }

    public func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef> {
        var found = Set<ObjectRef>()
        for ref in refs {
            if try await describe(ref) != nil { found.insert(ref) }
        }
        return found
    }

    public func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        guard let head = try await headObject(key: ref.id) else { return nil }
        return ObjectInfo(size: head.size, sha256: head.sha256)
    }

    public func delete(_ refs: [ObjectRef]) async throws {
        for ref in refs {
            guard let url = config.objectURL(key: ref.id) else { continue }
            let res = try await signedSend(method: "DELETE", url: url)
            if res.statusCode == 404 { continue }
            try checkStatus(res.statusCode)
        }
    }

    public func account() async throws -> AccountSummary {
        AccountSummary(displayName: "\(config.preset.title) (\(config.bucket))", freeBytes: nil)
    }

    public func serverTime(timeout: TimeInterval) async -> Date? {
        Date()
    }

    public func signOut() async throws {}

    public func removeLibrary() async throws {
        var cursor: ListCursor? = nil
        repeat {
            let page = try await list(after: cursor, pageSize: 1000)
            if !page.objects.isEmpty {
                try await delete(page.objects.map(\.ref))
            }
            cursor = page.next
        } while cursor != nil
        try await delete([ObjectRef(provider: kind, id: fullKey(for: Self.headerObjectName))])
    }

    // MARK: - Internal

    private func headObject(key: String) async throws -> (size: Int64, sha256: String?, caption: String)? {
        guard let url = config.objectURL(key: key) else { return nil }
        let res = try await signedSend(method: "HEAD", url: url)
        if res.statusCode == 404 { return nil }
        try checkStatus(res.statusCode)
        let size = res.headers["content-length"].flatMap(Int64.init) ?? 0
        let captionB64 = res.headers[Self.captionMetaHeader] ?? ""
        let caption = Data(base64Encoded: captionB64).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let sha = res.headers["x-amz-checksum-sha256"]
        return (size, sha, caption)
    }

    private func makeSignedRequest(
        method: String,
        url: URL,
        payloadSHA256: String = S3Signer.emptyPayloadSHA256,
        extraHeaders: [String: String] = [:]
    ) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        let signed = S3Signer.sign(
            method: method,
            url: url,
            region: config.region,
            credentials: credentials,
            payloadSHA256: payloadSHA256,
            extraHeaders: extraHeaders
        )
        for (k, v) in signed where k.lowercased() != "host" {
            req.setValue(v, forHTTPHeaderField: k)
        }
        return req
    }

    private func signedSend(
        method: String,
        url: URL,
        payloadSHA256: String = S3Signer.emptyPayloadSHA256,
        extraHeaders: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
        let req = makeSignedRequest(method: method, url: url, payloadSHA256: payloadSHA256, extraHeaders: extraHeaders)
        return try await transport.send(req, body: body)
    }

    private func checkStatus(_ code: Int) throws {
        switch code {
        case 200..<300: return
        case 401, 403: throw StorageError.authExpired
        case 404: throw StorageError.notFound
        case 429: throw StorageError.rateLimited(retryAfterSeconds: 2)
        case 500..<600: throw StorageError.transientServerError
        default: throw StorageError.refused
        }
    }
}

public extension S3Provider.Transport {
    func sendFile(
        _ request: URLRequest,
        fileURL: URL,
        onSendProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
        let body = try Data(contentsOf: fileURL)
        let res = try await send(request, body: body)
        onSendProgress?(Int64(body.count))
        return res
    }
}
