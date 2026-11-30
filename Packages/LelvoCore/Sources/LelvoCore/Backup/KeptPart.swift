import Foundation

/// A part kept on disk until its provider confirms it, so an upload resumed after the app was killed sends exactly
/// the bytes the saved session started with (Drive, phase-3-drive.md). An encrypted part made again would differ: CGFE
/// seals each chunk with a new nonce. The record says where encryption got to after the part (`after`), so the next
/// part continues the same ciphertext with the same salt.
///
/// The part file is complete before its record is written, so a record always describes a whole file.
public struct KeptPart: Codable, Equatable, Sendable {
    public var size: Int64
    /// SHA-256 (lowercase hex) of the part's bytes; the provider's resumable session is keyed by it.
    public var sha256: String
    /// Offset of the part in the stored stream.
    public var base: Int64
    public var partCount: Int
    /// The resource's plaintext hash: a changed photo never reuses old bytes.
    public var plaintextHash: String
    public var encrypted: Bool
    /// The CGFE salt of the file these bytes belong to.
    public var fileSalt: Data?
    /// Where encryption stands after this part.
    public var after: FileCrypto.ResumePoint?

    public init(size: Int64, sha256: String, base: Int64, partCount: Int, plaintextHash: String, encrypted: Bool,
                fileSalt: Data?, after: FileCrypto.ResumePoint?) {
        self.size = size
        self.sha256 = sha256
        self.base = base
        self.partCount = partCount
        self.plaintextHash = plaintextHash
        self.encrypted = encrypted
        self.fileSalt = fileSalt
        self.after = after
    }

    public struct Key: Hashable, Sendable {
        public var itemId: String
        public var role: String
        public var index: Int
        public init(itemId: String, role: String, index: Int) {
            self.itemId = itemId
            self.role = role
            self.index = index
        }
        var fileName: String {
            let safe = { (s: String) in s.filter { $0.isLetter || $0.isNumber || $0 == "-" } }
            return "\(safe(itemId)).\(safe(role)).\(index)"
        }
    }

    /// Resumable sessions last about a week; older kept parts are useless.
    public static let maxAge: TimeInterval = 7 * 24 * 3600

    /// True when these kept bytes are exactly the part the upload needs now. `continuing` is the saved point the
    /// parts already confirmed end at (nil for the first part): a later part must belong to the same ciphertext.
    public func matches(size: Int64, base: Int64, partCount: Int, plaintextHash: String, encrypted: Bool,
                        continuing: FileCrypto.ResumePoint?) -> Bool {
        guard self.size == size, self.base == base, self.partCount == partCount, self.plaintextHash == plaintextHash,
              self.encrypted == encrypted, sha256.count == 64 else { return false }
        guard encrypted else { return true }
        if base == 0 { return continuing == nil }
        guard let continuing, continuing.cipherOffset == base, continuing.plaintextHash == plaintextHash,
              let salt = fileSalt else { return false }
        return continuing.fileSalt == salt
    }

    // MARK: - Files

    static func folder(in staging: URL) -> URL { staging.appendingPathComponent("kept", isDirectory: true) }

    public static func url(_ key: Key, in staging: URL) -> URL {
        folder(in: staging).appendingPathComponent(key.fileName + ".part")
    }

    static func recordURL(_ key: Key, in staging: URL) -> URL {
        folder(in: staging).appendingPathComponent(key.fileName + ".json")
    }

    /// The record, when both it and a part file of its size are there.
    public static func load(_ key: Key, in staging: URL) -> KeptPart? {
        guard let data = try? Data(contentsOf: recordURL(key, in: staging)),
              let kept = try? JSONDecoder().decode(KeptPart.self, from: data),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url(key, in: staging).path),
              (attrs[.size] as? NSNumber)?.int64Value == kept.size else { return nil }
        return kept
    }

    /// Moves the finished part into the kept folder, then writes its record. Returns the part's new place.
    public static func save(_ part: URL, key: Key, in staging: URL, record: KeptPart) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder(in: staging), withIntermediateDirectories: true)
        remove(key, in: staging)
        let dst = url(key, in: staging)
        try fm.moveItem(at: part, to: dst)
        try JSONEncoder().encode(record).write(to: recordURL(key, in: staging), options: .atomic)
        return dst
    }

    public static func remove(_ key: Key, in staging: URL) {
        try? FileManager.default.removeItem(at: recordURL(key, in: staging))
        try? FileManager.default.removeItem(at: url(key, in: staging))
    }

    /// Removes kept parts older than a session lasts. Cheap: the folder holds at most a few files.
    public static func prune(in staging: URL, now: Date = Date()) {
        let fm = FileManager.default
        let dir = folder(in: staging)
        guard let names = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in names {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(date) > maxAge { try? fm.removeItem(at: url) }
        }
    }

    /// A stored name that says nothing about the photo (phase-3-drive.md: random 32 hex + `.cg`).
    public static func opaqueName() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() + ".cg"
    }
}
