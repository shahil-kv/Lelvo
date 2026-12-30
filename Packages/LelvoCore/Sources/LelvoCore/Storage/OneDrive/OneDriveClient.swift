import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Microsoft Graph `driveItem` metadata parsed for OneDrive Personal AppFolder operations.
public struct OneDriveItem: Equatable, Sendable {
    public var id: String
    public var name: String
    public var size: Int64
    public var isFolder: Bool
    public var createdTime: Date?
    public var quickXorHash: String?
    public var sha256Hash: String?
    public var downloadURL: String?

    public init(
        id: String,
        name: String,
        size: Int64 = 0,
        isFolder: Bool = false,
        createdTime: Date? = nil,
        quickXorHash: String? = nil,
        sha256Hash: String? = nil,
        downloadURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.size = size
        self.isFolder = isFolder
        self.createdTime = createdTime
        self.quickXorHash = quickXorHash
        self.sha256Hash = sha256Hash
        self.downloadURL = downloadURL
    }
}

public struct OneDriveListPage: Sendable {
    public var items: [OneDriveItem]
    public var nextLink: String?
}

public struct OneDriveAccount: Equatable, Sendable {
    public var displayName: String
    public var freeBytes: Int64?
    public var serverTime: Date?
}

/// Microsoft Graph v1.0 OneDrive Personal client over `DriveTransport` (zero dependencies, AGENTS.md 7).
/// Follows rclone prior-art lessons (docs/phase2/PRIOR_ART.md):
/// - Targets `/me/drive/special/approot` (`Files.ReadWrite.AppFolder`).
/// - Simple `PUT .../content` for <= 4 MiB; resumable `createUploadSession` with 10 MiB chunks (exact multiple of
///   Microsoft's required 320 KiB granularity) and NO `Authorization` header on `uploadUrl` (avoids `401 BadContextToken`).
/// - Caches short-lived `@microsoft.graph.downloadUrl` CDN links per item for fast HTTP `Range` streaming and
///   refreshes automatically on 401/403.
public struct OneDriveClient: Sendable {
    public static let graphBase = URL(string: "https://graph.microsoft.com/v1.0")!
    /// 4 MiB single-request PUT ceiling documented by Microsoft Graph.
    public static let simpleUploadLimit: Int64 = 4 * 1024 * 1024
    /// 10 MiB = 32 * 320 KiB (strictly a multiple of Microsoft Graph's 327,680-byte fragment requirement).
    public static let chunkSize = 32 * 320 * 1024

