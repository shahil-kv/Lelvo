import CryptoKit
import Foundation

/// Supported storage backends for zero-knowledge encrypted share links.
/// Telegram is intentionally excluded (Telegram API terms prohibit using Telegram as a public share host).
public enum ShareHostKind: String, Codable, Equatable, Sendable {
    case drive = "d"
    case s3 = "s"

    public static func from(storageKind: StorageKind) -> ShareHostKind? {
        switch storageKind {
        case .drive: return .drive
        case .s3: return .s3
        case .telegram, .dropbox, .onedrive, .webdav, .lelvoCloud: return nil
        }
    }
}

public enum ShareExpiry: CaseIterable, Equatable, Sendable {
    case hours24
    case days7
    case days30
    case never

    public var label: String {
        switch self {
        case .hours24: return "24 hours"
        case .days7: return "7 days"
        case .days30: return "30 days"
        case .never: return "No expiry"
        }
    }

    public func expirationDate(from now: Date = Date()) -> Date? {
        switch self {
        case .hours24: return now.addingTimeInterval(24 * 3600)
        case .days7: return now.addingTimeInterval(7 * 24 * 3600)
        case .days30: return now.addingTimeInterval(30 * 24 * 3600)
        case .never: return nil
        }
    }
}

public struct SharedMediaEntry: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let mime: String
    public let size: Int64
    public let width: Int
    public let height: Int
    public let objectId: String
    public let thumbId: String?

    public init(
        id: String,
        name: String,
        mime: String,
        size: Int64,
        width: Int = 0,
        height: Int = 0,
        objectId: String,
        thumbId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.mime = mime
        self.size = size
        self.width = width
        self.height = height
        self.objectId = objectId
        self.thumbId = thumbId
    }
}

public struct ShareManifest: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let v: Int
    public let id: String
    public let title: String
    public let createdAt: Int64
    public let expiresAt: Int64?
    public let allowDownload: Bool
    public let items: [SharedMediaEntry]

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        createdAt: Date = Date(),
        expiresAt: Date? = nil,
        allowDownload: Bool = true,
        items: [SharedMediaEntry]
    ) {
        self.v = Self.currentVersion
        self.id = id
        self.title = title
        self.createdAt = Int64(createdAt.timeIntervalSince1970)
        self.expiresAt = expiresAt.map { Int64($0.timeIntervalSince1970) }
        self.allowDownload = allowDownload
        self.items = items
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return Int64(now.timeIntervalSince1970) >= expiresAt
    }
}

public enum ShareLinkError: Error, Equatable, Sendable {
    case unsupportedProvider
    case invalidKeyLength
    case invalidURL
    case decryptionFailed
    case expired
}

/// Zero-knowledge encrypted share link builder, parser, and AES-256-GCM manifest codec (`lelvo-share-v1`).
/// Every share link uses an isolated 256-bit ephemeral key placed strictly in the URL `#fragment`.
public enum ShareLink {
    public static let baseOrigin = "https://lelvo.app/s"
    private static let aad = Data("lelvo-share-v1".utf8)
    public static let keyByteCount = 32
    /// Practical upper bound for single-blob in-browser WebCrypto decryption and mobile RAM safety (100 MiB).
    public static let maxItemBytes: Int64 = 100 * 1024 * 1024

    private static let webDisplayableImageMimes: Set<String> = [
        "image/jpeg", "image/jpg", "image/png", "image/webp", "image/gif", "image/avif",
    ]

    /// Item-scoped AAD identifier for an item's web-viewable preview blob (`thumbId`).
    /// Keeps preview blobs cryptographically isolated from full-resolution `objectId` blobs.
    public static func thumbItemId(for itemId: String) -> String {
        "\(itemId):thumb"
    }

