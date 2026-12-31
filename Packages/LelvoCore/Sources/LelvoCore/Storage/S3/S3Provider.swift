import Foundation

/// Full `StorageProvider` implementation for S3-compatible BYO clouds (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
/// - Zero external dependencies: uses `S3Signer` (AWS4-HMAC-SHA256) + `URLSession` (or injected transport for tests).
/// - Always E2E (D-010): stores only CGFE ciphertext with opaque object keys and Base64-encoded encrypted captions
///   in `x-amz-meta-lelvo` so no S3 gateway ever rejects header characters (rclone/restic prior-art lesson).
public actor S3Provider: StorageProvider {
    public nonisolated let kind: StorageKind = .s3
    public nonisolated let limits = ProviderLimits(
        parallelUploads: 4,
        maxObjectSize: DriveFormat.partLimit,
        partSize: DriveFormat.partLimit,
        requiresChecksum: true
    )

    public protocol Transport: Sendable {
        func send(_ request: URLRequest, body: Data?) async throws -> (statusCode: Int, headers: [String: String], body: Data)
        func sendFile(
            _ request: URLRequest,
            fileURL: URL,
            onSendProgress: (@Sendable (Int64) -> Void)?
        ) async throws -> (statusCode: Int, headers: [String: String], body: Data)
        func downloadFile(
            _ request: URLRequest,
            to destination: URL,
            onProgress: (@Sendable (Int64) -> Void)?
        ) async throws -> (statusCode: Int, headers: [String: String])
    }

    public struct URLSessionTransport: Transport {
        private let session: URLSession
        public init(session: URLSession = .shared) { self.session = session }

        public func send(_ request: URLRequest, body: Data?) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
            let (data, response): (Data, URLResponse)
            if let body {
                (data, response) = try await session.upload(for: request, from: body)
            } else {
                (data, response) = try await session.data(for: request)
            }
            guard let http = response as? HTTPURLResponse else {
                throw StorageError.transientServerError
            }
            return (http.statusCode, Self.normalizedHeaders(http), data)
        }

        public func sendFile(
            _ request: URLRequest,
            fileURL: URL,
            onSendProgress: (@Sendable (Int64) -> Void)?
        ) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
            // Stream directly from disk instead of buffering up to 50 MiB in RAM.
            let (data, response) = try await session.upload(for: request, fromFile: fileURL)
            guard let http = response as? HTTPURLResponse else {
                throw StorageError.transientServerError
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
            onSendProgress?(size)
            return (http.statusCode, Self.normalizedHeaders(http), data)
        }

        public func downloadFile(
            _ request: URLRequest,
            to destination: URL,
            onProgress: (@Sendable (Int64) -> Void)?
        ) async throws -> (statusCode: Int, headers: [String: String]) {
            // Stream straight to a temp file and atomically replace destination so large video parts never OOM.
            let (tempURL, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let http = response as? HTTPURLResponse else {
                throw StorageError.transientServerError
            }
            let headers = Self.normalizedHeaders(http)
            if (200..<300).contains(http.statusCode) {
                let fm = FileManager.default
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: destination)
                }
                let size = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
                onProgress?(size)
            }
            return (http.statusCode, headers)
        }

        private static func normalizedHeaders(_ http: HTTPURLResponse) -> [String: String] {
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    headers[ks.lowercased()] = vs
                }
            }
            return headers
        }
    }

    public let config: S3Config
    private let credentials: S3Credentials
    private let transport: any Transport
    public static let captionMetaHeader = "x-amz-meta-lelvo"
    private static let legacyCaptionMetaHeader = "x-amz-meta-lelvo-caption"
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
        try checkStatus(res.statusCode, headers: res.headers)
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
        let res = try await signedSend(
            method: "PUT",
            url: url,
            payloadSHA256: sha,
            extraHeaders: ["content-type": "text/plain"],
            body: body
        )
        try checkStatus(res.statusCode, headers: res.headers)
    }

    public func title() async throws -> String {
        config.bucket.isEmpty ? "S3 Storage" : "\(config.preset.title) · \(config.bucket)"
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
            sha = try S3Signer.sha256Hex(fileURL: object.file)
        }
        // Always Base64-encode encrypted captions into `x-amz-meta-lelvo` so every S3 gateway accepts all characters
        // and Apple/Android share the exact same wire format.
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
        // SigV4 signs the explicit SHA-256 of the body in `x-amz-content-sha256`; the S3 server rejects the PUT if
        // even a single byte differs in transit, so a 2xx response confirms both size and SHA-256.
        let res = try await transport.sendFile(req, fileURL: object.file, onSendProgress: progress)
        try checkStatus(res.statusCode, headers: res.headers)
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
        let page = try await listRawPage(after: cursor?.value, pageSize: pageSize)
        var objects: [StoredObject] = []
        let headerKey = fullKey(for: Self.headerObjectName)
        let catalogKey = fullKey(for: CloudFolderCatalog.catalogFileName)

        // Load optional compacted catalog once so restoring 10,000+ photos takes 1 GET instead of 10,000 HEAD calls.
        var catalog: [String: CloudFolderCatalog.Entry] = [:]
        if let catURL = config.objectURL(key: catalogKey),
           let catRes = try? await signedSend(method: "GET", url: catURL),
           (200..<300).contains(catRes.statusCode) {
            catalog = CloudFolderCatalog.decode(catRes.body)
        }

        var catalogDirty = false
        for entry in page.entries {
            if entry.key == headerKey || entry.key == Self.headerObjectName || entry.key == catalogKey || entry.key.hasSuffix("/") { continue }
            if let cached = catalog[entry.key], cached.s == entry.size {
                objects.append(StoredObject(
                    ref: ObjectRef(provider: kind, id: entry.key),
                    size: entry.size,
                    sha256: nil,
                    date: Self.parseISO8601(entry.lastModified) ?? Date(timeIntervalSince1970: cached.d),
                    meta: .caption(cached.c)
                ))
                continue
            }
            guard let head = try await headObject(key: entry.key) else { continue }
            let date = Self.parseISO8601(entry.lastModified) ?? Date(timeIntervalSince1970: 0)
            objects.append(StoredObject(
                ref: ObjectRef(provider: kind, id: entry.key),
                size: entry.size,
                sha256: head.sha256,
                date: date,
                meta: .caption(head.caption)
            ))
            if !head.caption.isEmpty {
                catalog[entry.key] = CloudFolderCatalog.Entry(name: entry.key, id: entry.key, size: entry.size, date: date, caption: head.caption)
                catalogDirty = true
            }
        }

        // Persist updated catalog cache when new entries were resolved (skip tiny 1-2 item batches unless needed? Keep best-effort).
        if catalogDirty && catalog.count >= 10, let catURL = config.objectURL(key: catalogKey) {
            let encoded = CloudFolderCatalog.encode(catalog)
            _ = try? await signedSend(
                method: "PUT",
                url: catURL,
                payloadSHA256: S3Signer.sha256Hex(encoded),
                extraHeaders: ["content-type": "application/octet-stream"],
                body: encoded
            )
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
        try checkStatus(res.statusCode, headers: res.headers)
        return res.body
    }

    public func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard let remoteURL = config.objectURL(key: ref.id) else { throw StorageError.notFound }
        let req = makeSignedRequest(method: "GET", url: remoteURL)
        let res = try await transport.downloadFile(req, to: url, onProgress: progress)
        if res.statusCode == 404 { throw StorageError.notFound }
        try checkStatus(res.statusCode, headers: res.headers)
    }

    public func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef> {
        Set(try await describeAll(refs).keys)
    }

    public func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        guard let head = try await headObject(key: ref.id) else { return nil }
        return ObjectInfo(size: head.size, sha256: head.sha256)
    }

    /// Batch verification via paginated `ListObjectsV2` (O(pages) instead of O(N) `HEAD` requests for Free Up Space / audit).
    public func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo] {
        guard !refs.isEmpty else { return [:] }
        var wanted: [String: ObjectRef] = [:]
        wanted.reserveCapacity(refs.count)
        for ref in refs { wanted[ref.id] = ref }

        var found: [ObjectRef: ObjectInfo] = [:]
        var token: String? = nil
        repeat {
            let page = try await listRawPage(after: token, pageSize: 1000)
            for entry in page.entries {
                if let ref = wanted[entry.key] {
                    found[ref] = ObjectInfo(size: entry.size, sha256: nil)
                }
            }
            if found.count == wanted.count { break }
            token = page.nextContinuationToken
        } while token != nil
        return found
    }

    public func delete(_ refs: [ObjectRef]) async throws {
        for ref in refs {
            guard let url = config.objectURL(key: ref.id) else { continue }
            let res = try await signedSend(method: "DELETE", url: url)
            if res.statusCode == 404 { continue }
            try checkStatus(res.statusCode, headers: res.headers)
        }
    }

    public func account() async throws -> AccountSummary {
        AccountSummary(displayName: "\(config.preset.title) (\(config.bucket))", freeBytes: nil)
    }

    public func serverTime(timeout: TimeInterval) async -> Date? {
        guard let url = config.objectURL(key: "", query: [("list-type", "2"), ("max-keys", "1")]) else { return nil }
        var req = makeSignedRequest(method: "GET", url: url)
        req.timeoutInterval = max(1, timeout)
        guard let res = try? await transport.send(req, body: nil),
              let dateHeader = res.headers["date"] else { return nil }
        return Self.parseHTTPDate(dateHeader)
    }

    public func signOut() async throws {}

    /// Removes every object under the library's prefix without doing N+1 `HEAD` calls for captions.
    public func removeLibrary() async throws {
        var token: String? = nil
        var allRefs: [ObjectRef] = []
        repeat {
            let page = try await listRawPage(after: token, pageSize: 1000)
            for entry in page.entries where !entry.key.hasSuffix("/") {
                allRefs.append(ObjectRef(provider: kind, id: entry.key))
            }
            token = page.nextContinuationToken
        } while token != nil
        let headerRef = ObjectRef(provider: kind, id: fullKey(for: Self.headerObjectName))
        if !allRefs.contains(headerRef) {
            allRefs.append(headerRef)
        }
        try await delete(allRefs)
    }

    // MARK: - Internal

    private func listRawPage(after token: String?, pageSize: Int) async throws -> S3ListPage {
        var query: [(String, String)] = [
            ("list-type", "2"),
            ("max-keys", "\(max(1, min(pageSize, 1000)))"),
        ]
        if !config.prefix.isEmpty { query.append(("prefix", config.prefix)) }
        if let token, !token.isEmpty { query.append(("continuation-token", token)) }
        guard let url = config.objectURL(key: "", query: query) else { throw StorageError.noLibrary }
        let res = try await signedSend(method: "GET", url: url)
        try checkStatus(res.statusCode, headers: res.headers)
        return S3ListXMLParser.parse(res.body)
    }

    private func headObject(key: String) async throws -> (size: Int64, sha256: String?, caption: String)? {
        guard let url = config.objectURL(key: key) else { return nil }
        let res = try await signedSend(method: "HEAD", url: url)
        if res.statusCode == 404 { return nil }
        try checkStatus(res.statusCode, headers: res.headers)
        let size = res.headers["content-length"].flatMap(Int64.init) ?? 0
        let caption: String
        if let b64 = res.headers[Self.captionMetaHeader],
           let decoded = Data(base64Encoded: b64).flatMap({ String(data: $0, encoding: .utf8) }) {
            caption = decoded
        } else if let legacy = res.headers[Self.legacyCaptionMetaHeader] {
            caption = legacy
        } else {
            caption = ""
        }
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

    private func checkStatus(_ code: Int, headers: [String: String] = [:]) throws {
        switch code {
        case 200..<300: return
        case 401, 403: throw StorageError.authExpired
        case 404: throw StorageError.notFound
        case 429, 503:
            let retry = headers["retry-after"].flatMap(Int.init) ?? 5
            throw StorageError.rateLimited(retryAfterSeconds: max(1, retry))
        case 500..<600: throw StorageError.transientServerError
        default: throw StorageError.refused
        }
    }

    private static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private static func parseHTTPDate(_ raw: String) -> Date? {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return fmt.date(from: raw.trimmingCharacters(in: .whitespacesAndNewlines))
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

    func downloadFile(
        _ request: URLRequest,
        to destination: URL,
        onProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> (statusCode: Int, headers: [String: String]) {
        let res = try await send(request, body: nil)
        if (200..<300).contains(res.statusCode) {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try res.body.write(to: destination, options: .atomic)
            onProgress?(Int64(res.body.count))
        }
        return (res.statusCode, res.headers)
    }
}
