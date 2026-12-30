import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Dropbox metadata entry returned by `list_folder` / `get_metadata` / `upload`.
public struct DropboxEntry: Equatable, Sendable {
    public var tag: String // "file" or "folder"
    public var id: String
    public var name: String
    public var pathDisplay: String
    public var size: Int64
    public var serverModified: Date?
    public var contentHash: String?

    public var isFolder: Bool { tag == "folder" }
    public var isFile: Bool { tag == "file" }

    public init(tag: String, id: String, name: String, pathDisplay: String, size: Int64 = 0,
                serverModified: Date? = nil, contentHash: String? = nil) {
        self.tag = tag
        self.id = id
        self.name = name
        self.pathDisplay = pathDisplay
        self.size = size
        self.serverModified = serverModified
        self.contentHash = contentHash
    }
}

public struct DropboxListPage: Sendable {
    public var entries: [DropboxEntry]
    public var cursor: String
    public var hasMore: Bool
}

public struct DropboxAccount: Equatable, Sendable {
    public var displayName: String
    public var freeBytes: Int64?
    public var serverTime: Date?
}

/// Dropbox HTTP API v2 client over `DriveTransport` (zero external dependencies, AGENTS.md 7).
/// Follows rclone prior-art lessons (docs/phase2/PRIOR_ART.md):
/// - ASCII-escapes `Dropbox-API-Arg` JSON headers so non-ASCII folder names never trigger HTTP 400.
/// - Uses `/files/upload` for <= 8 MiB (1 RTT) and `upload_session/start` + `append_v2` + `finish` (8 MiB chunks)
///   for larger files with automatic `incorrect_offset` recovery on connection resets.
/// - Honors `Retry-After` strictly on HTTP 429 `too_many_requests` and retries `too_many_write_operations` locks.
public struct DropboxClient: Sendable {
    public static let apiBase = URL(string: "https://api.dropboxapi.com/2")!
    public static let contentBase = URL(string: "https://content.dropboxapi.com/2")!
    /// 8 MiB chunk size (exact multiple of 4 MiB, matching Dropbox's `content_hash` block size & session guidance).
    public static let chunkSize = 8 * 1024 * 1024
    /// Single-shot `/files/upload` ceiling (Dropbox allows 150 MiB; 8 MiB keeps memory flat and enables progress).
    public static let simpleUploadLimit: Int64 = 8 * 1024 * 1024

    let transport: DriveTransport
    let tokens: DriveTokenSource
    let apiBase: URL
    let contentBase: URL
    let maxRetries: Int

    public init(
        transport: DriveTransport,
        tokens: DriveTokenSource,
        apiBase: URL = DropboxClient.apiBase,
        contentBase: URL = DropboxClient.contentBase,
        maxRetries: Int = 5
    ) {
        self.transport = transport
        self.tokens = tokens
        self.apiBase = apiBase
        self.contentBase = contentBase
        self.maxRetries = maxRetries
    }

    // MARK: - Folders & Metadata

    public func getMetadata(path: String) async throws -> DropboxEntry? {
        let resp = try await rpc("files/get_metadata", body: ["path": path, "include_deleted": false])
        if resp.status == 409, Self.isNotFound(resp.body) { return nil }
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let entry = Self.parseEntry(json) else {
            throw StorageError.transientServerError
        }
        return entry
    }

