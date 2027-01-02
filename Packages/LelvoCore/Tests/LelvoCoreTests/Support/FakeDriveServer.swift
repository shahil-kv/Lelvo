import Foundation
import CryptoKit
@testable import LelvoCore

/// An in-memory Drive v3 that answers the calls `DriveClient` makes, with faults tests can queue. Made-up ids only.
final class FakeDriveServer: DriveTransport, DriveTokenSource, @unchecked Sendable {
    struct File {
        var id: String, name: String, parents: [String], mime: String?, description: String?
        var data: Data, created: Date
        var appProperties: [String: String] = [:]
        var trashed = false
        var color: String?
    }
    struct Session {
        var name: String, parent: String, description: String?, total: Int64, received: Data
        var appProperties: [String: String] = [:]
    }

    private let lock = NSLock()
    private(set) var files: [String: File] = [:] {
        didSet {
            // Drive's change list: a file made, deleted, trashed or restored, or moved.
            for (id, f) in files where oldValue[id].map({ $0.trashed != f.trashed || $0.parents != f.parents }) ?? true { changeLog.append(id) }
            for id in oldValue.keys where files[id] == nil { changeLog.append(id) }
        }
    }
    private var changeLog: [String] = []
    /// Change tokens Drive has forgotten (answers 404).
    var forgottenChangeTokens: Set<String> = []
    private var sessions: [String: Session] = [:]
    private var nextId = 1
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    // Faults
    /// Answers returned before the real one, in order, for any request whose path contains the key ("" = any).
    var queued: [(match: String, response: DriveHTTPResponse)] = []
    /// Requests that fail with "no answer" (offline) before the real one.
    var offlineCount = 0
    /// Stores this many bytes fewer than sent on the next finished upload.
    var truncateNext: Int64 = 0
    var omitChecksumInUploadAnswer = false
    /// Drive works the checksum out after the upload: this many file reads answer without it.
    var checksumLateForReads = 0
    /// Requests ("METHOD /path") that Drive carries out but whose answer is lost on the way back (network drop).
    var loseAnswerOf: [String] = []
    /// Accept only the first N bytes of every chunk (Drive may keep less than sent).
    var keepPerChunk: Int?
    var token = "test-access-token"
    var refreshCount = 0
    var tokenError: StorageError?
    var requests: [String] = []
    /// Tokens seen in Authorization headers, to check a refresh happened.
    var expiredTokens: Set<String> = []

    var quotaLimit: Int64? = 15_000_000_000
    var quotaUsage: Int64 = 5_000_000_000

    func accessToken(forceRefresh: Bool) async throws -> String {
        try lock.withLock {
            if let tokenError { throw tokenError }
            if forceRefresh { refreshCount += 1; token = "test-access-token-\(refreshCount)" }
            return token
        }
    }

