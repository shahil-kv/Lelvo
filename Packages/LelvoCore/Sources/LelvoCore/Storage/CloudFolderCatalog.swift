import Foundation
import CryptoKit

/// Shared encrypted-folder primitives for cloud providers whose listing APIs do not return arbitrary 16 KB
/// per-file descriptions inline (Dropbox and Microsoft OneDrive).
///
/// Format-1 compatibility (AGENTS.md 2):
/// - Every media object is written as exact CGFE ciphertext `<32hex>.cg` at the library folder root.
/// - Its already-encrypted caption (`CG1E:...`, `CGT1:...`, `CGM1:...`) is written to an immutable sidecar
///   `meta/<32hex>.cgm` **before `put()` returns** (zero data loss on kill, zero write races across devices).
/// - A compacted cache `catalog.cgc` (JSON lines of `{n, i, s, d, c}`) stores only those same encrypted
///   captions so restoring 10,000+ objects takes one GET (~1 s) instead of 10,000 per-file reads. Any object
///   missing from `catalog.cgc` falls back to its `meta/<name>.cgm` and self-heals the catalog.
public enum CloudFolderCatalog {
    public static let headerFileName = DriveFormat.headerFileName
    public static let libraryIdFileName = "library.id"
    public static let catalogFileName = "catalog.cgc"
    public static let metaFolderName = "meta"
    public static let metaSuffix = ".cgm"
    public static let readMeName = DriveFormat.readMeName

    /// One library folder inside a provider's App Folder (`/Apps/Lelvo/<title>/`).
    public struct Library: Hashable, Sendable {
        public let kind: StorageKind
        public let folderId: String
        public let libraryId: String
        public let title: String

        public init(kind: StorageKind, folderId: String, libraryId: String, title: String) {
            self.kind = kind
            self.folderId = folderId
            self.libraryId = libraryId
            self.title = title
        }

        public var location: LibraryLocation {
            switch kind {
            case .dropbox: return .dropbox(folderId: folderId, libraryId: libraryId)
            case .onedrive: return .onedrive(folderId: folderId, libraryId: libraryId)
            case .drive: return .drive(folderId: folderId, libraryId: libraryId)
            case .s3: return .s3(bucket: folderId, prefix: libraryId)
            case .webdav: return .webdav(endpoint: folderId, folder: libraryId)
            default: return .drive(folderId: folderId, libraryId: libraryId)
            }
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        /// Object filename (e.g. `<32hex>.cg`).
        public var n: String
        /// Provider's stable object id.
        public var i: String
        /// Stored byte size.
        public var s: Int64
        /// Created timestamp (Unix seconds).
        public var d: Double
        /// Already-encrypted caption string (`CG1E:...`, `CGT1:...`, `CGM1:...`).
        public var c: String

        public init(name: String, id: String, size: Int64, date: Date, caption: String) {
            self.n = name
            self.i = id
            self.s = size
            self.d = date.timeIntervalSince1970
            self.c = caption
        }
    }

    public static func metaFileName(for objectName: String) -> String {
        objectName + metaSuffix
    }

    public static func isSystemFile(_ name: String) -> Bool {
        name == headerFileName || name == libraryIdFileName || name == catalogFileName || name == readMeName
    }

    public static func encode(_ entries: [String: Entry]) -> Data {
        let enc = JSONEncoder()
        var out = Data()
        for key in entries.keys.sorted() {
            guard let entry = entries[key], let line = try? enc.encode(entry) else { continue }
            out.append(line)
            out.append(0x0A)
        }
        return out
    }

    public static func decode(_ data: Data) -> [String: Entry] {
        guard !data.isEmpty else { return [:] }
        let dec = JSONDecoder()
        var map: [String: Entry] = [:]
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let entry = try? dec.decode(Entry.self, from: Data(line)) {
                map[entry.n] = entry
            }
        }
        return map
    }

    public static func readMeText(providerName: String) -> String {
        """
        This folder holds a Lelvo library. Your photos and videos in it are end-to-end encrypted, so they open only in the \
        Lelvo app.

        You can rename this folder. Please don't edit, move or delete the files inside it: Lelvo needs them to show and \
        restore your photos and videos.

        Lelvo is not affiliated with or endorsed by \(providerName).

        """
    }
}

