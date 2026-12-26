import Foundation

/// Where a library lives: a Telegram channel or a Drive library folder (CLOUD_FORMAT §1, §10.1). The app keeps one
/// current location; everything that belongs to a library (its key, scan position, snapshots) is tied to `key`, so
/// switching can never apply one library's state to another.
public enum LibraryLocation: Hashable, Sendable {
    case telegram(chatId: Int64)
    /// `folderId` is where it is now; `libraryId` is its hidden tag, which never changes (§10.1).
    case drive(folderId: String, libraryId: String)
    /// S3-compatible BYO cloud bucket + optional prefix (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
    case s3(bucket: String, prefix: String)

    public var kind: StorageKind {
        switch self {
        case .telegram: .telegram
        case .drive, .s3: .drive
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

    /// A stable name for per-library state. Telegram keeps the bare chat id it always used, so existing installs read
    /// their saved state unchanged.
    public var key: String {
        switch self {
        case .telegram(let id): String(id)
        case .drive(_, let libraryId): "drive:" + libraryId
        case .s3(let bucket, let prefix): "s3:\(bucket):\(prefix)"
        }
    }

    /// The same library, whatever folder id it was found at (a folder id is stable, but the tag is the identity).
    public func isSameLibrary(as other: LibraryLocation) -> Bool { key == other.key }
}

extension LibraryLocation: Codable {
    private enum CodingKeys: String, CodingKey { case kind, chatId, folderId, libraryId, bucket, prefix }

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
        case "s3":
            let bucket = try c.decode(String.self, forKey: .bucket)
            let prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? ""
            self = .s3(bucket: bucket, prefix: prefix)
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
        case .s3(let bucket, let prefix):
            try c.encode("s3", forKey: .kind)
            try c.encode(bucket, forKey: .bucket)
            try c.encode(prefix, forKey: .prefix)
        }
    }
}