    func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
        try lock.withLock {
            let url = request.url!
            let path = url.path
            requests.append("\(request.httpMethod!) \(path)")
            if offlineCount > 0 { offlineCount -= 1; throw URLError(.notConnectedToInternet) }
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            if expiredTokens.contains(String(auth.dropFirst(7))) {
                return DriveHTTPResponse(status: 401, body: Self.err("authError"))
            }
            if let i = queued.firstIndex(where: { $0.match.isEmpty || path.contains($0.match) }) {
                return queued.remove(at: i).response
            }
            clock.addTimeInterval(1)
            let answer = handle(request, url: url, body: body)
            if let i = loseAnswerOf.firstIndex(of: "\(request.httpMethod!) \(path)") {
                loseAnswerOf.remove(at: i)
                throw URLError(.networkConnectionLost)
            }
            return answer
        }
    }

    /// What a user does in Drive's own app: delete a file for good, or move it to the trash.
    func userDeletes(_ id: String) { lock.withLock { files[id] = nil } }
    func userTrashes(_ id: String) { lock.withLock { files[id]?.trashed = true } }
    func userSetsTag(_ id: String, _ key: String, _ value: String?) { lock.withLock { files[id]?.appProperties[key] = value } }

    // MARK: - Routing

    private func handle(_ r: URLRequest, url: URL, body: Data?) -> DriveHTTPResponse {
        let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        let date = ["Date": Self.httpDate(clock)]
        let p = url.path
        switch (r.httpMethod!, p) {
        case ("GET", "/drive/v3/about"):
            var quota: [String: Any] = ["usage": String(quotaUsage)]
            if let quotaLimit { quota["limit"] = String(quotaLimit) }
            return json(["user": ["displayName": "Test User"], "storageQuota": quota], headers: date)
        case ("GET", "/drive/v3/files/generateIds"):
            let count = Int(q["count"] ?? "1") ?? 1
            let ids = (0..<count).map { _ in "g\(UUID().uuidString.prefix(12))" }
            return json(["ids": ids, "space": q["space"] ?? "drive", "kind": "drive#generatedIds"])
        case ("POST", "/drive/v3/files"):
            let meta = (try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any] ?? [:]
            let wanted = meta["id"] as? String
            // A second create with an id already in use is refused, never a second file.
            if let wanted, files[wanted] != nil { return DriveHTTPResponse(status: 409, body: Self.err("fileIdInUse")) }
            var f = add(name: meta["name"] as? String ?? "", parents: meta["parents"] as? [String] ?? ["root"],
                        mime: meta["mimeType"] as? String, description: nil, data: Data(), id: wanted)
            f.appProperties = meta["appProperties"] as? [String: String] ?? [:]
            f.color = meta["folderColorRgb"] as? String
            files[f.id] = f
            return json(Self.meta(f))
        case ("GET", "/drive/v3/changes/startPageToken"):
            return json(["startPageToken": String(changeLog.count)])
        case ("GET", "/drive/v3/changes"):
            let token = q["pageToken"] ?? ""
            guard !forgottenChangeTokens.contains(token), let start = Int(token), start <= changeLog.count else {
                return DriveHTTPResponse(status: 404, body: Self.err("notFound"))
            }
            let size = Int(q["pageSize"] ?? "100") ?? 100
            let end = min(start + size, changeLog.count)
            let changes: [[String: Any]] = changeLog[start..<end].map { id in
                guard let f = files[id] else { return ["fileId": id, "removed": true] }
                return ["fileId": id, "removed": false, "file": ["trashed": f.trashed, "parents": f.parents]]
            }
            var out: [String: Any] = ["changes": changes]
            if end < changeLog.count { out["nextPageToken"] = String(end) } else { out["newStartPageToken"] = String(changeLog.count) }
            return json(out)
        case ("GET", "/drive/v3/files"):
            return listFiles(q)
        case ("POST", "/upload/drive/v3/files"):
            if q["uploadType"] == "multipart" {
                return handleMultipart(r, body: body ?? Data())
            }
            let meta = (try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any] ?? [:]
            if let d = meta["description"] as? String, d.utf8.count > 16 * 1024 { return DriveHTTPResponse(status: 400, body: Self.err("invalid")) }
            let sid = "s\(nextId)"; nextId += 1
            sessions[sid] = Session(name: meta["name"] as? String ?? "", parent: (meta["parents"] as? [String])?.first ?? "root",
                                    description: meta["description"] as? String,
                                    total: Int64(r.value(forHTTPHeaderField: "X-Upload-Content-Length") ?? "0") ?? 0, received: Data(),
                                    appProperties: meta["appProperties"] as? [String: String] ?? [:])
            return DriveHTTPResponse(status: 200, headers: ["Location": "https://fake.test/upload/session/\(sid)?upload_id=\(sid)"])
        case ("PUT", let s) where s.hasPrefix("/upload/session/"):
            return putSession(String(s.dropFirst("/upload/session/".count)), r, body: body)
        default:
            if p.hasPrefix("/drive/v3/files/") {
                let id = String(p.dropFirst("/drive/v3/files/".count))
                guard let f = files[id] else { return DriveHTTPResponse(status: 404, body: Self.err("notFound")) }
                if r.httpMethod == "DELETE" { files[id] = nil; return DriveHTTPResponse(status: 204) }
                if r.httpMethod == "PATCH" {
                    let meta = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                    if let name = meta["name"] as? String { files[id]?.name = name }
                    if let trashed = meta["trashed"] as? Bool { files[id]?.trashed = trashed }
                    for (k, v) in meta["appProperties"] as? [String: Any] ?? [:] { files[id]?.appProperties[k] = v as? String }
                    return json(["id": id])
                }
                if q["alt"] == "media" {
                    if let range = r.value(forHTTPHeaderField: "Range"), let rr = Self.range(range) {
                        let end = min(rr.upperBound, Int64(f.data.count))
                        return DriveHTTPResponse(status: 206, body: f.data.subdata(in: Int(rr.lowerBound)..<Int(end)))
                    }
                    return DriveHTTPResponse(status: 200, body: f.data)
                }
                var m = Self.meta(f)
                if checksumLateForReads > 0, f.mime != DriveClient.folderMime { checksumLateForReads -= 1; m["sha256Checksum"] = nil }
                return json(m)
            }
            return DriveHTTPResponse(status: 400, body: Self.err("badRequest"))
        }
    }

    private func handleMultipart(_ r: URLRequest, body: Data) -> DriveHTTPResponse {
        let ct = r.value(forHTTPHeaderField: "Content-Type") ?? ""
        guard let range = ct.range(of: "boundary="), !ct[range.upperBound...].isEmpty else {
            return DriveHTTPResponse(status: 400, body: Self.err("badRequest"))
        }
        let boundary = String(ct[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        let delim = Data("--\(boundary)".utf8)
        let sep = Data("\r\n\r\n".utf8)
        let crlf = Data("\r\n".utf8)
        var parts: [Data] = []
        var cursor = body.startIndex
        while let start = body.range(of: delim, in: cursor..<body.endIndex) {
            let after = start.upperBound
            if body[after...].starts(with: Data("--".utf8)) { break }
            guard let next = body.range(of: delim, in: after..<body.endIndex) else { break }
            var slice = body[after..<next.lowerBound]
            if slice.suffix(2) == crlf { slice = slice.dropLast(2) }
            if let headerEnd = slice.range(of: sep) {
                parts.append(Data(slice[headerEnd.upperBound...]))
            }
            cursor = next.lowerBound
        }
        guard parts.count == 2 else { return DriveHTTPResponse(status: 400, body: Self.err("badRequest")) }
        let meta = (try? JSONSerialization.jsonObject(with: parts[0])) as? [String: Any] ?? [:]
        if let d = meta["description"] as? String, d.utf8.count > 16 * 1024 { return DriveHTTPResponse(status: 400, body: Self.err("invalid")) }
        let sid = "mp\(nextId)"; nextId += 1
        let session = Session(name: meta["name"] as? String ?? "", parent: (meta["parents"] as? [String])?.first ?? "root",
                              description: meta["description"] as? String,
                              total: Int64(parts[1].count), received: parts[1],
                              appProperties: meta["appProperties"] as? [String: String] ?? [:])
        return finish(sid, session)
    }

    private func putSession(_ sid: String, _ r: URLRequest, body: Data?) -> DriveHTTPResponse {
        guard var s = sessions[sid] else { return DriveHTTPResponse(status: 404, body: Self.err("notFound")) }
        let cr = r.value(forHTTPHeaderField: "Content-Range") ?? ""
        if cr.hasPrefix("bytes */") {
            if Int64(s.received.count) == s.total, s.total > 0 { return finish(sid, s) }
            if s.total == 0 { return finish(sid, s) }
            return s.received.isEmpty ? DriveHTTPResponse(status: 308) : DriveHTTPResponse(status: 308, headers: ["Range": "bytes=0-\(s.received.count - 1)"])
        }
        // bytes a-b/total
        let parts = cr.dropFirst("bytes ".count).split(separator: "/")
        let ab = parts[0].split(separator: "-")
        let start = Int(ab[0])!
        guard start == s.received.count else {
            return DriveHTTPResponse(status: 308, headers: s.received.isEmpty ? [:] : ["Range": "bytes=0-\(s.received.count - 1)"])
        }
        var chunk = body ?? Data()
        if let keep = keepPerChunk, chunk.count > keep { chunk = chunk.prefix(keep) }
        s.received.append(chunk)
        sessions[sid] = s
        if Int64(s.received.count) == s.total { return finish(sid, s) }
        return DriveHTTPResponse(status: 308, headers: ["Range": "bytes=0-\(s.received.count - 1)"])
    }

    private func finish(_ sid: String, _ s: Session) -> DriveHTTPResponse {
        var data = s.received
        if truncateNext > 0 { data = data.dropLast(Int(truncateNext)); truncateNext = 0 }
        // A finished session answers again with the same file.
        if let existing = files.values.first(where: { $0.id == "f-\(sid)" }) { return json(Self.meta(existing)) }
        var f = add(name: s.name, parents: [s.parent], mime: nil, description: s.description, data: data, id: "f-\(sid)")
        f.appProperties = s.appProperties
        files[f.id] = f
        var m = Self.meta(f)
        if omitChecksumInUploadAnswer { m["sha256Checksum"] = nil }
        return json(m)
    }

    private func listFiles(_ q: [String: String]) -> DriveHTTPResponse {
        let query = q["q"] ?? ""
        let list = files.values.filter { f in
            if let parent = Self.capture(query, #"'([^']+)' in parents"#), !f.parents.contains(parent) { return false }
            if query.contains("mimeType = 'application/vnd.google-apps.folder'"), f.mime != DriveClient.folderMime { return false }
            let name = Self.capture(query, #"name = '([^']+)'"#)
            let k = Self.capture(query, #"key='([^']+)'"#)
            let v = Self.capture(query, #"value='([^']+)'"#)
            if query.contains(" or name = '"), let name, let k, let v {
                if f.appProperties[k] != v && f.name != name { return false }
            } else {
                if let name, f.name != name { return false }
                if let k, let v, f.appProperties[k] != v { return false }
            }
            if let after = Self.capture(query, #"createdTime > '([^']+)'"#).flatMap(DriveFormat.date), f.created <= after { return false }
            // A file inside a trashed folder counts as trashed, as on Drive.
            let inTrash = f.trashed || f.parents.contains { files[$0]?.trashed == true }
            return query.contains("trashed = true") ? inTrash : !inTrash
        }.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
        let size = Int(q["pageSize"] ?? "100") ?? 100
        let start = Int(q["pageToken"] ?? "0") ?? 0
        let page = Array(list.dropFirst(start).prefix(size))
        var out: [String: Any] = ["files": page.map(Self.meta)]
        if start + size < list.count { out["nextPageToken"] = String(start + size) }
        return json(out)
    }

    /// The user renames, moves or trashes something in Drive's own app.
    func edit(_ id: String, _ change: (inout File) -> Void) { lock.withLock { if var f = files[id] { change(&f); files[id] = f } } }

    @discardableResult
    func add(name: String, parents: [String], mime: String?, description: String?, data: Data, id: String? = nil) -> File {
        let id = id ?? "f\(nextId)"
        nextId += 1
        clock.addTimeInterval(1)
        let f = File(id: id, name: name, parents: parents, mime: mime, description: description, data: data, created: clock)
        files[id] = f
        return f
    }

    // MARK: - Helpers

    static func meta(_ f: File) -> [String: Any] {
        var m: [String: Any] = ["id": f.id, "name": f.name, "trashed": f.trashed, "createdTime": rfc3339(f.created),
                                "parents": f.parents]
        if !f.appProperties.isEmpty { m["appProperties"] = f.appProperties }
        if f.mime != DriveClient.folderMime {
            m["size"] = String(f.data.count)
            m["sha256Checksum"] = SHA256.hash(data: f.data).map { String(format: "%02x", $0) }.joined()
        }
        if let d = f.description { m["description"] = d }
        return m
    }

    static func err(_ reason: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["error": ["errors": [["reason": reason]], "code": 0]])
    }

    static func response(_ status: Int, _ reason: String, retryAfter: Int? = nil) -> DriveHTTPResponse {
        DriveHTTPResponse(status: status, headers: retryAfter.map { ["Retry-After": String($0)] } ?? [:], body: err(reason))
    }

    private func json(_ o: [String: Any], headers: [String: String] = [:]) -> DriveHTTPResponse {
        DriveHTTPResponse(status: 200, headers: headers, body: try! JSONSerialization.data(withJSONObject: o))
    }

    static func range(_ h: String) -> Range<Int64>? {
        let v = h.replacingOccurrences(of: "bytes=", with: "").split(separator: "-")
        guard v.count == 2, let a = Int64(v[0]), let b = Int64(v[1]) else { return nil }
        return a..<(b + 1)
    }

    static func capture(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    static func rfc3339(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    static func httpDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f.string(from: d)
    }
}