    /// True when standard desktop and mobile browsers (Chrome, Safari, Firefox, Edge) render this image inline.
    /// Non-web image formats such as HEIC, HEIF, DNG, or TIFF get a companion JPEG preview (`thumbId`) while
    /// preserving the untouched original file in `objectId` for downloads.
    public static func isWebDisplayableImage(mime: String) -> Bool {
        let normalized = mime.split(separator: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return webDisplayableImageMimes.contains(normalized)
    }

    public struct Parsed: Equatable, Sendable {
        public let host: ShareHostKind
        public let manifestObjectId: String
        public let key: Data

        public init(host: ShareHostKind, manifestObjectId: String, key: Data) {
            self.host = host
            self.manifestObjectId = manifestObjectId
            self.key = key
        }
    }

    /// Generates a fresh 256-bit CSPRNG key for a single share link (never reuses the library master key).
    public static func generateKey() -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { Data($0) }
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func base64URLDecode(_ text: String) -> Data? {
        var padded = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = padded.count % 4
        if rem > 0 { padded.append(String(repeating: "=", count: 4 - rem)) }
        return Data(base64Encoded: padded)
    }

    /// Builds `https://lelvo.app/s/<host>/<manifestObjectId>#<base64urlKey>`.
    public static func buildURL(host: ShareHostKind, manifestObjectId: String, key: Data) throws -> URL {
        guard key.count == keyByteCount else { throw ShareLinkError.invalidKeyLength }
        let cleanId = manifestObjectId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, !cleanId.contains("/"), !cleanId.contains("#"), !cleanId.contains("?") else {
            throw ShareLinkError.invalidURL
        }
        let encodedKey = base64URLEncode(key)
        guard let url = URL(string: "\(baseOrigin)/\(host.rawValue)/\(cleanId)#\(encodedKey)") else {
            throw ShareLinkError.invalidURL
        }
        return url
    }

    /// Parses a share link URL, strictly requiring HTTPS and the key in the `#fragment`.
    public static func parseURL(_ url: URL) throws -> Parsed {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == "https",
              let fragment = comps.fragment, !fragment.isEmpty,
              let key = base64URLDecode(fragment), key.count == keyByteCount else {
            throw ShareLinkError.invalidURL
        }
        let parts = comps.path.split(separator: "/").map(String.init)
        // Expected path: /s/<host>/<manifestObjectId>
        guard parts.count == 3, parts[0] == "s",
              let host = ShareHostKind(rawValue: parts[1]),
              !parts[2].isEmpty else {
            throw ShareLinkError.invalidURL
        }
        return Parsed(host: host, manifestObjectId: parts[2], key: key)
    }

    /// Encrypts `manifest` using AES-256-GCM with AAD `"lelvo-share-v1"` -> `nonce (12) || ciphertext || tag (16)`.
    public static func encryptManifest(_ manifest: ShareManifest, key: Data) throws -> Data {
        guard key.count == keyByteCount else { throw ShareLinkError.invalidKeyLength }
        let plaintext = try JSONEncoder().encode(manifest)
        let symKey = SymmetricKey(data: key)
        let sealed = try AES.GCM.seal(plaintext, using: symKey, authenticating: aad)
        guard let combined = sealed.combined else { throw ShareLinkError.decryptionFailed }
        return combined
    }

    /// Decrypts and verifies a `lelvo-share-v1` manifest blob.
    public static func decryptManifest(_ combined: Data, key: Data, now: Date = Date()) throws -> ShareManifest {
        guard key.count == keyByteCount else { throw ShareLinkError.invalidKeyLength }
        let symKey = SymmetricKey(data: key)
        let manifest: ShareManifest
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(box, using: symKey, authenticating: aad)
            manifest = try JSONDecoder().decode(ShareManifest.self, from: plaintext)
        } catch {
            throw ShareLinkError.decryptionFailed
        }
        if manifest.isExpired(at: now) {
            throw ShareLinkError.expired
        }
        return manifest
    }

    /// Encrypts one shared media/thumbnail blob with AES-256-GCM using item-scoped AAD `"lelvo-share-v1:<itemId>"`.
    /// Decrypted directly in the zero-knowledge browser viewer via WebCrypto `crypto.subtle.decrypt`.
    public static func encryptBlob(_ plaintext: Data, key: Data, itemId: String) throws -> Data {
        guard key.count == keyByteCount else { throw ShareLinkError.invalidKeyLength }
        let symKey = SymmetricKey(data: key)
        let itemAAD = Data("lelvo-share-v1:\(itemId)".utf8)
        let sealed = try AES.GCM.seal(plaintext, using: symKey, authenticating: itemAAD)
        guard let combined = sealed.combined else { throw ShareLinkError.decryptionFailed }
        return combined
    }

    /// Decrypts one shared media/thumbnail blob encrypted by `encryptBlob`.
    public static func decryptBlob(_ combined: Data, key: Data, itemId: String) throws -> Data {
        guard key.count == keyByteCount else { throw ShareLinkError.invalidKeyLength }
        let symKey = SymmetricKey(data: key)
        let itemAAD = Data("lelvo-share-v1:\(itemId)".utf8)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: symKey, authenticating: itemAAD)
        } catch {
            throw ShareLinkError.decryptionFailed
        }
    }
}
