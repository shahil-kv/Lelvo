import Foundation

/// Format 2: libraries in Google Drive (CLOUD_FORMAT §10, issue #149). Telegram libraries never use this.
public enum DriveFormat {
    public static let headerFileName = "library.cg"
    /// The folder in My Drive that holds every library (§10.1). The user may rename or move it.
    public static let rootFolderName = "Lelvo"
    public static let defaultLibraryTitle = "Lelvo Library"
    /// Lelvo's colour for its folders; Drive shows the nearest colour it has.
    public static let folderColor = "#4E01F1"

    /// Hidden tags (`appProperties`), the only thing that identifies Lelvo's folders and files. Names, descriptions and
    /// places can all change in Drive; these can't be seen or edited there.
    public enum Tag {
        public static let kind = "lelvoKind"
        public static let libraryId = "lelvoLibraryId"
        public static let root = "root"
        public static let library = "library"
        public static let header = "header"
        public static let readMe = "readme"
    }

    /// A new library id: 32 lowercase hex characters.
    public static func newLibraryId() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    public static func isLibraryId(_ id: String) -> Bool {
        let u = Array(id.utf8)
        return u.count == 32 && u.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// §10.1: the library id of a folder whose tags make it a library; nil for anything else, whatever its name.
    public static func libraryId(appProperties: [String: String]) -> String? {
        guard appProperties[Tag.kind] == Tag.library, let id = appProperties[Tag.libraryId], isLibraryId(id) else { return nil }
        return id
    }

    /// The note left in each library folder for anyone who opens it in Drive (optional; readers skip it).
    public static let readMeName = "Read me - Lelvo.txt"
    public static let readMeText = """
    This folder holds a Lelvo library. Your photos and videos in it are end-to-end encrypted, so they open only in the \
    Lelvo app.

    You can rename this folder or move it. Please don't edit, move or delete the files inside it: Lelvo needs them to \
    show and restore your photos and videos.

    Lelvo is not affiliated with or endorsed by Google.

    """
    /// Drive keeps a 16 KB `description` and refuses 25 KB (spike 3.1).
    public static let maxCaptionBytes = 16_384
    /// Fixed per-file limit (§10.6): the same as standard Telegram, so one part sits beside the export.
    public static let partLimit = PartLayout.standardLimit

    /// §10.2: a caption longer than this is a writer bug, and the object is not written.
    public static func captionFits(_ caption: String) -> Bool { caption.utf8.count <= maxCaptionBytes }

    /// §10.2: 32 lowercase hex characters + `.cg`.
    public static func isObjectName(_ name: String) -> Bool {
        let u = Array(name.utf8)
        guard u.count == 35, name.hasSuffix(".cg") else { return false }
        return u.prefix(32).allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// A new opaque object name (§10.2).
    public static func newObjectName() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + ".cg"
    }

    /// §10.1: header lines from `library.cg`.
    public static func headerLines(_ data: Data) -> [String] {
        // Split on the byte: Swift reads "\r\n" as one Character, so a String split on "\n" misses CRLF lines.
        data.split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { line -> String in
                let bytes = line.last == 0x0D ? line.dropLast() : line
                return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
    }

    public static func headerData(_ lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }

    /// §10.1: the header's second copy, in the library folder's hidden tags (`lelvoHeader00`, `lelvoHeader01`, … plus
    /// `lelvoHeaderSha`). A user can delete `library.cg` in Drive but can't see or edit a folder's tags, and the
    /// recovery key is no help without a header. Drive allows 124 bytes for a tag's key and value together and 30 tags
    /// per app on a file; a library folder already has 2.
    public enum HeaderCopy {
        public static let keyPrefix = "lelvoHeader"
        public static let shaKey = "lelvoHeaderSha"
        public static let chunkBytes = 100
        public static let maxChunks = 25

        public static func key(_ index: Int) -> String { keyPrefix + String(format: "%02d", index) }

        /// The tags that hold `lines`: each chunk, the text's SHA-256 (first 16 hex), and nil for every unused chunk key
        /// (Drive removes a tag set to null, so a shorter header never keeps an old tail). nil when the text isn't
        /// ASCII or doesn't fit.
        public static func tags(_ lines: [String]) -> [String: String?]? {
            let text = Array(headerData(lines))
            guard !text.isEmpty, text.allSatisfy({ $0 < 0x80 }), text.count <= chunkBytes * maxChunks else { return nil }
            var out: [String: String?] = [shaKey: sha(text)]
            for i in 0..<maxChunks {
                let start = i * chunkBytes
                out[key(i)] = start < text.count ? String(decoding: text[start..<min(start + chunkBytes, text.count)], as: UTF8.self) : String?.none
            }
            return out
        }

        /// The header lines in a folder's tags; empty when there is no copy or it doesn't match its checksum (a missing
        /// or edited chunk is never read as a shorter header).
        public static func lines(_ appProperties: [String: String]) -> [String] {
            var text = ""
            for i in 0..<maxChunks {
                guard let chunk = appProperties[key(i)] else { break }
                text += chunk
            }
            guard !text.isEmpty, appProperties[shaKey] == sha(Array(text.utf8)) else { return [] }
            return headerLines(Data(text.utf8))
        }

        static func sha(_ bytes: [UInt8]) -> String { String(IndexCodec.sha256Hex(Data(bytes)).prefix(16)) }
    }

    /// §10.1: the header a reader uses: `library.cg`'s lines when it has any, else the folder's copy.
    public static func chosenHeader(file: [String], copy: [String]) -> [String] { file.isEmpty ? copy : file }

    /// Where an object sits in the object order (§10.4), in place of a Telegram message id.
    public struct OrderKey: Comparable, Hashable, Sendable {
        public let created: Date
        public let fileId: String

        public init(created: Date, fileId: String) {
            self.created = created
            self.fileId = fileId
        }

        public static func < (a: OrderKey, b: OrderKey) -> Bool {
            if a.created != b.created { return a.created < b.created }
            // UTF-8 bytes, not Swift's String ordering (which is Unicode-aware).
            return a.fileId.utf8.lexicographicallyPrecedes(b.fileId.utf8)
        }
    }

    /// RFC 3339 `createdTime` as an instant; nil when it can't be read.
    public static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// §10.3: size and SHA-256 must both match; no checksum is no confirmation.
    public static func confirms(sentSize: Int64, sentSha256: String, storedSize: Int64, storedSha256: String?) -> Bool {
        guard sentSize == storedSize, let stored = storedSha256 else { return false }
        return stored.lowercased() == sentSha256.lowercased()
    }

    /// Message ids for the indexer (§7 step 3 keeps the lowest), given in object order: 1 for the first object.
    /// Lets the Telegram indexer and note rules run unchanged on a Drive listing.
    public static func orderedRanks(_ keys: [OrderKey]) -> [OrderKey: Int64] {
        var out: [OrderKey: Int64] = [:]
        for (i, k) in keys.sorted().enumerated() { out[k] = Int64(i + 1) }
        return out
    }
}
