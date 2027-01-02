import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Google Drive API v3 over plain HTTP (docs/phase2/phase-3-drive.md, "Provider details"). No Google SDK (AGENTS.md 7).
// Tokens, session URIs and file ids never reach a log line: errors carry Drive's `reason` and the status only.

/// One HTTP answer. Header names are lowercased.
public struct DriveHTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.body = body
    }
}

/// Sends one request. Throws only for "no answer" (offline, timeout); any HTTP status is a response.
public protocol DriveTransport: Sendable {
    func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse
    /// Sends one request while reporting real upload bytes as they leave the network socket.
    func send(_ request: URLRequest, body: Data?, onSendProgress: (@Sendable (Int64) -> Void)?) async throws -> DriveHTTPResponse
    /// A ranged GET. When the server ignores `Range` and answers 200 with the whole file, only the bytes of `range`
    /// are kept and the rest is never held (EDGE_CASES F7: a part can be 2 GB); any other answer comes as it is.
    func receive(_ request: URLRequest, keeping range: Range<Int64>) async throws -> DriveHTTPResponse
    /// Same as `receive(_:keeping:)` with an HTTP/2 `URLSessionTask` priority (`0...1`), so urgent viewer reads
    /// preempt background thumbnails and prefetches on the same connection.
    func receive(_ request: URLRequest, keeping range: Range<Int64>, priority: Float) async throws -> DriveHTTPResponse
}

extension DriveTransport {
    public func send(_ request: URLRequest, body: Data?, onSendProgress: (@Sendable (Int64) -> Void)?) async throws -> DriveHTTPResponse {
        try await send(request, body: body)
    }

    /// For transports that hold the whole answer anyway (tests): cut a 200 down to `range`.
    public func receive(_ request: URLRequest, keeping range: Range<Int64>) async throws -> DriveHTTPResponse {
        var r = try await send(request, body: nil)
        if r.status == 200 { r.body = DriveClient.window(r.body, range) }
        return r
    }

    public func receive(_ request: URLRequest, keeping range: Range<Int64>, priority: Float) async throws -> DriveHTTPResponse {
        try await receive(request, keeping: range)
    }
}

/// The signed-in Google account's access token. Throws `StorageError.authRevoked` when the grant is gone
/// (`invalid_grant`: the user removed access, or revoked it on another device; spike 3.1), `.authExpired` when there
/// is no token on this device.
public protocol DriveTokenSource: Sendable {
    func accessToken(forceRefresh: Bool) async throws -> String
}

/// Saved resumable-upload session URIs, so an upload continues after the app was killed (valid about a week).
/// The URI lets anyone holding it upload into that session: keep it out of logs and backups.
public protocol DriveUploadSessionStore: Sendable {
    func session(for key: String) -> String?
    func save(_ uri: String, for key: String)
    func clear(_ key: String)
}

public final class InMemoryDriveUploadSessions: DriveUploadSessionStore, @unchecked Sendable {
    private var map: [String: String] = [:]
    private let lock = NSLock()
    public init() {}
    public func session(for key: String) -> String? { lock.withLock { map[key] } }
    public func save(_ uri: String, for key: String) { lock.withLock { map[key] = uri } }
    public func clear(_ key: String) { lock.withLock { map[key] = nil } }
}

/// What Drive says about one file.
public struct DriveFile: Equatable, Sendable {
    public var id: String
    public var name: String
    public var size: Int64?
    public var sha256: String?
    public var description: String?
    public var createdTime: Date?
    public var modifiedTime: Date?
    public var trashed: Bool
    /// Lelvo's hidden tags. Only apps of Lelvo's Cloud project see them; the Drive website shows no way to edit them.
    public var appProperties: [String: String]
    public var parents: [String]

    public init(id: String, name: String, size: Int64? = nil, sha256: String? = nil, description: String? = nil,
                createdTime: Date? = nil, modifiedTime: Date? = nil, trashed: Bool = false, appProperties: [String: String] = [:], parents: [String] = []) {
        self.id = id
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.description = description
        self.createdTime = createdTime
        self.modifiedTime = modifiedTime
        self.trashed = trashed
        self.appProperties = appProperties
        self.parents = parents
    }
}

public struct DriveFilePage: Sendable {
    public var files: [DriveFile]
    public var nextPageToken: String?
}

public struct DriveAbout: Equatable, Sendable {
    public var displayName: String
    public var limit: Int64?
    public var usage: Int64
    public var serverTime: Date?

    /// nil when the account has no limit (some Workspace plans).
    public var freeBytes: Int64? { limit.map { max(0, $0 - usage) } }
}

