import Foundation

/// Where a library lives: a Telegram channel or a Drive library folder (CLOUD_FORMAT §1, §10.1). The app keeps one
/// current location; everything that belongs to a library (its key, scan position, snapshots) is tied to `key`, so
/// switching can never apply one library's state to another.
public enum LibraryLocation: Hashable, Sendable {
    case telegram(chatId: Int64)
    /// `folderId` is where it is now; `libraryId` is its hidden tag, which never changes (§10.1).
    case drive(folderId: String, libraryId: String)
    /// Dropbox App Folder library. `folderId` is Dropbox's stable `id:...` (survives folder renames).
    case dropbox(folderId: String, libraryId: String)
    /// Microsoft OneDrive Personal AppFolder library. `folderId` is Graph's stable DriveItem id.
    case onedrive(folderId: String, libraryId: String)
    /// S3-compatible BYO cloud bucket + optional prefix (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
    case s3(bucket: String, prefix: String)
    /// Personal server or NAS over WebDAV (Nextcloud, Synology, Hetzner Storage Box, custom URL).
    case webdav(endpoint: String, folder: String)

    public var kind: StorageKind {
        switch self {
        case .telegram: .telegram
        case .drive: .drive
        case .dropbox: .dropbox
        case .onedrive: .onedrive
        case .s3: .s3
        case .webdav: .webdav
        }
    }

    public var telegramChatId: Int64? {
        if case .telegram(let id) = self { return id }
        return nil
    }

    public var driveFolderId: String? {
        if case .drive(let folder, _) = self { return folder }
        return nil
    }

    public var dropboxFolderId: String? {
        if case .dropbox(let folder, _) = self { return folder }
        return nil
    }

    public var onedriveFolderId: String? {
        if case .onedrive(let folder, _) = self { return folder }
        return nil
    }

    /// True for any cloud-folder or object-storage provider that uses Format-2 object scanning.
    public var isCloudFolder: Bool {
        switch self {
        case .drive, .dropbox, .onedrive, .s3, .webdav: true
        case .telegram: false
        }
    }

    /// A stable name for per-library state. Telegram keeps the bare chat id it always used, so existing installs read
    /// their saved state unchanged.
    public var key: String {
        switch self {
        case .telegram(let id): String(id)
        case .drive(_, let libraryId): "drive:" + libraryId
        case .dropbox(_, let libraryId): "dropbox:" + libraryId
        case .onedrive(_, let libraryId): "onedrive:" + libraryId
        case .s3(let bucket, let prefix): "s3:\(bucket):\(prefix)"
        case .webdav(let endpoint, let folder): "webdav:\(endpoint):\(folder)"
        }
    }

    /// Four stable characters that distinguish two libraries with the same name (in pickers, PDFs and Passwords).
    public var shortId: String {
        switch self {
        case .telegram(let id): String(String(id.magnitude).suffix(4))
        case .drive(_, let libraryId), .dropbox(_, let libraryId), .onedrive(_, let libraryId):
            String(libraryId.suffix(4))
        case .s3, .webdav:
            String(IndexCodec.sha256Hex(Data(key.utf8)).prefix(4))
        }
    }

    /// Distinct username handed to iOS/macOS Passwords AutoFill so saving a second library's passphrase never overwrites
    /// the first one.
    public func autofillAccount(title: String) -> String {
        Self.autofillAccount(title: title, shortId: shortId)
    }

    public static func autofillAccount(title: String, shortId: String? = nil) -> String {
        let plain = LibraryNames.plain(title)
        let base = plain.isEmpty ? "Lelvo Library" : plain
        guard let shortId, !shortId.isEmpty else { return base }
        return "\(base) (#\(shortId))"
    }

    /// The same library, whatever folder id it was found at (a folder id is stable, but the tag is the identity).
    public func isSameLibrary(as other: LibraryLocation) -> Bool { key == other.key }
}

extension LibraryLocation: Codable {
    private enum CodingKeys: String, CodingKey { case kind, chatId, folderId, libraryId, bucket, prefix, endpoint, folder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "telegram":
            self = .telegram(chatId: try c.decode(Int64.self, forKey: .chatId))
        case "drive":
            let libraryId = try c.decode(String.self, forKey: .libraryId)
            guard DriveFormat.isLibraryId(libraryId) else {
                throw DecodingError.dataCorruptedError(forKey: .libraryId, in: c, debugDescription: "Not a library id")
            }
            self = .drive(folderId: try c.decode(String.self, forKey: .folderId), libraryId: libraryId)
        case "dropbox":
            let libraryId = try c.decode(String.self, forKey: .libraryId)
            guard DriveFormat.isLibraryId(libraryId) else {
                throw DecodingError.dataCorruptedError(forKey: .libraryId, in: c, debugDescription: "Not a library id")
            }
            self = .dropbox(folderId: try c.decode(String.self, forKey: .folderId), libraryId: libraryId)
        case "onedrive":
            let libraryId = try c.decode(String.self, forKey: .libraryId)
            guard DriveFormat.isLibraryId(libraryId) else {
                throw DecodingError.dataCorruptedError(forKey: .libraryId, in: c, debugDescription: "Not a library id")
            }
            self = .onedrive(folderId: try c.decode(String.self, forKey: .folderId), libraryId: libraryId)
        case "s3":
            let bucket = try c.decode(String.self, forKey: .bucket)
            let prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
            self = .s3(bucket: bucket, prefix: prefix)
        case "webdav":
            let endpoint = try c.decode(String.self, forKey: .endpoint)
            let folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
            self = .webdav(endpoint: endpoint, folder: folder)
        default:
            // A location from a newer version: never guess, never read it as Telegram.
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown library kind")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .telegram(let id):
            try c.encode("telegram", forKey: .kind)
            try c.encode(id, forKey: .chatId)
        case .drive(let folder, let libraryId):
            try c.encode("drive", forKey: .kind)
            try c.encode(folder, forKey: .folderId)
            try c.encode(libraryId, forKey: .libraryId)
        case .dropbox(let folder, let libraryId):
            try c.encode("dropbox", forKey: .kind)
            try c.encode(folder, forKey: .folderId)
            try c.encode(libraryId, forKey: .libraryId)
        case .onedrive(let folder, let libraryId):
            try c.encode("onedrive", forKey: .kind)
            try c.encode(folder, forKey: .folderId)
            try c.encode(libraryId, forKey: .libraryId)
        case .s3(let bucket, let prefix):
            try c.encode("s3", forKey: .kind)
            try c.encode(bucket, forKey: .bucket)
            try c.encode(prefix, forKey: .prefix)
        case .webdav(let endpoint, let folder):
            try c.encode("webdav", forKey: .kind)
            try c.encode(endpoint, forKey: .endpoint)
            try c.encode(folder, forKey: .folder)
        }
    }
}