    public func createFolder(path: String) async throws -> DropboxEntry {
        let resp = try await rpc("files/create_folder_v2", body: ["path": path, "autorename": false])
        if resp.status == 409, Self.errorSummary(resp.body).contains("path/conflict/folder") {
            if let existing = try await getMetadata(path: path) { return existing }
        }
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body),
              let meta = json["metadata"] as? [String: Any],
              let entry = Self.parseEntry(meta, defaultTag: "folder") else {
            throw StorageError.transientServerError
        }
        return entry
    }

    public func move(from fromPath: String, to toPath: String) async throws -> DropboxEntry {
        let resp = try await rpc("files/move_v2", body: [
            "from_path": fromPath,
            "to_path": toPath,
            "autorename": false,
        ])
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body),
              let meta = json["metadata"] as? [String: Any],
              let entry = Self.parseEntry(meta) else {
            throw StorageError.transientServerError
        }
        return entry
    }

    public func listFolder(path: String, recursive: Bool = false, limit: Int = 2000) async throws -> DropboxListPage {
        let resp = try await rpc("files/list_folder", body: [
            "path": path,
            "recursive": recursive,
            "include_deleted": false,
            "limit": min(max(limit, 1), 2000),
        ])
        if resp.status == 409, Self.isNotFound(resp.body) {
            return DropboxListPage(entries: [], cursor: "", hasMore: false)
        }
        try Self.check(resp)
        return try Self.parseListPage(resp.body)
    }

    public func listFolderContinue(cursor: String) async throws -> DropboxListPage {
        let resp = try await rpc("files/list_folder/continue", body: ["cursor": cursor])
        try Self.check(resp)
        return try Self.parseListPage(resp.body)
    }

    public func delete(path: String) async throws {
        let resp = try await rpc("files/delete_v2", body: ["path": path])
        if resp.status == 409, Self.isNotFound(resp.body) { return }
        try Self.check(resp)
    }

    // MARK: - Upload & Download

    public func uploadData(_ data: Data, to path: String) async throws -> DropboxEntry {
        let arg: [String: Any] = [
            "path": path,
            "mode": "overwrite",
            "autorename": false,
            "mute": true,
            "strict_conflict": false,
        ]
        let resp = try await contentPost("files/upload", arg: arg, body: data, onSendProgress: nil)
        try Self.check(resp)
        guard let json = Self.jsonDict(resp.body), let entry = Self.parseEntry(json, defaultTag: "file") else {
            throw StorageError.transientServerError
        }
        return entry
    }

    public func uploadFile(
        _ fileURL: URL,
        size: Int64,
        to path: String,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> DropboxEntry {
        if size <= Self.simpleUploadLimit {
            let data = try Data(contentsOf: fileURL)
            guard Int64(data.count) == size else { throw StorageError.integrityMismatch }
            let arg: [String: Any] = [
                "path": path,
                "mode": "overwrite",
                "autorename": false,
                "mute": true,
                "strict_conflict": false,
            ]
            let resp = try await contentPost("files/upload", arg: arg, body: data, onSendProgress: progress)
            try Self.check(resp)
            guard let json = Self.jsonDict(resp.body), let entry = Self.parseEntry(json, defaultTag: "file") else {
                throw StorageError.transientServerError
            }
            progress(size)
            return entry
        }

        // Chunked upload session (> 8 MiB) with `incorrect_offset` recovery (rclone prior art).
        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { try? fh.close() }

        let firstLen = Int(min(Int64(Self.chunkSize), size))
        try fh.seek(toOffset: 0)
        let firstChunk = try fh.read(upToCount: firstLen) ?? Data()
        guard firstChunk.count == firstLen else { throw StorageError.integrityMismatch }

        let startResp = try await contentPost(
            "files/upload_session/start",
            arg: ["close": false],
            body: firstChunk,
            onSendProgress: { sent in progress(min(size, sent)) }
        )
        try Self.check(startResp)
        guard let startJSON = Self.jsonDict(startResp.body),
              let sessionId = startJSON["session_id"] as? String, !sessionId.isEmpty else {
            throw StorageError.transientServerError
        }

        var offset = Int64(firstChunk.count)
        progress(offset)

        while offset < size {
            try Task.checkCancellation()
            let remaining = size - offset
            let isLast = remaining <= Int64(Self.chunkSize)
            let chunkLen = Int(min(Int64(Self.chunkSize), remaining))
            try fh.seek(toOffset: UInt64(offset))
            let chunk = try fh.read(upToCount: chunkLen) ?? Data()
            guard chunk.count == chunkLen else { throw StorageError.integrityMismatch }

            let baseOffset = offset
            if isLast {
                let finishArg: [String: Any] = [
                    "cursor": ["session_id": sessionId, "offset": offset],
                    "commit": [
                        "path": path,
                        "mode": "overwrite",
                        "autorename": false,
                        "mute": true,
                        "strict_conflict": false,
                    ],
                ]
                let finishResp = try await contentPost(
                    "files/upload_session/finish",
                    arg: finishArg,
                    body: chunk,
                    onSendProgress: { sent in progress(min(size, baseOffset + sent)) }
                )
                if finishResp.status == 409, let corrected = Self.incorrectOffset(finishResp.body) {
                    offset = corrected
                    continue
                }
                try Self.check(finishResp)
                guard let json = Self.jsonDict(finishResp.body),
                      let entry = Self.parseEntry(json, defaultTag: "file") else {
                    throw StorageError.transientServerError
                }
                progress(size)
                return entry
            } else {
                let appendArg: [String: Any] = [
                    "cursor": ["session_id": sessionId, "offset": offset],
                    "close": false,
                ]
                let appendResp = try await contentPost(
                    "files/upload_session/append_v2",
                    arg: appendArg,
                    body: chunk,
                    onSendProgress: { sent in progress(min(size, baseOffset + sent)) }
                )
                if appendResp.status == 409, let corrected = Self.incorrectOffset(appendResp.body) {
                    offset = corrected
                    continue
                }
                try Self.check(appendResp)
                offset += Int64(chunk.count)
                progress(offset)
            }
        }
        throw StorageError.integrityMismatch
    }

    public func download(path: String, range: Range<Int64>? = nil, priority: Float = 0.5) async throws -> Data {
        let arg = try Self.asciiHeaderJSON(["path": path])
        let url = contentBase.appendingPathComponent("files/download")
        let resp = try await withRetry { token in
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue(arg, forHTTPHeaderField: "Dropbox-API-Arg")
            if let range {
                req.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
                return try await self.transport.receive(req, keeping: range, priority: priority)
            } else {
                return try await self.transport.send(req, body: Data())
            }
        }
        if resp.status == 409, Self.isNotFound(resp.body) { throw StorageError.notFound }
        try Self.check(resp)
        return resp.body
    }

    // MARK: - Account & Quota

    public func account(timeout: TimeInterval? = nil) async throws -> DropboxAccount {
        let acctResp = try await rpc("users/get_current_account", body: nil, timeout: timeout)
        try Self.check(acctResp)
        let acctJSON = Self.jsonDict(acctResp.body) ?? [:]
        let nameObj = acctJSON["name"] as? [String: Any]
        let displayName = (acctJSON["email"] as? String)
            ?? (nameObj?["display_name"] as? String)
            ?? "Dropbox"
        let serverTime = acctResp.headers["date"].flatMap(Self.parseHTTPDate)

        var freeBytes: Int64?
        if let spaceResp = try? await rpc("users/get_space_usage", body: nil, timeout: timeout),
           spaceResp.status == 200,
           let spaceJSON = Self.jsonDict(spaceResp.body),
           let used = (spaceJSON["used"] as? NSNumber)?.int64Value,
           let allocation = spaceJSON["allocation"] as? [String: Any],
           let allocated = (allocation["allocated"] as? NSNumber)?.int64Value {
            freeBytes = max(0, allocated - used)
        }
        return DropboxAccount(displayName: displayName, freeBytes: freeBytes, serverTime: serverTime)
    }

    // MARK: - Transport + Retry

    private func rpc(_ endpoint: String, body: [String: Any]?, timeout: TimeInterval? = nil) async throws -> DriveHTTPResponse {
        let url = apiBase.appendingPathComponent(endpoint)
        let payload: Data? = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await withRetry { token in
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let timeout { req.timeoutInterval = max(1, timeout) }
            if let payload {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                return try await self.transport.send(req, body: payload)
            } else {
                return try await self.transport.send(req, body: nil)
            }
        }
    }

    private func contentPost(
        _ endpoint: String,
        arg: [String: Any],
        body: Data,
        onSendProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> DriveHTTPResponse {
        let url = contentBase.appendingPathComponent(endpoint)
        let argHeader = try Self.asciiHeaderJSON(arg)
        return try await withRetry { token in
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue(argHeader, forHTTPHeaderField: "Dropbox-API-Arg")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            return try await self.transport.send(req, body: body, onSendProgress: onSendProgress)
        }
    }

    private func withRetry(_ call: @escaping (String) async throws -> DriveHTTPResponse) async throws -> DriveHTTPResponse {
        var refreshed = false
        for attempt in 0...maxRetries {
            let token = try await tokens.accessToken(forceRefresh: refreshed)
            let resp: DriveHTTPResponse
            do {
                resp = try await call(token)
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

    // MARK: - Helpers

    /// Dropbox requires `Dropbox-API-Arg` to contain strictly ASCII characters (`\uXXXX` escaped).
    static func asciiHeaderJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        let raw = String(decoding: data, as: UTF8.self)
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if scalar.value >= 0x7F {
                for unit in String(scalar).utf16 {
                    out += String(format: "\\u%04x", unit)
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func jsonDict(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func errorSummary(_ data: Data) -> String {
        (jsonDict(data)?["error_summary"] as? String ?? "").lowercased()
    }

    private static func isNotFound(_ data: Data) -> Bool {
        let s = errorSummary(data)
        return s.contains("not_found")
    }

    private static func incorrectOffset(_ data: Data) -> Int64? {
        guard let dict = jsonDict(data),
              let err = dict["error"] as? [String: Any],
              (err[".tag"] as? String) == "incorrect_offset",
              let correct = (err["correct_offset"] as? NSNumber)?.int64Value else {
            return nil
        }
        return correct
    }

    private static func retryableError(_ resp: DriveHTTPResponse) -> StorageError? {
        if resp.status == 429 {
            let headerWait = resp.headers["retry-after"].flatMap(Int.init)
            let jsonWait = ((jsonDict(resp.body)?["error"] as? [String: Any])?["retry_after"] as? NSNumber)?.intValue
            return .rateLimited(retryAfterSeconds: max(headerWait ?? jsonWait ?? 2, 1))
        }
        if resp.status == 409 && errorSummary(resp.body).contains("too_many_write_operations") {
            return .rateLimited(retryAfterSeconds: 2)
        }
        if resp.status >= 500 {
            return .transientServerError
        }
        return nil
    }

    private static func check(_ resp: DriveHTTPResponse) throws {
        if (200..<300).contains(resp.status) { return }
        if resp.status == 401 { throw StorageError.authExpired }
        if resp.status == 403 { throw StorageError.authRevoked }
        if resp.status == 429 {
            let wait = resp.headers["retry-after"].flatMap(Int.init) ?? 2
            throw StorageError.rateLimited(retryAfterSeconds: max(wait, 1))
        }
        if resp.status == 409 {
            let summary = errorSummary(resp.body)
            if summary.contains("insufficient_space") { throw StorageError.quotaExceeded }
            if summary.contains("not_found") { throw StorageError.notFound }
            if summary.contains("too_many_write_operations") { throw StorageError.rateLimited(retryAfterSeconds: 2) }
            throw StorageError.refused
        }
        if resp.status >= 500 { throw StorageError.transientServerError }
        throw StorageError.refused
    }

    private static func parseEntry(_ json: [String: Any], defaultTag: String? = nil) -> DropboxEntry? {
        guard let id = json["id"] as? String,
              let name = json["name"] as? String else { return nil }
        let tag = (json[".tag"] as? String) ?? defaultTag ?? "file"
        let pathDisplay = (json["path_display"] as? String) ?? (json["path_lower"] as? String) ?? "/\(name)"
        let size = (json["size"] as? NSNumber)?.int64Value ?? 0
        let modified = (json["server_modified"] as? String).flatMap(DriveFormat.date)
        let hash = json["content_hash"] as? String
        return DropboxEntry(tag: tag, id: id, name: name, pathDisplay: pathDisplay,
                            size: size, serverModified: modified, contentHash: hash)
    }

    private static func parseListPage(_ data: Data) throws -> DropboxListPage {
        guard let json = jsonDict(data),
              let rawEntries = json["entries"] as? [[String: Any]],
              let cursor = json["cursor"] as? String else {
            throw StorageError.transientServerError
        }
        let entries = rawEntries.compactMap { parseEntry($0) }
        let hasMore = (json["has_more"] as? Bool) ?? false
        return DropboxListPage(entries: entries, cursor: cursor, hasMore: hasMore)
    }

    private static func parseHTTPDate(_ value: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: value)
    }
}