    private final class DownloadURLCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (url: URL, expiresAt: Date)] = [:]

        func get(_ itemId: String) -> URL? {
            lock.withLock {
                guard let entry = entries[itemId], entry.expiresAt > Date() else { return nil }
                return entry.url
            }
        }

        func set(_ itemId: String, url: URL) {
            lock.withLock {
                // Microsoft download URLs stay valid ~1 hour; cache for 25 minutes with automatic 401/403 refresh.
                if entries.count > 2000 { entries.removeAll(keepingCapacity: true) }
                entries[itemId] = (url, Date().addingTimeInterval(25 * 60))
            }
        }

        func invalidate(_ itemId: String) {
            lock.withLock { _ = entries.removeValue(forKey: itemId) }
        }
    }

    let transport: DriveTransport
    let tokens: DriveTokenSource
    let base: URL
    let maxRetries: Int
    private let downloadURLs = DownloadURLCache()

    public init(
        transport: DriveTransport,
        tokens: DriveTokenSource,
        base: URL = OneDriveClient.graphBase,
        maxRetries: Int = 5
    ) {
        self.transport = transport
        self.tokens = tokens
        self.base = base
        self.maxRetries = maxRetries
    }

    // MARK: - App Root & Folders

    public func appRoot() async throws -> OneDriveItem {
        let resp = try await graphRequest(method: "GET", path: "/me/drive/special/approot")
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let item = Self.parseItem(json) else {
            throw StorageError.transientServerError
        }
        return item
    }

    public func item(id: String) async throws -> OneDriveItem? {
        let resp = try await graphRequest(
            method: "GET",
            path: "/me/drive/items/\(Self.encodeSegment(id))"
        )
        if resp.status == 404 { return nil }
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let item = Self.parseItem(json) else {
            throw StorageError.transientServerError
        }
        if let raw = item.downloadURL, let url = URL(string: raw) {
            downloadURLs.set(item.id, url: url)
        }
        return item
    }

    public func child(named name: String, in parentId: String) async throws -> OneDriveItem? {
        let resp = try await graphRequest(
            method: "GET",
            path: "/me/drive/items/\(Self.encodeSegment(parentId)):/\(Self.encodeSegment(name))"
        )
        if resp.status == 404 { return nil }
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let item = Self.parseItem(json) else {
            throw StorageError.transientServerError
        }
        if let raw = item.downloadURL, let url = URL(string: raw) {
            downloadURLs.set(item.id, url: url)
        }
        return item
    }

    public func createFolder(named name: String, in parentId: String) async throws -> OneDriveItem {
        let payload: [String: Any] = [
            "name": name,
            "folder": [String: Any](),
            "@microsoft.graph.conflictBehavior": "fail",
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let resp = try await graphRequest(
            method: "POST",
            path: "/me/drive/items/\(Self.encodeSegment(parentId))/children",
            contentType: "application/json",
            body: body
        )
        if resp.status == 409, let existing = try await child(named: name, in: parentId) {
            return existing
        }
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let item = Self.parseItem(json) else {
            throw StorageError.transientServerError
        }
        return item
    }

    public func rename(itemId: String, to newName: String) async throws -> OneDriveItem {
        let body = try JSONSerialization.data(withJSONObject: ["name": newName])
        let resp = try await graphRequest(
            method: "PATCH",
            path: "/me/drive/items/\(Self.encodeSegment(itemId))",
            contentType: "application/json",
            body: body
        )
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let item = Self.parseItem(json) else {
            throw StorageError.transientServerError
        }
        return item
    }

    public func listChildren(folderId: String, nextLink: String? = nil, pageSize: Int = 200) async throws -> OneDriveListPage {
        let resp: DriveHTTPResponse
        if let nextLink, let url = URL(string: nextLink) {
            resp = try await graphRequest(method: "GET", url: url)
        } else {
            let top = min(max(pageSize, 1), 200)
            let path = "/me/drive/items/\(Self.encodeSegment(folderId))/children?$top=\(top)&$select=id,name,size,folder,file,createdDateTime"
            resp = try await graphRequest(method: "GET", path: path)
        }
        if resp.status == 404 {
            throw StorageError.libraryUnavailable
        }
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body),
              let values = json["value"] as? [[String: Any]] else {
            throw StorageError.transientServerError
        }
        let items = values.compactMap(Self.parseItem)
        let next = json["@odata.nextLink"] as? String
        return OneDriveListPage(items: items, nextLink: next)
    }

    public func delete(itemId: String) async throws {
        let resp = try await graphRequest(
            method: "DELETE",
            path: "/me/drive/items/\(Self.encodeSegment(itemId))"
        )
        if resp.status == 404 { return }
        try Self.check(resp)
        downloadURLs.invalidate(itemId)
    }

    // MARK: - Uploads

    public func uploadData(_ data: Data, named name: String, in parentId: String) async throws -> OneDriveItem {
        let resp = try await graphRequest(
            method: "PUT",
            path: "/me/drive/items/\(Self.encodeSegment(parentId)):/\(Self.encodeSegment(name)):/content",
            contentType: "application/octet-stream",
            body: data
        )
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let item = Self.parseItem(json) else {
            throw StorageError.transientServerError
        }
        return item
    }

    public func uploadFile(
        _ fileURL: URL,
        size: Int64,
        named name: String,
        in parentId: String,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> OneDriveItem {
        if size <= Self.simpleUploadLimit {
            let data = try Data(contentsOf: fileURL)
            guard Int64(data.count) == size else { throw StorageError.integrityMismatch }
            let resp = try await graphRequest(
                method: "PUT",
                path: "/me/drive/items/\(Self.encodeSegment(parentId)):/\(Self.encodeSegment(name)):/content",
                contentType: "application/octet-stream",
                body: data,
                onSendProgress: progress
            )
            try Self.check(resp)
            guard let json = Self.jsonDict(resp.body), let item = Self.parseItem(json) else {
                throw StorageError.transientServerError
            }
            progress(size)
            return item
        }

        // Resumable upload session (> 4 MiB). 10 MiB chunks (multiple of 320 KiB), NO Authorization header on uploadUrl.
        let sessionPayload: [String: Any] = [
            "item": ["@microsoft.graph.conflictBehavior": "replace", "name": name],
        ]
        let sessionBody = try JSONSerialization.data(withJSONObject: sessionPayload)
        let sessionResp = try await graphRequest(
            method: "POST",
            path: "/me/drive/items/\(Self.encodeSegment(parentId)):/\(Self.encodeSegment(name)):/createUploadSession",
            contentType: "application/json",
            body: sessionBody
        )
        try Self.check(sessionResp)
        guard let sessionJSON = Self.jsonDict(sessionResp.body),
              let uploadURLString = sessionJSON["uploadUrl"] as? String,
              let uploadURL = URL(string: uploadURLString) else {
            throw StorageError.transientServerError
        }

        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { try? fh.close() }

        var offset: Int64 = 0
        while offset < size {
            try Task.checkCancellation()
            let remaining = size - offset
            let chunkLen = Int(min(Int64(Self.chunkSize), remaining))
            try fh.seek(toOffset: UInt64(offset))
            let chunk = try fh.read(upToCount: chunkLen) ?? Data()
            guard chunk.count == chunkLen else { throw StorageError.integrityMismatch }

            let endByte = offset + Int64(chunk.count) - 1
            let baseOffset = offset
            let chunkResp = try await sendPreAuthenticated(url: uploadURL, method: "PUT", headers: [
                "Content-Range": "bytes \(offset)-\(endByte)/\(size)",
                "Content-Type": "application/octet-stream",
            ], body: chunk, onSendProgress: { sent in
                progress(min(size, baseOffset + sent))
            })
            try Self.check(chunkResp)
            offset += Int64(chunk.count)
            progress(offset)

            if offset >= size {
                guard let json = Self.jsonDict(chunkResp.body), let item = Self.parseItem(json) else {
                    throw StorageError.transientServerError
                }
                return item
            }
        }
        throw StorageError.integrityMismatch
    }

    // MARK: - Downloads & Range Streaming

    public func download(itemId: String, range: Range<Int64>? = nil, priority: Float = 0.5) async throws -> Data {
        for attempt in 0...1 {
            let cdnURL: URL
            if attempt == 0, let cached = downloadURLs.get(itemId) {
                cdnURL = cached
            } else {
                guard let meta = try await item(id: itemId),
                      let raw = meta.downloadURL,
                      let url = URL(string: raw) else {
                    throw StorageError.notFound
                }
                downloadURLs.set(itemId, url: url)
                cdnURL = url
            }

            let resp = try await receivePreAuthenticated(url: cdnURL, range: range, priority: priority)
            if (resp.status == 401 || resp.status == 403) && attempt == 0 {
                // Short-lived downloadUrl expired or hit Microsoft CDN BadContextToken: refresh once.
                downloadURLs.invalidate(itemId)
                continue
            }
            if resp.status == 404 { throw StorageError.notFound }
            try Self.check(resp)
            return resp.body
        }
        throw StorageError.transientServerError
    }

    public func downloadChild(named name: String, in parentId: String) async throws -> Data? {
        guard let meta = try await child(named: name, in: parentId) else { return nil }
        return try await download(itemId: meta.id, range: nil, priority: 0.5)
    }

    // MARK: - Account & Quota

    public func account(timeout: TimeInterval? = nil) async throws -> OneDriveAccount {
        let driveResp = try await graphRequest(method: "GET", path: "/me/drive?$select=owner,quota", timeout: timeout)
        try Self.check(driveResp)
        let driveJSON = Self.jsonDict(driveResp.body) ?? [:]
        let serverTime = driveResp.headers["date"].flatMap(Self.parseHTTPDate)
        let quota = driveJSON["quota"] as? [String: Any]
        let freeBytes = (quota?["remaining"] as? NSNumber)?.int64Value

        var displayName = ((driveJSON["owner"] as? [String: Any])?["user"] as? [String: Any])?["displayName"] as? String
        if let meResp = try? await graphRequest(method: "GET", path: "/me?$select=displayName,userPrincipalName,mail", timeout: timeout),
           meResp.status == 200,
           let meJSON = Self.jsonDict(meResp.body) {
            displayName = (meJSON["mail"] as? String)
                ?? (meJSON["userPrincipalName"] as? String)
                ?? (meJSON["displayName"] as? String)
                ?? displayName
        }
        return OneDriveAccount(displayName: displayName ?? "OneDrive", freeBytes: freeBytes, serverTime: serverTime)
    }

    // MARK: - Transport & Retries

    private func graphRequest(
        method: String,
        path: String,
        contentType: String? = nil,
        body: Data? = nil,
        timeout: TimeInterval? = nil,
        onSendProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> DriveHTTPResponse {
        let baseStr = base.absoluteString.hasSuffix("/") ? String(base.absoluteString.dropLast()) : base.absoluteString
        guard let url = URL(string: baseStr + path) else { throw StorageError.refused }
        return try await graphRequest(method: method, url: url, contentType: contentType, body: body, timeout: timeout, onSendProgress: onSendProgress)
    }

    private func graphRequest(
        method: String,
        url: URL,
        contentType: String? = nil,
        body: Data? = nil,
        timeout: TimeInterval? = nil,
        onSendProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> DriveHTTPResponse {
        var refreshed = false
        for attempt in 0...maxRetries {
            let token = try await tokens.accessToken(forceRefresh: refreshed)
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            if let timeout { req.timeoutInterval = max(1, timeout) }

            let resp: DriveHTTPResponse
            do {
                resp = try await transport.send(req, body: body, onSendProgress: onSendProgress)
            } catch is CancellationError {
                throw StorageError.cancelled
            } catch let error as StorageError {
                throw error
            } catch {
                if attempt < maxRetries, let delay = StorageRetry.delay(for: .networkUnavailable, attempt: attempt, jitter: Double.random(in: 0...0.5)) {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw StorageError.networkUnavailable
            }

            if resp.status == 401 && !refreshed {
                refreshed = true
                continue
            }
            if let retryErr = Self.retryableError(resp), attempt < maxRetries,
               let delay = StorageRetry.delay(for: retryErr, attempt: attempt, jitter: Double.random(in: 0...0.5)) {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                continue
            }
            return resp
        }
        throw StorageError.transientServerError
    }

    private func sendPreAuthenticated(
        url: URL,
        method: String,
        headers: [String: String],
        body: Data?,
        onSendProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> DriveHTTPResponse {
        for attempt in 0...maxRetries {
            var req = URLRequest(url: url)
            req.httpMethod = method
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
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
            if let retryErr = Self.retryableError(resp), attempt < maxRetries,
               let delay = StorageRetry.delay(for: retryErr, attempt: attempt, jitter: Double.random(in: 0...0.5)) {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                continue
            }
            return resp
        }
        throw StorageError.transientServerError
    }

    private func receivePreAuthenticated(url: URL, range: Range<Int64>?, priority: Float) async throws -> DriveHTTPResponse {
        for attempt in 0...maxRetries {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            let resp: DriveHTTPResponse
            do {
                if let range {
                    req.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
                    resp = try await transport.receive(req, keeping: range, priority: priority)
                } else {
                    resp = try await transport.send(req, body: nil)
                }
            } catch is CancellationError {
                throw StorageError.cancelled
            } catch {
                if attempt < maxRetries, let delay = StorageRetry.delay(for: .networkUnavailable, attempt: attempt, jitter: Double.random(in: 0...0.5)) {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw StorageError.networkUnavailable
            }
            if let retryErr = Self.retryableError(resp), attempt < maxRetries,
               let delay = StorageRetry.delay(for: retryErr, attempt: attempt, jitter: Double.random(in: 0...0.5)) {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                continue
            }
            return resp
        }
        throw StorageError.transientServerError
    }

    // MARK: - Helpers

    private static func encodeSegment(_ segment: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/:?#[]@!$&'()*+,;=")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    private static func jsonDict(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func retryableError(_ resp: DriveHTTPResponse) -> StorageError? {
        if resp.status == 429 || resp.status == 503 {
            let wait = resp.headers["retry-after"].flatMap(Int.init) ?? 2
            return .rateLimited(retryAfterSeconds: max(wait, 1))
        }
        if resp.status >= 500 && resp.status != 507 {
            return .transientServerError
        }
        return nil
    }

    private static func check(_ resp: DriveHTTPResponse) throws {
        if (200..<300).contains(resp.status) { return }
        if resp.status == 401 { throw StorageError.authExpired }
        if resp.status == 403 { throw StorageError.authRevoked }
        if resp.status == 404 { throw StorageError.notFound }
        if resp.status == 429 || resp.status == 503 {
            let wait = resp.headers["retry-after"].flatMap(Int.init) ?? 2
            throw StorageError.rateLimited(retryAfterSeconds: max(wait, 1))
        }
        if resp.status == 507 { throw StorageError.quotaExceeded }
        if resp.status >= 500 { throw StorageError.transientServerError }
        throw StorageError.refused
    }

    private static func parseItem(_ json: [String: Any]) -> OneDriveItem? {
        guard let id = json["id"] as? String,
              let name = json["name"] as? String else { return nil }
        let size = (json["size"] as? NSNumber)?.int64Value ?? 0
        let isFolder = json["folder"] != nil
        let created = (json["createdDateTime"] as? String).flatMap(DriveFormat.date)
        let hashes = (json["file"] as? [String: Any])?["hashes"] as? [String: Any]
        let quickXor = hashes?["quickXorHash"] as? String
        let sha256 = hashes?["sha256Hash"] as? String
        let downloadURL = json["@microsoft.graph.downloadUrl"] as? String
        return OneDriveItem(
            id: id,
            name: name,
            size: size,
            isFolder: isFolder,
            createdTime: created,
            quickXorHash: quickXor,
            sha256Hash: sha256,
            downloadURL: downloadURL
        )
    }

    private static func parseHTTPDate(_ value: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: value)
    }
}
