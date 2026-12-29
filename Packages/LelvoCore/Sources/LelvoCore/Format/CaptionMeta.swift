import Foundation
import CryptoKit

/// Format-1 caption metadata (docs/CLOUD_FORMAT.md §3.1). Field names are the wire keys.
public struct CaptionMeta: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case original = "o", pairedVideo = "pv", thumbnail = "t", smoothPreview = "sp", edited = "e"
        /// Screen copy of a big photo (docs/CLOUD_FORMAT.md §2). Versions before it skip these messages as unreadable.
        case screenCopy = "d"
        /// The edit's adjustment data as Photos keeps it (`Adjustments.plist`) and its secondary data.
        case adjustment = "ad", adjustmentSecondary = "ad2"
        /// The RAW of a RAW + JPEG pair; the edited video of an edited Live Photo; metadata that doesn't fit the caption.
        case rawAlternate = "ra", editedPairedVideo = "epv", metadata = "md"
    }
    public enum Kind: String, Codable, Sendable { case photo = "p", video = "v", live = "l" }

    public var v: Int = 1
    public var id: String
    public var r: Role
    public var k: Kind
    public var h: String
    public var n: String
    public var m: String?
    public var s: Int64
    public var t: Int64?
    public var tz: Int?
    public var g: [Double]?
    public var wh: [Int]?
    public var d: Double?
    public var c: String?
    public var hdr: Int?
    public var a: [String]?
    public var fav: Int?
    public var p: [Int64]?
    public var e: Int?
    public var src: String?
    /// Photos local identifier of the asset on the uploading device. iOS keeps it across app reinstalls on
    /// that device, so a restore links cloud items back to their photos exactly.
    public var l: String?
    /// On the original: 1 when the item also has an edited version (role `e`), so a restore can tell it's missing.
    public var ed: Int?
    /// 1 when the item was hidden in Photos: not shown in the timeline, restored hidden.
    public var hid: Int?
    /// ThumbHash of the photo (`ThumbHash`), standard Base64, about 34 characters: a blurred placeholder to show before the
    /// thumbnail has downloaded. Optional, and the first field dropped when a caption is too long. Readers that don't know
    /// it ignore it (§3.1).
    public var th: String?

    public init(id: String, role: Role, kind: Kind, sha256: String, name: String, size: Int64) {
        self.id = id.lowercased()
        self.r = role
        self.k = kind
        self.h = sha256
        self.n = name
        self.s = size
    }

    /// Split info, if this message is one part of a split resource.
    public var part: (index: Int, count: Int, size: Int64)? {
        guard let p, p.count == 3 else { return nil }
        return (Int(p[0]), Int(p[1]), p[2])
    }

    public var isEncrypted: Bool { e == 1 }

    public var latitude: Double? { g.flatMap { $0.count >= 2 ? $0[0] : nil } }
    public var longitude: Double? { g.flatMap { $0.count >= 2 ? $0[1] : nil } }

    public static func roundedGPS(_ lat: Double, _ lon: Double, _ alt: Double? = nil) -> [Double] {
        func r6(_ x: Double) -> Double { (x * 1_000_000).rounded() / 1_000_000 }
        var out = [r6(lat), r6(lon)]
        if let alt { out.append((alt * 10).rounded() / 10) }
        return out
    }
}

public enum CaptionError: Error, Equatable {
    case notLelvo
    case malformed
    case unsupportedVersion(Int)
    case encryptedNeedsKey
}

/// Encodes/decodes captions: `CG1:{json}` (plain) or `CG1E:base64(nonce|ct|tag)` (E2E).
public enum CaptionCodec {
    public static let plainPrefix = "CG1:"
    public static let encryptedPrefix = "CG1E:"
    public static let maxLength = 1000

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    public static func json(_ meta: CaptionMeta) throws -> Data { try encoder.encode(meta) }

    /// Whether the caption keeps all of `meta.a` (the album names). When it doesn't, the writer stores them in an `md`
    /// resource (`ExtraMetadata`) instead of letting `encode` drop them.
    public static func keepsAlbums(_ meta: CaptionMeta, captionKey: SymmetricKey? = nil) throws -> Bool {
        guard meta.a != nil else { return true }
        // `th` goes first when a caption is too long, so it must not be the reason the albums are moved out.
        var withoutHash = meta
        withoutHash.th = nil
        return try render(withoutHash, captionKey: captionKey).count <= maxLength
    }

    /// Builds the caption, dropping optional fields until it fits in `maxLength` characters (§3.1).
    public static func encode(_ meta: CaptionMeta, captionKey: SymmetricKey? = nil) throws -> String {
        var m = meta
        for step in 0...5 {
            let caption = try render(m, captionKey: captionKey)
            if caption.count <= maxLength { return caption }
            switch step {
            case 0: m.th = nil
            case 1: m.a = nil
            case 2: m.c = nil
            case 3: m.l = nil
            case 4: m.n = truncatedName(m.n, by: caption.count - maxLength + 8)
            default: break
            }
        }
        return try render(m, captionKey: captionKey)
    }

    static func render(_ meta: CaptionMeta, captionKey: SymmetricKey?) throws -> String {
        let data = try json(meta)
        guard let key = captionKey else { return plainPrefix + String(decoding: data, as: UTF8.self) }
        return encryptedPrefix + (try E2EKeys.sealCaption(data, key: key)).base64EncodedString()
    }

    static func truncatedName(_ name: String, by excess: Int) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        let keep = max(8, base.count - max(0, excess))
        let cut = String(base.prefix(keep))
        return ext.isEmpty ? cut : "\(cut).\(ext)"
    }

    public static func isLelvo(_ caption: String) -> Bool {
        caption.hasPrefix(plainPrefix) || caption.hasPrefix(encryptedPrefix)
    }

    public static func decode(_ caption: String, captionKey: SymmetricKey? = nil) throws -> CaptionMeta {
        let data: Data
        if caption.hasPrefix(plainPrefix) {
            // An encrypted library (captionKey != nil) never accepts plaintext items.
            guard captionKey == nil else { throw CaptionError.malformed }
            data = Data(caption.dropFirst(plainPrefix.count).utf8)
        } else if caption.hasPrefix(encryptedPrefix) {
            guard let key = captionKey else { throw CaptionError.encryptedNeedsKey }
            guard let blob = Data(base64Encoded: String(caption.dropFirst(encryptedPrefix.count))) else { throw CaptionError.malformed }
            do { data = try E2EKeys.openCaption(blob, key: key) } catch { throw CaptionError.malformed }
        } else {
            throw CaptionError.notLelvo
        }
        let meta: CaptionMeta
        do { meta = try JSONDecoder().decode(CaptionMeta.self, from: data) } catch { throw CaptionError.malformed }
        guard meta.v == 1 else { throw CaptionError.unsupportedVersion(meta.v) }
        guard UUID(uuidString: meta.id) != nil, meta.h.count == 64 else { throw CaptionError.malformed }
        // Bound resource size (0 .. 1 TB) so summing sizes across items/parts can never overflow Int64.
        guard meta.s >= 0, meta.s <= 1_000_000_000_000 else { throw CaptionError.malformed }
        if let p = meta.p {
            guard p.count == 3,
                  p[1] >= 1, p[1] <= 10_000,
                  p[0] >= 0, p[0] < p[1],
                  p[2] >= 0, p[2] <= 1_000_000_000_000 else { throw CaptionError.malformed }
        }
        return meta
    }
}
