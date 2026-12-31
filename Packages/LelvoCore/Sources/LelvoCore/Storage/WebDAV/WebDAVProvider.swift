import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Parsed WebDAV `PROPFIND` entry (RFC 4918).
public struct WebDAVEntry: Equatable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var size: Int64
    public var lastModified: Date?
}

/// Pure Swift WebDAV `PROPFIND` XML parser handling every namespace prefix (`D:`, `d:`, `DAV:`, unprefixed).
public final class WebDAVPropfindParser: NSObject, XMLParserDelegate {
    private var entries: [WebDAVEntry] = []
    private var inResponse = false
    private var currentElement = ""
    private var href = ""
    private var sizeText = ""
    private var modifiedText = ""
    private var isCollection = false

    public static func parse(_ data: Data, skipFolderName: String? = nil) -> [WebDAVEntry] {
        let parser = WebDAVPropfindParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        let skip = skipFolderName?.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        return parser.entries.filter { entry in
            guard !entry.name.isEmpty else { return false }
            if let skip, entry.isDirectory, entry.name.lowercased() == skip { return false }
            return true
        }
    }

    private static func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...]).lowercased()
        }
        return elementName.lowercased()
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                       qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = Self.localName(elementName)
        currentElement = name
        if name == "response" {
            inResponse = true
            href = ""
            sizeText = ""
            modifiedText = ""
            isCollection = false
        } else if inResponse && name == "collection" {
            isCollection = true
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inResponse else { return }
        switch currentElement {
        case "href": href += string
        case "getcontentlength": sizeText += string
        case "getlastmodified": modifiedText += string
        default: break
        }
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.localName(elementName)
        if name == "response" && inResponse {
            inResponse = false
            let trimmedHref = href.trimmingCharacters(in: .whitespacesAndNewlines)
            let isDir = isCollection || trimmedHref.hasSuffix("/")
            let cleanPath = trimmedHref.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let lastRaw = cleanPath.split(separator: "/").last.map(String.init) ?? ""
            let decodedName = lastRaw.removingPercentEncoding ?? lastRaw
            let size = Int64(sizeText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let mod = Self.parseDate(modifiedText.trimmingCharacters(in: .whitespacesAndNewlines))
            if !decodedName.isEmpty {
                entries.append(WebDAVEntry(name: decodedName, isDirectory: isDir, size: size, lastModified: mod))
            }
        }
        currentElement = ""
    }

    private static func parseDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        let rfc1123 = DateFormatter()
        rfc1123.locale = Locale(identifier: "en_US_POSIX")
        rfc1123.timeZone = TimeZone(secondsFromGMT: 0)
        rfc1123.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let d = rfc1123.date(from: raw) { return d }
        return DriveFormat.date(raw)
    }
}