public struct DriveClient: Sendable {
    public static let apiBase = URL(string: "https://www.googleapis.com")!
    /// 8 MiB: Drive wants multiples of 256 KiB; spike 3.1 used 8 MiB chunks.
    public static let chunkSize = 8 << 20
    /// 5 MiB: Google Drive's documented ceiling for single-request `uploadType=multipart` (1 RTT instead of 2).
    public static let multipartLimit: Int64 = 5 << 20
    /// The 750 GB a day upload cap: pause backups this long.
    public static let dailyCapPause = 24 * 3600
    public static let folderMime = "application/vnd.google-apps.folder"
    static let fileFields = "id,name,size,sha256Checksum,description,createdTime,modifiedTime,trashed,appProperties,parents"

    private final class IdPool: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func pop() -> String? { lock.withLock { ids.isEmpty ? nil : ids.removeLast() } }
        func push(_ more: [String]) { lock.withLock { ids.append(contentsOf: more) } }
    }

    let transport: DriveTransport
    let tokens: DriveTokenSource
    let base: URL
    let maxRetries: Int
    let chunkSize: Int
    let jitter: @Sendable () -> Double
    let sleep: @Sendable (Double) async throws -> Void
    private let idPool = IdPool()

    public init(transport: DriveTransport, tokens: DriveTokenSource, base: URL = DriveClient.apiBase,
                maxRetries: Int = 8, chunkSize: Int = DriveClient.chunkSize,
                jitter: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.transport = transport
        self.tokens = tokens
        self.base = base
        self.maxRetries = maxRetries
        self.chunkSize = chunkSize
        self.jitter = jitter
        self.sleep = sleep
    }

    // MARK: - Calls

    public func about() async throws -> DriveAbout {
        let r = try await call("GET", "/drive/v3/about", query: ["fields": "user(displayName),storageQuota(limit,usage)"])
        let json = try Self.object(r.body)
        let quota = json["storageQuota"] as? [String: Any] ?? [:]
        let user = json["user"] as? [String: Any] ?? [:]
        return DriveAbout(displayName: user["displayName"] as? String ?? "",
                          limit: Self.int64(quota["limit"]), usage: Self.int64(quota["usage"]) ?? 0,
                          serverTime: r.headers["date"].flatMap(Self.httpDate))
    }

    /// The server's clock from any answer's `Date` header (Recently Deleted's 30 days).
    public func serverTime() async throws -> Date? {
        let r = try await call("GET", "/drive/v3/about", query: ["fields": "kind"])
        return r.headers["date"].flatMap(Self.httpDate)
    }

    /// A folder in `parent` (My Drive's root when nil), with Lelvo's hidden tags and a colour.
    public func createFolder(named name: String, parent: String? = nil, appProperties: [String: String] = [:],
                             colorRgb: String? = nil) async throws -> DriveFile {
        // The id is ours before the create: when the answer is lost (network drop) and the create is sent again, Drive
        // refuses the second one instead of making a duplicate folder (rclone: duplicate folders on Drive), and the
        // folder the first one made is looked up by that id.
        let id = try await nextFileId()
        var meta: [String: Any] = ["id": id, "name": name, "mimeType": Self.folderMime]
        if let parent { meta["parents"] = [parent] }
        if !appProperties.isEmpty { meta["appProperties"] = appProperties }
        if let colorRgb { meta["folderColorRgb"] = colorRgb }
        let body = try JSONSerialization.data(withJSONObject: meta)
        do {
            let r = try await call("POST", "/drive/v3/files", query: ["fields": Self.fileFields], body: body,
                                   contentType: "application/json; charset=UTF-8")
            return try Self.file(Self.object(r.body))
        } catch StorageError.refused {
            if let made = try await file(id) { return made }
            throw StorageError.refused
        }
    }

    /// One file id from Drive for a create we may have to send twice.
    func generateId() async throws -> String {
        let r = try await call("GET", "/drive/v3/files/generateIds", query: ["count": "1", "space": "drive", "type": "files"])
        guard let id = (try Self.object(r.body)["ids"] as? [String])?.first, !id.isEmpty else { throw StorageError.transientServerError }
        return id
    }

    /// Reserves a batch of Drive file ids so multipart uploads stay 1-RTT while retries never create untracked copies.
    private func nextFileId() async throws -> String {
        if let id = idPool.pop() { return id }
        let r = try await call("GET", "/drive/v3/files/generateIds", query: ["count": "50", "space": "drive", "type": "files"])
        let ids = ((try Self.object(r.body)["ids"] as? [String]) ?? []).filter { !$0.isEmpty }
        guard let first = ids.first else { throw StorageError.transientServerError }
        if ids.count > 1 { idPool.push(Array(ids.dropFirst())) }
        return first
    }

    /// Folders with this name in My Drive that this app made (drive.file sees only those), oldest first.
    public func folders(named name: String) async throws -> [DriveFile] {
        try await search("name = '\(Self.quoted(name))' and mimeType = '\(Self.folderMime)' and 'root' in parents and trashed = false")
    }

    /// Renames a file or folder. Only the name changes; its tags, place and contents stay.
    public func rename(_ id: String, to name: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["name": name])
        _ = try await call("PATCH", "/drive/v3/files/\(Self.pathSafe(id))", query: ["fields": "id"], body: body,
                           contentType: "application/json; charset=UTF-8")
    }

    /// Sets hidden tags on a file or folder; a nil value removes that tag. Other tags, the name and the contents stay.
    public func setAppProperties(_ id: String, _ properties: [String: String?]) async throws {
        let values = properties.mapValues { $0.map { $0 as Any } ?? NSNull() }
        let body = try JSONSerialization.data(withJSONObject: ["appProperties": values])
        _ = try await call("PATCH", "/drive/v3/files/\(Self.pathSafe(id))", query: ["fields": "id"], body: body,
                           contentType: "application/json; charset=UTF-8")
    }

    /// Moves a file or folder to Drive's trash, or back out of it. Google empties the trash after 30 days.
    public func setTrashed(_ id: String, _ trashed: Bool) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["trashed": trashed])
        _ = try await call("PATCH", "/drive/v3/files/\(Self.pathSafe(id))", query: ["fields": "id"], body: body,
                           contentType: "application/json; charset=UTF-8")
    }

    /// Grants public read-only access to one encrypted share ciphertext file created by Lelvo (`drive.file` scope).
    /// Never called on library originals — only on isolated per-link encrypted share blobs and manifests.
    public func makeAnyoneReader(_ id: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["role": "reader", "type": "anyone"])
        _ = try await call("POST", "/drive/v3/files/\(Self.pathSafe(id))/permissions", query: ["fields": "id"], body: body,
                           contentType: "application/json; charset=UTF-8")
    }

    /// Everything this app made with the hidden tag `key = value`, wherever the user moved it and whatever it is called
    /// now, oldest first. `inTrash` looks in Drive's trash instead.
    public func tagged(_ key: String, _ value: String, in folder: String? = nil, inTrash: Bool = false) async throws -> [DriveFile] {
        var q = "appProperties has { key='\(Self.quoted(key))' and value='\(Self.quoted(value))' } and trashed = \(inTrash)"
        if let folder { q += " and '\(Self.quoted(folder))' in parents" }
        return try await search(q)
    }

    public func files(named name: String, in folder: String) async throws -> [DriveFile] {
        try await search("name = '\(Self.quoted(name))' and '\(Self.quoted(folder))' in parents and trashed = false")
    }

    /// Files in `folder` matching either the hidden header tag or the legacy header filename, in one request.
    public func headerFiles(named name: String, tagKey: String, tagValue: String, in folder: String) async throws -> [DriveFile] {
        try await search("(appProperties has { key='\(Self.quoted(tagKey))' and value='\(Self.quoted(tagValue))' } or name = '\(Self.quoted(name))') and '\(Self.quoted(folder))' in parents and trashed = false")
    }

    private func search(_ q: String) async throws -> [DriveFile] {
        var out: [DriveFile] = []
        var token: String?
        repeat {
            var query = ["q": q, "fields": "nextPageToken,files(\(Self.fileFields))", "pageSize": "100",
                         "orderBy": "createdTime", "spaces": "drive"]
            if let token { query["pageToken"] = token }
            let r = try await call("GET", "/drive/v3/files", query: query)
            let json = try Self.object(r.body)
            out += try (json["files"] as? [[String: Any]] ?? []).map(Self.file)
            token = json["nextPageToken"] as? String
        } while token != nil
        return out
    }

    /// One page of a folder, oldest first (restore keeps the earliest copy of a part, format v2).
    public func list(folder: String, pageToken: String?, pageSize: Int, createdAfter: Date? = nil) async throws -> DriveFilePage {
        var q = "'\(Self.quoted(folder))' in parents and trashed = false"
        if let createdAfter { q += " and createdTime > '\(Self.rfc3339String(createdAfter))'" }
        var query = ["q": q,
                     "fields": "nextPageToken,files(\(Self.fileFields))",
                     "pageSize": String(min(max(pageSize, 1), 1000)), "orderBy": "createdTime", "spaces": "drive"]
        if let pageToken { query["pageToken"] = pageToken }
        let r = try await call("GET", "/drive/v3/files", query: query)
        let json = try Self.object(r.body)
        return DriveFilePage(files: try (json["files"] as? [[String: Any]] ?? []).map(Self.file),
                             nextPageToken: json["nextPageToken"] as? String)
    }

    /// Size and checksum of every file in a folder (not in the trash), by id: a few calls for a whole library, where
    /// asking file by file would take one call each (EDGE_CASES F8). Captions aren't asked for: they can be 16 KB each.
    public func sizes(in folder: String) async throws -> [String: (size: Int64?, sha256: String?)] {
        var out: [String: (size: Int64?, sha256: String?)] = [:]
        var token: String?
        repeat {
            var query = ["q": "'\(Self.quoted(folder))' in parents and trashed = false",
                         "fields": "nextPageToken,files(id,size,sha256Checksum)", "pageSize": "1000", "spaces": "drive"]
            if let token { query["pageToken"] = token }
            let json = try Self.object(try await call("GET", "/drive/v3/files", query: query).body)
            for f in json["files"] as? [[String: Any]] ?? [] {
                guard let id = f["id"] as? String else { continue }
                out[id] = (Self.int64(f["size"]), (f["sha256Checksum"] as? String)?.lowercased())
            }
            token = json["nextPageToken"] as? String
        } while token != nil
        return out
    }

    /// Where Drive's change list starts now (`changes.getStartPageToken`).
    public func startPageToken() async throws -> String {
        let json = try Self.object(try await call("GET", "/drive/v3/changes/startPageToken", query: ["fields": "startPageToken"]).body)
        guard let token = json["startPageToken"] as? String, !token.isEmpty else { throw StorageError.transientServerError }
        return token
    }

    /// One change to a file this app can see: gone for good (`removed`), or still there with its trash state and folders.
    public struct Change: Sendable, Equatable {
        public var fileId: String
        public var removed: Bool
        public var trashed: Bool
        public var parents: [String]
    }

    /// Every change since `token` (`changes.list`, all pages) and the token to ask from next time. Throws `notFound`
    /// or `refused` when Drive no longer knows the token.
    public func changes(since token: String) async throws -> (changes: [Change], next: String) {
        var out: [Change] = []
        var page = token
        while true {
            let query = ["pageToken": page, "pageSize": "1000", "spaces": "drive", "includeRemoved": "true",
                         "fields": "nextPageToken,newStartPageToken,changes(fileId,removed,file(trashed,parents))"]
            let json = try Self.object(try await call("GET", "/drive/v3/changes", query: query).body)
            for c in json["changes"] as? [[String: Any]] ?? [] {
                guard let id = c["fileId"] as? String else { continue }
                let file = c["file"] as? [String: Any]
                out.append(Change(fileId: id, removed: c["removed"] as? Bool ?? false, trashed: file?["trashed"] as? Bool ?? false,
                                  parents: file?["parents"] as? [String] ?? []))
            }
            if let next = json["newStartPageToken"] as? String { return (out, next) }
            guard let next = json["nextPageToken"] as? String else { throw StorageError.transientServerError }
            page = next
        }
    }

    /// nil when the file is gone (`404`) or in the trash. Any other failure throws: never "gone" by mistake.
    public func file(_ id: String) async throws -> DriveFile? {
        do {
            let r = try await call("GET", "/drive/v3/files/\(Self.pathSafe(id))", query: ["fields": Self.fileFields])
            let f = try Self.file(Self.object(r.body))
            return f.trashed ? nil : f
        } catch StorageError.notFound {
            return nil
        }
    }

    public func read(_ id: String, range: Range<Int64>, priority: Float = URLSessionTask.defaultPriority) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        // A 200 means Drive ignored the range and sent the whole file: the transport keeps only `range` of it.
        let r = try await call("GET", "/drive/v3/files/\(Self.pathSafe(id))", query: ["alt": "media"],
                               headers: ["Range": "bytes=\(range.lowerBound)-\(range.upperBound - 1)"],
                               keeping: range, priority: priority)
        guard r.body.count == range.count else { throw StorageError.integrityMismatch }
        return r.body
    }

    /// Idempotent: `404` counts as deleted. A real delete, not Drive's trash: Lelvo keeps its own 30 days.
    public func delete(_ id: String) async throws {
        do { _ = try await call("DELETE", "/drive/v3/files/\(Self.pathSafe(id))") } catch StorageError.notFound {}
    }

    // MARK: - Resumable upload

    /// Uploads `file` (exactly `size` bytes) in `chunkSize` chunks. With `sessionKey`, the session URI is saved so a
    /// later call with the same key (same bytes: the key must name them, e.g. their SHA-256) resumes where Drive
    /// stopped. Returns Drive's record of the finished file.
    public func upload(file: URL, size: Int64, name: String, description: String?, parent: String,
                       appProperties: [String: String] = [:], sessions: DriveUploadSessionStore?, sessionKey: String?,
                       progress: @escaping @Sendable (Int64) -> Void) async throws -> DriveFile {
        // Small files (<= 5 MiB, fitting in one chunk) with no saved resumable session use single-request multipart
        // upload (Google Drive's recommended path for <= 5 MiB): halves HTTP round-trips and API calls.
        if size <= Self.multipartLimit, size <= Int64(chunkSize),
           sessionKey.flatMap({ sessions?.session(for: $0) }) == nil {
            return try await uploadMultipart(file: file, size: size, name: name, description: description,
                                             parent: parent, appProperties: appProperties, progress: progress)
        }
        var restarted = false
        while true {
            try Task.checkCancellation()
            var uri = sessionKey.flatMap { sessions?.session(for: $0) }
            var offset: Int64 = 0
            if let known = uri {
                switch try await probe(known, size: size) {
                case .finished(let f):
                    sessionKey.map { sessions?.clear($0) }
                    progress(size)
                    return f
                case .at(let at):
                    offset = min(max(at, 0), size)
                    progress(offset)
                case .expired:
                    sessionKey.map { sessions?.clear($0) }
                    uri = nil
                }
            }
            let session: String
            if let uri { session = uri } else {
                session = try await start(name: name, description: description, parent: parent, appProperties: appProperties, size: size)
                if let sessionKey { sessions?.save(session, for: sessionKey) }
                offset = 0
            }
            do {
                let f = try await send(file: file, size: size, from: offset, to: session, progress: progress)
                sessionKey.map { sessions?.clear($0) }
                return f
            } catch DriveUploadRestart.restart {
                sessionKey.map { sessions?.clear($0) }
                // Twice in a row means something else is wrong; let the job machine retry later.
                if restarted { throw StorageError.transientServerError }
                restarted = true
            }
        }
    }

    enum Probe { case finished(DriveFile), at(Int64), expired }
    enum DriveUploadRestart: Error {
        case restart
        /// A chunk got no clear answer: ask the session how much arrived before sending more.
        case reprobe(attempt: Int)
    }

    private func uploadMultipart(file: URL, size: Int64, name: String, description: String?, parent: String,
                                 appProperties: [String: String],
                                 progress: @escaping @Sendable (Int64) -> Void) async throws -> DriveFile {
        // Reserve the file id up front so a retry after a lost response hits 409 Conflict instead of creating an orphan.
        let id = try await nextFileId()
        var meta: [String: Any] = ["id": id, "name": name, "parents": [parent]]
        if let description { meta["description"] = description }
        if !appProperties.isEmpty { meta["appProperties"] = appProperties }
        let metaData = try JSONSerialization.data(withJSONObject: meta)
        let fileData = try Data(contentsOf: file)
        guard Int64(fileData.count) == size else { throw StorageError.integrityMismatch }
        let boundary = "lelvo-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        var body = Data(capacity: metaData.count + fileData.count + 256)
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metaData)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        do {
            let r = try await call("POST", "/upload/drive/v3/files",
                                   query: ["uploadType": "multipart", "fields": Self.fileFields],
                                   body: body, contentType: "multipart/related; boundary=\(boundary)")
            progress(size)
            return try Self.file(Self.object(r.body))
        } catch StorageError.refused {
            if let existing = try await self.file(id) {
                progress(size)
                return existing
            }
            throw StorageError.refused
        }
    }

    private func start(name: String, description: String?, parent: String, appProperties: [String: String],
                       size: Int64) async throws -> String {
        var meta: [String: Any] = ["name": name, "parents": [parent]]
        if let description { meta["description"] = description }
        if !appProperties.isEmpty { meta["appProperties"] = appProperties }
        let body = try JSONSerialization.data(withJSONObject: meta)
        let r = try await call("POST", "/upload/drive/v3/files",
                               query: ["uploadType": "resumable", "fields": Self.fileFields], body: body,
                               contentType: "application/json; charset=UTF-8",
                               headers: ["X-Upload-Content-Type": "application/octet-stream",
                                         "X-Upload-Content-Length": String(size)])
        guard let location = r.headers["location"], !location.isEmpty,
              isAllowedSessionURL(location) else { throw StorageError.transientServerError }
        return location
    }

    /// Only sends the live OAuth bearer token to a session URI whose scheme and host match the configured Drive base URL.
    private func isAllowedSessionURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              let baseHost = base.host?.lowercased(),
              let baseScheme = base.scheme?.lowercased() else { return false }
        if baseScheme == "https" {
            return scheme == "https" && host == baseHost
        }
        return scheme == baseScheme && host == baseHost
    }

    /// Asks a session how much arrived: `308` + `Range`, `200`/`201` finished, `404`/`410` gone.
    private func probe(_ session: String, size: Int64) async throws -> Probe {
        let r = try await sessionCall(session, body: nil, headers: ["Content-Range": "bytes */\(size)"], allow308: true)
        switch r.status {
        case 200, 201: return .finished(try Self.file(Self.object(r.body)))
        case 308: return .at(Self.received(r.headers["range"]))
        default: return .expired
        }
    }

    private func send(file: URL, size: Int64, from start: Int64, to session: String,
                      progress: @escaping @Sendable (Int64) -> Void) async throws -> DriveFile {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = min(max(start, 0), size)
        var stalls = 0
        var attempt = 0
        if size == 0 {
            let r = try await sessionCall(session, body: Data(), headers: ["Content-Range": "bytes */0"], allow308: false)
            return try Self.file(Self.object(r.body))
        }
        while true {
            try Task.checkCancellation()
            if offset >= size {
                switch try await probe(session, size: size) {
                case .finished(let f): progress(size); return f
                case .at(let at) where at >= 0 && at < size:
                    offset = at
                    progress(offset)
                default:
                    throw DriveUploadRestart.restart
                }
            }
            let length = Int(min(Int64(chunkSize), size - offset))
            let chunk: Data = try autoreleasepool {
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: length) ?? Data()
            }
            guard chunk.count == length else { throw StorageError.integrityMismatch }
            let end = offset + Int64(length) - 1
            let chunkOffset = offset
            let r: DriveHTTPResponse
            do {
                r = try await sessionCall(session, body: chunk, headers: ["Content-Range": "bytes \(offset)-\(end)/\(size)"],
                                          allow308: true, initialAttempt: attempt) { sentInChunk in
                    // Cap 1 byte shy of chunk end until Drive confirms 200/308, so the bar glides smoothly without claiming done early.
                    let live = min(chunkOffset + sentInChunk, min(chunkOffset + Int64(length), size))
                    if live > chunkOffset { progress(live) }
                }
            } catch DriveUploadRestart.reprobe(let nextAttempt) {
                attempt = nextAttempt
                // Drive may have kept some of the chunk: go on from what it has, never resend a stale range.
                switch try await probe(session, size: size) {
                case .finished(let f): progress(size); return f
                case .at(let at):
                    let next = min(max(at, 0), size)
                    if next > offset {
                        attempt = 0
                        stalls = 0
                    }
                    offset = next
                    progress(offset)
                    continue
                case .expired: throw DriveUploadRestart.restart
                }
            }
            switch r.status {
            case 200, 201:
                progress(size)
                return try Self.file(Self.object(r.body))
            case 308:
                // Drive may keep less than it was sent: go on from what it says it has.
                let got = Self.received(r.headers["range"])
                if got <= offset {
                    // Nothing kept: send the chunk again a few times, then let the job machine retry later.
                    stalls += 1
                    if stalls >= 3 { throw StorageError.transientServerError }
                    continue
                }
                stalls = 0
                attempt = 0
                offset = min(got, size)
                progress(offset)
            case 404, 410:
                throw DriveUploadRestart.restart
            default:
                throw StorageError.transientServerError
            }
        }
    }

    /// One call to a session URI, with the same backoff as other calls. A passing failure mid-upload asks the session
    /// where it got to before going on (Drive "resume an interrupted upload"). Other 4xx start the upload over.
    private func sessionCall(_ session: String, body: Data?, headers: [String: String], allow308: Bool,
                             initialAttempt: Int = 0,
                             onSendProgress: (@Sendable (Int64) -> Void)? = nil) async throws -> DriveHTTPResponse {
        guard isAllowedSessionURL(session), let url = URL(string: session) else { throw DriveUploadRestart.restart }
        var attempt = initialAttempt
        var refreshed = false
        while true {
            try Task.checkCancellation()
            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            req.timeoutInterval = 120
            let token = try await tokens.accessToken(forceRefresh: refreshed)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            if let body { req.setValue(String(body.count), forHTTPHeaderField: "Content-Length") }
            let r: DriveHTTPResponse
            do { r = try await transport.send(req, body: body, onSendProgress: onSendProgress) } catch let e as StorageError { throw e } catch is CancellationError {
                throw StorageError.cancelled
            } catch {
                attempt = try await backoff(.networkUnavailable, attempt: attempt)
                if body != nil { throw DriveUploadRestart.reprobe(attempt: attempt) }
                continue
            }
            if (200...201).contains(r.status) || (allow308 && r.status == 308) || r.status == 404 || r.status == 410 { return r }
            if r.status == 401, !refreshed { refreshed = true; continue }
            let err = Self.error(status: r.status, body: r.body, retryAfter: r.headers["retry-after"])
            if (400...499).contains(r.status), Self.restartsUpload(err) { throw DriveUploadRestart.restart }
            attempt = try await backoff(err, attempt: attempt)
            // A 5xx or rate limit on a chunk: Drive may still have kept part of it.
            if body != nil { throw DriveUploadRestart.reprobe(attempt: attempt) }
        }
    }

    static func restartsUpload(_ e: StorageError) -> Bool {
        switch e {
        case .authExpired, .authRevoked, .quotaExceeded, .rateLimited: false
        default: true
        }
    }

    // MARK: - Plumbing

    /// One API call with Drive's retry rules: one token refresh on `401`; `min(2^n + jitter, 64)` s on 403 rate
    /// limits, `429`, `5xx` and no answer; anything else throws at once as a canonical error.
    func call(_ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil,
              contentType: String? = nil, headers: [String: String] = [:], keeping range: Range<Int64>? = nil,
              priority: Float = URLSessionTask.defaultPriority) async throws -> DriveHTTPResponse {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // `+` in a query value is a space to Google; URLComponents leaves it alone.
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var attempt = 0
        var refreshed = false
        while true {
            try Task.checkCancellation()
            var req = URLRequest(url: c.url!)
            req.httpMethod = method
            req.timeoutInterval = 60
            let token = try await tokens.accessToken(forceRefresh: refreshed)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let r: DriveHTTPResponse
            do {
                if let range {
                    r = try await transport.receive(req, keeping: range, priority: priority)
                } else {
                    r = try await transport.send(req, body: body)
                }
            } catch let e as StorageError { throw e } catch is CancellationError {
                throw StorageError.cancelled
            } catch {
                attempt = try await backoff(.networkUnavailable, attempt: attempt)
                continue
            }
            if (200...299).contains(r.status) { return r }
            if r.status == 401, !refreshed { refreshed = true; continue }
            attempt = try await backoff(Self.error(status: r.status, body: r.body, retryAfter: r.headers["retry-after"]), attempt: attempt)
        }
    }

    /// Waits and returns the next attempt, or throws `error` when it isn't worth waiting for here. The daily cap is
    /// thrown at once: the engine pauses the whole backup for it, a call must not sleep 24 h.
    private func backoff(_ error: StorageError, attempt: Int) async throws -> Int {
        if case .rateLimited(let s) = error, s >= Self.dailyCapPause { throw error }
        guard error.isRetryable, attempt < maxRetries,
              let wait = StorageRetry.delay(for: error, attempt: attempt, jitter: jitter()) else { throw error }
        do { try await sleep(wait) } catch { throw StorageError.cancelled }
        return attempt + 1
    }

    /// Drive's error answer as a canonical error. Logs never see the body: only `reason` is read from it.
    public static func error(status: Int, body: Data, retryAfter: String?) -> StorageError {
        let reason = Self.reason(body)
        let wait = retryAfter.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }.map { max(0, $0) } ?? 0
        switch status {
        case 400 where reason == "invalid_grant": return .authRevoked
        case 401: return .authExpired
        case 404: return .notFound
        case 429: return .rateLimited(retryAfterSeconds: wait)
        case 403:
            switch reason {
            case "storageQuotaExceeded", "quotaExceeded": return .quotaExceeded
            // The 750 GB a day cap (rclone: `--drive-stop-on-upload-limit`).
            case "dailyLimitExceeded", "userUploadLimitExceeded", "uploadLimitExceeded": return .rateLimited(retryAfterSeconds: dailyCapPause)
            case "userRateLimitExceeded", "rateLimitExceeded", "sharingRateLimitExceeded": return .rateLimited(retryAfterSeconds: wait)
            case "insufficientPermissions", "insufficientFilePermissions", "appNotAuthorizedToFile", "authError": return .authRevoked
            default: return .refused
            }
        case 500...599: return .transientServerError
        default: return .refused
        }
    }

    static func reason(_ body: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        if let e = json["error"] as? String { return e }  // OAuth token endpoint
        let err = json["error"] as? [String: Any]
        return ((err?["errors"] as? [[String: Any]])?.first?["reason"] as? String) ?? (err?["status"] as? String)
    }

    /// `Range: bytes=0-8388607` → 8388608 bytes received; none → 0.
    /// The bytes of `range` in `whole`, or as many as there are (a short answer is the caller's to catch).
    static func window(_ whole: Data, _ range: Range<Int64>) -> Data {
        let lower = min(Int(range.lowerBound), whole.count), upper = min(Int(range.upperBound), whole.count)
        return whole.subdata(in: (whole.startIndex + lower)..<(whole.startIndex + upper))
    }

    static func received(_ range: String?) -> Int64 {
        guard let range, let eq = range.firstIndex(of: "=") else { return 0 }
        let span = range[range.index(after: eq)...]
        guard let dash = span.firstIndex(of: "-"),
              dash > span.startIndex,
              let first = Int64(span[..<dash]), first >= 0,
              let last = Int64(span[span.index(after: dash)...]),
              last >= first, last < Int64.max else { return 0 }
        return last + 1
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StorageError.transientServerError }
        return json
    }

    static func file(_ json: [String: Any]) throws -> DriveFile {
        guard let id = json["id"] as? String, !id.isEmpty else { throw StorageError.transientServerError }
        return DriveFile(id: id, name: json["name"] as? String ?? "", size: int64(json["size"]),
                         sha256: (json["sha256Checksum"] as? String)?.lowercased(), description: json["description"] as? String,
                         createdTime: (json["createdTime"] as? String).flatMap(rfc3339),
                         modifiedTime: (json["modifiedTime"] as? String).flatMap(rfc3339),
                         trashed: json["trashed"] as? Bool ?? false,
                         appProperties: json["appProperties"] as? [String: String] ?? [:], parents: json["parents"] as? [String] ?? [])
    }

    /// Drive sends int64 values as strings.
    static func int64(_ v: Any?) -> Int64? {
        if let s = v as? String { return Int64(s) }
        if let n = v as? NSNumber { return n.int64Value }
        return nil
    }

    static func quoted(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    static func pathSafe(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? id
    }

    static func rfc3339(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func rfc3339String(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    static func httpDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: s)
    }
}