/// Dropbox's official `content_hash`: split bytes into 4 MiB blocks, SHA-256 each block, then SHA-256 the
/// concatenation of all block digests (hex lowercase). Verified against Dropbox's published algorithm.
public enum DropboxContentHash {
    public static let blockSize = 4 * 1024 * 1024

    public static func hash(data: Data) -> String {
        var outer = SHA256()
        var offset = 0
        while offset < data.count {
            let end = min(data.count, offset + blockSize)
            let blockHash = SHA256.hash(data: data[offset..<end])
            outer.update(data: Data(blockHash))
            offset = end
        }
        return outer.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func hash(fileURL: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { try? fh.close() }
        var outer = SHA256()
        while true {
            var block = Data()
            block.reserveCapacity(blockSize)
            while block.count < blockSize {
                let remaining = blockSize - block.count
                let chunk = try fh.read(upToCount: min(remaining, 256 * 1024)) ?? Data()
                if chunk.isEmpty { break }
                block.append(chunk)
            }
            if block.isEmpty { break }
            let blockHash = SHA256.hash(data: block)
            outer.update(data: Data(blockHash))
        }
        return outer.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Microsoft OneDrive's official 160-bit `QuickXorHash` (returned in Graph `file.hashes.quickXorHash`, Base64).
/// Pure Swift implementation matching Microsoft's reference C# algorithm (zero dependencies, AGENTS.md 7).
public struct QuickXorHash: Sendable {
    private static let widthInBits = 160
    private static let shift = 11
    private static let cellCount = 3 // 3 x UInt64 = 192 bits holding 160-bit circular shift vector

    private var data: [UInt64] = [0, 0, 0]
    private var lengthSoFar: UInt64 = 0
    private var shifted: Int = 0

    public init() {}

    public mutating func update(_ bytes: Data) {
        for byte in bytes {
            let vectorIndex = shifted / 64
            let bitOffset = shifted % 64
            let val = UInt64(byte)
            data[vectorIndex] ^= (val << bitOffset)
            if bitOffset > 56 {
                let overflow = val >> (64 - bitOffset)
                if vectorIndex == 2 {
                    data[0] ^= overflow
                } else {
                    data[vectorIndex + 1] ^= overflow
                }
            } else if vectorIndex == 2 && bitOffset > 24 {
                // Fold bits past bit 160 (bit 32 of cell 2) back into cell 0.
                let fold = data[2] >> 32
                data[2] &= 0xFFFF_FFFF
                data[0] ^= fold
            }
            shifted += Self.shift
            if shifted >= Self.widthInBits {
                shifted -= Self.widthInBits
            }
            lengthSoFar &+= 1
        }
    }

    public func finalizeBase64() -> String {
        var cells = data
        // Fold any remaining bits past bit 160 back into cell 0.
        let overflow = cells[2] >> 32
        cells[2] &= 0xFFFF_FFFF
        cells[0] ^= overflow

        var out = [UInt8](repeating: 0, count: 20)
        for i in 0..<8 { out[i] = UInt8((cells[0] >> (i * 8)) & 0xFF) }
        for i in 0..<8 { out[8 + i] = UInt8((cells[1] >> (i * 8)) & 0xFF) }
        for i in 0..<4 { out[16 + i] = UInt8((cells[2] >> (i * 8)) & 0xFF) }

        // XOR the 64-bit little-endian file length into the last 8 bytes (bytes 12..19).
        var len = lengthSoFar
        for i in 0..<8 {
            out[12 + i] ^= UInt8(len & 0xFF)
            len >>= 8
        }
        return Data(out).base64EncodedString()
    }

    public static func hash(data: Data) -> String {
        var h = QuickXorHash()
        h.update(data)
        return h.finalizeBase64()
    }

    public static func hash(fileURL: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { try? fh.close() }
        var h = QuickXorHash()
        while true {
            let chunk = try fh.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            h.update(chunk)
        }
        return h.finalizeBase64()
    }
}