/// Personal server / NAS WebDAV `StorageProvider` (Nextcloud, Synology NAS, Hetzner Storage Box, OwnCloud, custom).
/// - Zero external dependencies: standard RFC 4918 HTTP (`PROPFIND`, `MKCOL`, `PUT`, `GET` with `Range`, `HEAD`, `DELETE`).
/// - Uses `DriveTransport` (`BackgroundDriveTransport` on iOS) for background uploads and HTTP/2 ranged video streaming.
/// - Crash-safe `meta/<name>.cgm` sidecars + self-healing `catalog.cgc` cache (`CloudFolderCatalog`).
public actor WebDAVProvider: StorageProvider {
    public static let parallelUploads = 3
    public static let partLimit = DriveFormat.partLimit

    public nonisolated let kind: StorageKind = .webdav
    public nonisolated let limits = ProviderLimits(
        parallelUploads: WebDAVProvider.parallelUploads,
        maxObjectSize: WebDAVProvider.partLimit,
        partSize: WebDAVProvider.partLimit,
        requiresChecksum: false
    )

    public let config: WebDAVConfig
    private let credentials: WebDAVCredentials
    private let transport: DriveTransport
    private let maxRetries: Int
    private var foldersEnsured = false

    public init(
        config: WebDAVConfig,
        credentials: WebDAVCredentials,
        transport: DriveTransport,
        maxRetries: Int = 4
    ) {
        self.config = config
        self.credentials = credentials
        self.transport = transport
        self.maxRetries = maxRetries
    }

    // MARK: - Setup & Header

    public func ensureFolders() async throws {
        if foldersEnsured { return }
        guard let base = URL(string: config.serverURL) else { throw StorageError.noLibrary }
        var cur = base
        for segment in config.folder.split(separator: "/") {
            cur.appendPathComponent(String(segment), isDirectory: true)
            try await mkcol(cur)
        }
        if let metaURL = config.itemURL(relativePath: CloudFolderCatalog.metaFolderName, isDirectory: true) {
            try await mkcol(metaURL)
        }
        foldersEnsured = true
    }

    public func writeHeader(_ lines: [String]) async throws {
        try await ensureFolders()
        guard let url = config.itemURL(relativePath: CloudFolderCatalog.headerFileName) else { throw StorageError.noLibrary }
        let data = DriveFormat.headerData(lines)
        let resp = try await send(method: "PUT", url: url, contentType: "text/plain", body: data)
        try checkStatus(resp)
        if let readmeURL = config.itemURL(relativePath: CloudFolderCatalog.readMeName) {
            _ = try? await send(method: "PUT", url: readmeURL, contentType: "text/plain",
                                body: Data(CloudFolderCatalog.readMeText(providerName: config.preset.title).utf8))
        }
    }

    public func readHeader() async throws -> LibraryHeaderRecord? {
        guard let url = config.itemURL(relativePath: CloudFolderCatalog.headerFileName) else { throw StorageError.noLibrary }
        let resp = try await send(method: "GET", url: url)
        if resp.status == 404 { return nil }
        try checkStatus(resp)
        let lines = DriveFormat.headerLines(resp.body)
        return lines.isEmpty ? nil : LibraryHeaderRecord(lines: lines)
    }

    public func title() async throws -> String {
        "\(config.preset.title) · \(config.displayHost)"
    }

    // MARK: - StorageProvider contract

    public func put(_ object: OutgoingObject, progress: @escaping @Sendable (Int64) -> Void) async throws -> StoredObject {
        let caption = object.meta.caption
        guard DriveFormat.captionFits(caption) else { throw StorageError.refused }
        try await ensureFolders()
        guard let objURL = config.itemURL(relativePath: object.name),
              let metaURL = config.itemURL(relativePath: "\(CloudFolderCatalog.metaFolderName)/\(CloudFolderCatalog.metaFileName(for: object.name))") else {
            throw StorageError.noLibrary
        }

        let payload = try Data(contentsOf: object.file)
        guard Int64(payload.count) == object.size else { throw StorageError.integrityMismatch }
        let expectedSha = object.sha256?.lowercased() ?? IndexCodec.sha256Hex(payload)

        let putResp = try await send(method: "PUT", url: objURL, contentType: "application/octet-stream", body: payload, onSendProgress: progress)
        try checkStatus(putResp)

        // Confirm exact stored byte size via HEAD before counting as backed up (AGENTS.md 1).
        let headResp = try await send(method: "HEAD", url: objURL)
        try checkStatus(headResp)
        if let lenStr = headResp.headers["content-length"], let remoteSize = Int64(lenStr), remoteSize != object.size {
            _ = try? await send(method: "DELETE", url: objURL)
            throw StorageError.integrityMismatch
        }

        // Write durable encrypted caption sidecar before returning.
        let captionData = Data(caption.utf8)
        let metaResp = try await send(method: "PUT", url: metaURL, contentType: "text/plain", body: captionData)
        guard (200..<300).contains(metaResp.status) else {
            _ = try? await send(method: "DELETE", url: objURL)
            try checkStatus(metaResp)
            throw StorageError.integrityMismatch
        }

        progress(object.size)
        return StoredObject(
            ref: ObjectRef(provider: .webdav, id: object.name),
            size: object.size,
            sha256: expectedSha,
            date: Date(),
            meta: .caption(caption)
        )
    }

    public func list(after cursor: ListCursor?, pageSize: Int) async throws -> ObjectPage {
        guard let folderURL = config.libraryFolderURL() else { throw StorageError.noLibrary }
        let propBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop><d:getcontentlength/><d:getlastmodified/><d:resourcetype/></d:prop>
        </d:propfind>
        """.utf8)
        let resp = try await send(method: "PROPFIND", url: folderURL, contentType: "application/xml; charset=utf-8",
                                  extraHeaders: ["Depth": "1"], body: propBody)
        if resp.status == 404 { return ObjectPage(objects: [], next: nil) }
        try checkStatus(resp)

        let lastSeg = config.folder.split(separator: "/").last.map(String.init)
        let entries = WebDAVPropfindParser.parse(resp.body, skipFolderName: lastSeg)
        let files = entries.filter { !$0.isDirectory && !CloudFolderCatalog.isSystemFile($0.name) }

        var catalog: [String: CloudFolderCatalog.Entry] = [:]
        if let catURL = config.itemURL(relativePath: CloudFolderCatalog.catalogFileName),
           let catResp = try? await send(method: "GET", url: catURL),
           (200..<300).contains(catResp.status) {
            catalog = CloudFolderCatalog.decode(catResp.body)
        }

        let missing = files.filter { catalog[$0.name] == nil }
        var catalogDirty = false
        for file in missing {
            guard let metaURL = config.itemURL(relativePath: "\(CloudFolderCatalog.metaFolderName)/\(CloudFolderCatalog.metaFileName(for: file.name))"),
                  let metaResp = try? await send(method: "GET", url: metaURL),
                  (200..<300).contains(metaResp.status),
                  let caption = String(data: metaResp.body, encoding: .utf8), !caption.isEmpty else { continue }
            catalog[file.name] = CloudFolderCatalog.Entry(
                name: file.name,
                id: file.name,
                size: file.size,
                date: file.lastModified ?? Date(timeIntervalSince1970: 0),
                caption: caption
            )
            catalogDirty = true
        }

        if catalogDirty && !catalog.isEmpty,
           let catURL = config.itemURL(relativePath: CloudFolderCatalog.catalogFileName) {
            _ = try? await send(method: "PUT", url: catURL, contentType: "application/octet-stream",
                                body: CloudFolderCatalog.encode(catalog))
        }

        let objects: [StoredObject] = files.compactMap { f in
            guard let cat = catalog[f.name] else { return nil }
            return StoredObject(
                ref: ObjectRef(provider: .webdav, id: f.name),
                size: f.size,
                sha256: nil,
                date: f.lastModified ?? Date(timeIntervalSince1970: cat.d),
                meta: .caption(cat.c)
            )
        }
        return ObjectPage(objects: objects, next: nil)
    }

    public func read(_ ref: ObjectRef, range: Range<Int64>, priority: Int) async throws -> Data {
        guard ref.provider == .webdav, !ref.id.isEmpty,
              let url = config.itemURL(relativePath: ref.id) else { throw StorageError.notFound }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(credentials.authorizationHeader, forHTTPHeaderField: "Authorization")
        req.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let resp = try await transport.receive(req, keeping: range, priority: DriveProvider.taskPriority(for: priority))
        if resp.status == 404 { throw StorageError.notFound }
        try checkStatus(resp)
        return resp.body
    }

    public func download(_ ref: ObjectRef, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard let info = try await describe(ref) else { throw StorageError.notFound }
        let size = info.size
        let fm = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).part")
        fm.createFile(atPath: staging.path, contents: nil)
        do {
            let out = try FileHandle(forWritingTo: staging)
            defer { try? out.close() }
            let chunk: Int64 = 8 * 1024 * 1024
            var offset: Int64 = 0
            while offset < size {
                try Task.checkCancellation()
                let end = min(size, offset + chunk)
                let data = try await read(ref, range: offset..<end, priority: 24)
                try out.write(contentsOf: data)
                offset = end
                progress(offset)
            }
            try out.close()
            try? fm.removeItem(at: url)
            try fm.moveItem(at: staging, to: url)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    public func exists(_ refs: [ObjectRef]) async throws -> Set<ObjectRef> {
        Set(try await describeAll(refs).keys)
    }

    public func describe(_ ref: ObjectRef) async throws -> ObjectInfo? {
        guard ref.provider == .webdav, !ref.id.isEmpty,
              let url = config.itemURL(relativePath: ref.id) else { return nil }
        let resp = try await send(method: "HEAD", url: url)
        if resp.status == 404 { return nil }
        try checkStatus(resp)
        let size = resp.headers["content-length"].flatMap(Int64.init) ?? 0
        return ObjectInfo(size: size, sha256: nil)
    }

    public func describeAll(_ refs: [ObjectRef]) async throws -> [ObjectRef: ObjectInfo] {
        let mine = Set(refs.filter { $0.provider == .webdav && !$0.id.isEmpty })
        guard !mine.isEmpty else { return [:] }
        if mine.count < 20 {
            var out: [ObjectRef: ObjectInfo] = [:]
            for ref in mine {
                if let info = try await describe(ref) { out[ref] = info }
            }
            return out
        }
        guard let folderURL = config.libraryFolderURL() else { return [:] }
        let propBody = Data("<?xml version=\"1.0\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:getcontentlength/></d:prop></d:propfind>".utf8)
        let resp = try await send(method: "PROPFIND", url: folderURL, contentType: "application/xml", extraHeaders: ["Depth": "1"], body: propBody)
        guard (200..<300).contains(resp.status) else { return [:] }
        let entries = WebDAVPropfindParser.parse(resp.body)
        let byName = Dictionary(uniqueKeysWithValues: entries.filter { !$0.isDirectory }.map { ($0.name, $0) })
        var out: [ObjectRef: ObjectInfo] = [:]
        for ref in mine {
            if let entry = byName[ref.id] {
                out[ref] = ObjectInfo(size: entry.size, sha256: nil)
            }
        }
        return out
    }

    public func delete(_ refs: [ObjectRef]) async throws {
        for ref in refs where ref.provider == .webdav && !ref.id.isEmpty {
            if let metaURL = config.itemURL(relativePath: "\(CloudFolderCatalog.metaFolderName)/\(CloudFolderCatalog.metaFileName(for: ref.id))") {
                _ = try? await send(method: "DELETE", url: metaURL)
            }
            if let objURL = config.itemURL(relativePath: ref.id) {
                let resp = try await send(method: "DELETE", url: objURL)
                if resp.status != 404 { try checkStatus(resp) }
            }
        }
    }

    public func account() async throws -> AccountSummary {
        AccountSummary(displayName: "\(credentials.username)@\(config.displayHost)", freeBytes: nil)
    }

    public func serverTime(timeout: TimeInterval) async -> Date? {
        guard let url = URL(string: config.serverURL) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = max(1, timeout)
        req.setValue(credentials.authorizationHeader, forHTTPHeaderField: "Authorization")
        guard let resp = try? await transport.send(req, body: nil),
              let dateStr = resp.headers["date"] else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: dateStr)
    }

    public func signOut() async throws {}

    public func removeLibrary() async throws {
        guard let folderURL = config.libraryFolderURL() else { return }
        let resp = try await send(method: "DELETE", url: folderURL)
        if resp.status != 404 { try checkStatus(resp) }
    }

    // MARK: - Internal HTTP

    private func mkcol(_ url: URL) async throws {
        let resp = try await send(method: "MKCOL", url: url)
        // 201 Created, 405 Method Not Allowed (already exists), 301/200 (already exists on some NAS servers).
        if [200, 201, 204, 301, 405].contains(resp.status) { return }
        try checkStatus(resp)
    }

    private func send(
        method: String,
        url: URL,
        contentType: String? = nil,
        extraHeaders: [String: String] = [:],
        body: Data? = nil,
        onSendProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> DriveHTTPResponse {
        for attempt in 0...maxRetries {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue(credentials.authorizationHeader, forHTTPHeaderField: "Authorization")
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }

            let resp: DriveHTTPResponse
            do {
                resp = try await transport.send(req, body: body, onSendProgress: onSendProgress)
            } catch is CancellationError {
                throw StorageError.cancelled
            } catch {
                if attempt < maxRetries, let delay = StorageRetry.delay(for: .networkUnavailable, attempt: attempt, jitter: Double.random(in: 0...0.5)) {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw StorageError.networkUnavailable
            }

            if (resp.status == 429 || resp.status == 503 || resp.status >= 500) && resp.status != 507 && attempt < maxRetries {
                let wait = resp.headers["retry-after"].flatMap(Int.init) ?? 0
                let err: StorageError = (resp.status == 429 || resp.status == 503) ? .rateLimited(retryAfterSeconds: wait) : .transientServerError
                if let delay = StorageRetry.delay(for: err, attempt: attempt, jitter: Double.random(in: 0...0.5)) {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
            }
            return resp
        }
        throw StorageError.transientServerError
    }

    private func checkStatus(_ resp: DriveHTTPResponse) throws {
        if (200..<300).contains(resp.status) || resp.status == 207 { return }
        switch resp.status {
        case 401, 403: throw StorageError.authExpired
        case 404: throw StorageError.notFound
        case 429, 503:
            let wait = resp.headers["retry-after"].flatMap(Int.init) ?? 2
            throw StorageError.rateLimited(retryAfterSeconds: max(1, wait))
        case 507: throw StorageError.quotaExceeded
        case 500..<600: throw StorageError.transientServerError
        default: throw StorageError.refused
        }
    }
}