/// The real transport: one ephemeral `URLSession` (no cookies, no cache on disk).
public final class URLSessionDriveTransport: DriveTransport, @unchecked Sendable {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        // Default 6 connections per host bottlenecks Drive grids when thumbnails, library reads, and video streaming overlap.
        configuration.httpMaximumConnectionsPerHost = 16
        session = URLSession(configuration: configuration)
    }

    public func receive(_ request: URLRequest, keeping range: Range<Int64>) async throws -> DriveHTTPResponse {
        try await receive(request, keeping: range, priority: URLSessionTask.defaultPriority)
    }

    public func receive(_ request: URLRequest, keeping range: Range<Int64>, priority: Float) async throws -> DriveHTTPResponse {
        let keeper = RangeKeeper(range: range)
        let task = session.dataTask(with: request)
        task.priority = min(max(priority, 0), 1)
        task.delegate = keeper
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                keeper.start(c)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Collects one ranged answer as it arrives. A 206 (or an error answer) is kept whole: it is the range, or small.
    /// A 200 is the whole file: bytes before the range are dropped, and the download stops once the range is in.
    final class RangeKeeper: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let range: Range<Int64>
        private let lock = NSLock()
        private var continuation: CheckedContinuation<DriveHTTPResponse, Error>?
        private var status = 0
        private var headers: [String: String] = [:]
        private var data = Data()
        private var offset: Int64 = 0
        private var complete = false

        init(range: Range<Int64>) { self.range = range }

        func start(_ c: CheckedContinuation<DriveHTTPResponse, Error>) { lock.withLock { continuation = c } }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            lock.withLock {
                if let http = response as? HTTPURLResponse {
                    status = http.statusCode
                    for (k, v) in http.allHeaderFields {
                        if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
                    }
                }
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            let done: Bool = lock.withLock {
                guard status == 200 else { data.append(chunk); return false }
                let start = offset, end = offset + Int64(chunk.count)
                offset = end
                let lo = max(start, range.lowerBound), hi = min(end, range.upperBound)
                if lo < hi { data.append(chunk.subdata(in: (chunk.startIndex + Int(lo - start))..<(chunk.startIndex + Int(hi - start)))) }
                if end >= range.upperBound { complete = true }
                return complete
            }
            if done { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (c, result): (CheckedContinuation<DriveHTTPResponse, Error>?, Result<DriveHTTPResponse, Error>) = lock.withLock {
                defer { continuation = nil }
                if let error, !complete { return (continuation, .failure(error)) }
                return (continuation, .success(DriveHTTPResponse(status: status, headers: headers, body: data)))
            }
            c?.resume(with: result)
        }
    }

    /// Reports real socket-level upload progress during an 8 MiB chunk so large-file bars glide smoothly instead of jumping.
    final class SendProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let onProgress: @Sendable (Int64) -> Void
        init(_ onProgress: @escaping @Sendable (Int64) -> Void) { self.onProgress = onProgress }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            onProgress(totalBytesSent)
        }
    }

    public func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
        try await send(request, body: body, onSendProgress: nil)
    }

    public func send(_ request: URLRequest, body: Data?, onSendProgress: (@Sendable (Int64) -> Void)?) async throws -> DriveHTTPResponse {
        let (data, response): (Data, URLResponse)
        if let body {
            if let onSendProgress {
                (data, response) = try await session.upload(for: request, from: body, delegate: SendProgressDelegate(onSendProgress))
            } else {
                (data, response) = try await session.upload(for: request, from: body)
            }
        } else {
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
        }
        return DriveHTTPResponse(status: http.statusCode, headers: headers, body: data)
    }
}
