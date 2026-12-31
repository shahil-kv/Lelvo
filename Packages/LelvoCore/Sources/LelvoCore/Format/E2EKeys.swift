import Foundation
import CryptoKit

/// Key material for end-to-end encrypted libraries (docs/CLOUD_FORMAT.md §6).
public struct E2EKeys: Sendable {
    public static let defaultIterations: UInt32 = 600_000
    public static let minimumIterations: UInt32 = 100_000
    /// Unlocking refuses more than this: the count comes from the channel header, and billions of PBKDF2 rounds would
    /// keep the app busy for hours. Libraries were made with `defaultIterations`.
    public static let maximumIterations: UInt32 = 10_000_000

    public let master: SymmetricKey
    public var captionKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: Data(count: 32),
                               info: Data("CloudGallery caption v1".utf8), outputByteCount: 32)
    }

    public init(master: SymmetricKey) { self.master = master }

    public static func derive(passphrase: String, salt: Data, iterations: UInt32 = defaultIterations) throws -> E2EKeys {
        E2EKeys(master: SymmetricKey(data: try KeyDerivation.pbkdf2(passphrase: passphrase, salt: salt, iterations: iterations)))
    }

    /// First 16 bytes of HMAC-SHA256(master, "CloudGallery key check v1").
    public var keyCheck: Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("CloudGallery key check v1".utf8), using: master).prefix(16))
    }

    public var masterData: Data { master.withUnsafeBytes { Data($0) } }

    /// Encodes the 32-byte master key for "Link another device" when this device unlocked via passphrase and doesn't
    /// hold the 52-character recovery key. Requires `shortId` so the scanner binds it to the right library.
    public func pairingQRPayload(shortId: String) -> String? {
        guard let encoded = RecoveryKey(bytes: masterData)?.text,
              let cleanId = RecoveryKey.cleanShortId(shortId) else { return nil }
        return "\(RecoveryKey.masterKeyQRPrefixV1)\(encoded)?id=\(cleanId)"
    }

    static func sealCaption(_ json: Data, key: SymmetricKey, nonce: AES.GCM.Nonce = AES.GCM.Nonce(), aad: String = "CG1E") throws -> Data {
        let box = try AES.GCM.seal(json, using: key, nonce: nonce, authenticating: Data(aad.utf8))
        guard let combined = box.combined else { throw CryptoError.badFormat }
        return combined
    }

    static func openCaption(_ blob: Data, key: SymmetricKey, aad: String = "CG1E") throws -> Data {
        let box = try AES.GCM.SealedBox(combined: blob)
        return try AES.GCM.open(box, using: key, authenticating: Data(aad.utf8))
    }

    /// Deterministic-nonce variant, only for generating test vectors.
    public static func sealCaptionForTesting(_ json: Data, key: SymmetricKey, nonce: Data) throws -> Data {
        try sealCaption(json, key: key, nonce: try AES.GCM.Nonce(data: nonce))
    }
}

/// What reading a pinned message or a channel description found.
public enum HeaderParseResult: Equatable, Sendable {
    /// No header line at all: not a Lelvo library (yet).
    case missing
    case found(LibraryHeader)
    /// Set up by a newer Lelvo: don't read, write or "repair" the channel; ask the user to update.
    case newer(Int)
    /// A header line is present but can't be read (cut short, cost below minimum, unknown flag).
    /// Never treat it as a channel without a header and write a plain header over it.
    case damaged
}

/// The library header (docs/CLOUD_FORMAT.md §1, §6.1).
///
/// Format 1 derives the master key straight from the passphrase (PBKDF2), so the passphrase can never change. Format 2
/// keeps a master key that is only stored locked: once with a key from the passphrase (Argon2id) and once with a
/// recovery key. Changing the passphrase rewrites the small locked copy; files and captions never change. A format 1
/// library is upgraded by locking the master key it already has.
public struct LibraryHeader: Equatable, Sendable {
    public static let messagePrefix = "#cloudgallery-library "
    /// The newest header format this version reads.
    public static let supportedVersion = 2

    public var version: Int
    public var encrypted: Bool
    /// Format 1: PBKDF2 iterations and the key check.
    public var iterations: UInt32
    public var keyCheck: Data
    /// Format 1: PBKDF2 salt. Format 2: Argon2id salt.
    public var salt: Data
    /// Format 2: Argon2id cost.
    public var argon: Argon2id.Parameters?
    /// Format 2: the master key locked with the passphrase key, and with the recovery key (AES-GCM, nonce ‖ ct ‖ tag).
    public var lockedByPassphrase: Data?
    public var lockedByRecoveryKey: Data?
    /// The channel was set up by a newer Lelvo: don't read, write or "repair" it.
    public var isNewerVersion = false

    public static let plain = LibraryHeader(encrypted: false, iterations: 0, salt: Data(), keyCheck: Data())

    /// A format 1 header.
    public init(encrypted: Bool, iterations: UInt32, salt: Data, keyCheck: Data) {
        self.version = 1
        self.encrypted = encrypted
        self.iterations = iterations
        self.salt = salt
        self.keyCheck = keyCheck
    }

    init(argon: Argon2id.Parameters, salt: Data, lockedByPassphrase: Data, lockedByRecoveryKey: Data) {
        self.version = 2
        self.encrypted = true
        self.iterations = 0
        self.keyCheck = Data()
        self.salt = salt
        self.argon = argon
        self.lockedByPassphrase = lockedByPassphrase
        self.lockedByRecoveryKey = lockedByRecoveryKey
    }

    public static func newer(version: Int) -> LibraryHeader {
        var h = LibraryHeader.plain
        h.version = version
        h.isNewerVersion = true
        return h
    }

    public var line: String {
        guard encrypted else { return "cg:1" }
        guard version == 2, let argon, let lockedByPassphrase, let lockedByRecoveryKey else {
            return "cg:1;e2e:1;it:\(iterations);s:\(salt.base64EncodedString());kc:\(keyCheck.base64EncodedString())"
        }
        return "cg:2;e2e:1;a2:\(argon.iterations),\(argon.memoryKiB),\(argon.parallelism);s:\(salt.base64EncodedString())"
            + ";wk:\(lockedByPassphrase.base64EncodedString());rk:\(lockedByRecoveryKey.base64EncodedString())"
    }

    /// The pinned header message. A format 2 header also carries a format 1 line with random values: versions before
    /// format 2 read that one, ask for the passphrase and always find it wrong, instead of taking the channel for one
    /// without a header and adding a plain header (and unencrypted uploads) to an encrypted library.
    public var messageText: String {
        guard version == 2 else { return Self.messagePrefix + line }
        let decoy = LibraryHeader(encrypted: true, iterations: E2EKeys.defaultIterations,
                                  salt: KeyDerivation.randomSalt(), keyCheck: KeyDerivation.randomSalt())
        return Self.messagePrefix + line + "\n" + Self.messagePrefix + decoy.line
    }

    /// Parses a header from a pinned message text or a channel description, distinguishing a missing header from a
    /// damaged one (matching Android's `LibraryHeader.parse`). Of several header lines the newest readable one wins;
    /// any line from a newer format returns `.newer`.
    public static func parseResult(_ text: String) -> HeaderParseResult {
        let tag = messagePrefix.trimmingCharacters(in: .whitespaces)
        var best: LibraryHeader?
        // The highest format among header lines that couldn't be read; 0 when there is none.
        var damaged = 0
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            let tagged = line.hasPrefix(tag)
            if tagged { line = String(line.dropFirst(tag.count)).trimmingCharacters(in: .whitespaces) }
            guard line.hasPrefix("cg:") else { continue }
            var fields: [String: String] = [:]
            for pair in line.split(separator: ";") {
                let kv = pair.split(separator: ":", maxSplits: 1).map(String.init)
                if kv.count == 2, !kv[0].isEmpty, !kv[1].isEmpty { fields[kv[0]] = kv[1] }
            }
            guard let rawVersion = fields["cg"] else {
                if tagged { damaged = max(damaged, 1) }
                continue
            }
            let number: UInt64?
            if rawVersion.count <= 18 {
                number = parseUnsigned(rawVersion)
            } else if !rawVersion.isEmpty, rawVersion.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
                number = UInt64(Int.max)
            } else {
                number = nil
            }
            guard let number else {
                // "cg:" starting a line of an ordinary channel's description is just text. Under the tag it was
                // meant as a header.
                if tagged { damaged = max(damaged, 1) }
                continue
            }
            if number > UInt64(supportedVersion) {
                return .newer(Int(min(number, UInt64(Int.max))))
            }
            let header: LibraryHeader?
            switch number {
            case 1: header = parseVersion1(fields)
            case 2: header = parseVersion2(fields)
            default: header = nil
            }
            if let header {
                if (best?.version ?? 0) < header.version { best = header }
            } else {
                damaged = max(damaged, max(Int(number), 1))
            }
        }
        guard let best else { return damaged > 0 ? .damaged : .missing }
        // A damaged format 2 line next to its format 1 decoy must not turn into "wrong passphrase" for ever, and a
        // damaged encrypted line next to a plain one must not turn into a plain library.
        if damaged > best.version || (damaged == best.version && !best.encrypted) { return .damaged }
        return .found(best)
    }

    /// Parses a header from a pinned message text or a channel description. Of several header lines the newest
    /// supported one wins; any line from a newer format makes the header `isNewerVersion`.
    public static func parse(_ text: String) -> LibraryHeader? {
        switch parseResult(text) {
        case .found(let header): return header
        case .newer(let version): return .newer(version: version)
        case .missing, .damaged: return nil
        }
    }

    private static func parseUnsigned(_ text: String) -> UInt64? {
        guard !text.isEmpty, text.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return UInt64(text)
    }

    private static func parseVersion1(_ fields: [String: String]) -> LibraryHeader? {
        guard let e2e = fields["e2e"] else { return .plain }
        guard e2e == "1" else { return nil }
        guard let itRaw = fields["it"].flatMap(parseUnsigned),
              itRaw >= UInt64(E2EKeys.minimumIterations), itRaw <= UInt64(UInt32.max),
              let salt = fields["s"].flatMap({ Data(base64Encoded: $0) }), salt.count == 16,
              let kc = fields["kc"].flatMap({ Data(base64Encoded: $0) }), kc.count == 16 else { return nil }
        return LibraryHeader(encrypted: true, iterations: UInt32(itRaw), salt: salt, keyCheck: kc)
    }

    private static func parseVersion2(_ fields: [String: String]) -> LibraryHeader? {
        guard fields["e2e"] == "1", let a2 = fields["a2"] else { return nil }
        let parts = a2.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return nil }
        let cost = parts.compactMap { parseUnsigned($0).flatMap { $0 <= UInt64(UInt32.max) ? UInt32($0) : nil } }
        guard cost.count == 3, cost[0] >= 1, cost[1] >= Argon2id.Parameters.minimumMemoryKiB, (1...16).contains(cost[2]),
              let salt = fields["s"].flatMap({ Data(base64Encoded: $0) }), salt.count == 16,
              let wk = fields["wk"].flatMap({ Data(base64Encoded: $0) }), wk.count == MasterKeyLock.sealedLength,
              let rk = fields["rk"].flatMap({ Data(base64Encoded: $0) }), rk.count == MasterKeyLock.sealedLength else { return nil }
        return LibraryHeader(argon: .init(iterations: cost[0], memoryKiB: cost[1], parallelism: cost[2]),
                             salt: salt, lockedByPassphrase: wk, lockedByRecoveryKey: rk)
    }

    /// A format 1 header for new libraries in tests and test vectors only; new libraries use `newLibrary`.
    public static func newEncrypted(passphrase: String, iterations: UInt32 = E2EKeys.defaultIterations) throws -> (LibraryHeader, E2EKeys) {
        let salt = KeyDerivation.randomSalt()
        let keys = try E2EKeys.derive(passphrase: passphrase, salt: salt, iterations: iterations)
        return (LibraryHeader(encrypted: true, iterations: iterations, salt: salt, keyCheck: keys.keyCheck), keys)
    }

    /// A new encrypted library: a random master key, locked with the passphrase and a new recovery key.
    public static func newLibrary(passphrase: String, argon: Argon2id.Parameters = .standard) throws -> (LibraryHeader, E2EKeys, RecoveryKey) {
        let keys = E2EKeys(master: SymmetricKey(size: .bits256))
        let (header, recovery) = try locking(keys, passphrase: passphrase, argon: argon)
        return (header, keys, recovery)
    }

    /// Format 2 for the master key a library already has (upgrading format 1, or a new recovery key): the files and
    /// captions stay as they are.
    public static func locking(_ keys: E2EKeys, passphrase: String, recoveryKey: RecoveryKey = .random(),
                               argon: Argon2id.Parameters = .standard) throws -> (LibraryHeader, RecoveryKey) {
        let salt = KeyDerivation.randomSalt()
        let passphraseKey = SymmetricKey(data: try Argon2id.derive(passphrase: Passphrase.normalized(passphrase), salt: salt, parameters: argon))
        let header = LibraryHeader(argon: argon, salt: salt,
                                   lockedByPassphrase: try MasterKeyLock.seal(keys.master, with: passphraseKey, purpose: .passphrase),
                                   lockedByRecoveryKey: try MasterKeyLock.seal(keys.master, with: recoveryKey.lockKey, purpose: .recovery))
        return (header, recoveryKey)
    }

    /// The same library with a new passphrase; the recovery key keeps working.
    public func changingPassphrase(_ keys: E2EKeys, to passphrase: String) throws -> LibraryHeader {
        guard version == 2, let argon, let lockedByRecoveryKey else { throw CryptoError.badFormat }
        let salt = KeyDerivation.randomSalt()
        let passphraseKey = SymmetricKey(data: try Argon2id.derive(passphrase: Passphrase.normalized(passphrase), salt: salt, parameters: argon))
        return LibraryHeader(argon: argon, salt: salt,
                             lockedByPassphrase: try MasterKeyLock.seal(keys.master, with: passphraseKey, purpose: .passphrase),
                             lockedByRecoveryKey: lockedByRecoveryKey)
    }

    /// The same library with a new recovery key (the old one stops working); the passphrase keeps working.
    public func replacingRecoveryKey(_ keys: E2EKeys) throws -> (LibraryHeader, RecoveryKey) {
        guard version == 2, let argon, let lockedByPassphrase else { throw CryptoError.badFormat }
        let recovery = RecoveryKey.random()
        let header = LibraryHeader(argon: argon, salt: salt, lockedByPassphrase: lockedByPassphrase,
                                   lockedByRecoveryKey: try MasterKeyLock.seal(keys.master, with: recovery.lockKey, purpose: .recovery))
        return (header, recovery)
    }

    /// The keys for this passphrase, or nil when it's wrong. Throws `derivationFailed` when the header asks for a cost
    /// beyond what Lelvo computes; the header still counts as encrypted, so nothing treats the channel as unencrypted.
    /// Tries the passphrase exactly as typed (how every library before 2026-11 was set), then its normalized form.
    public func unlock(passphrase: String) throws -> E2EKeys? {
        for candidate in Passphrase.candidates(passphrase) {
            if let keys = try unlock(exactly: candidate) { return keys }
        }
        return nil
    }

    private func unlock(exactly passphrase: String) throws -> E2EKeys? {
        if version == 2 {
            guard let argon, let lockedByPassphrase else { return nil }
            guard argon.isWithinLimits else { throw CryptoError.derivationFailed }
            let key = SymmetricKey(data: try Argon2id.derive(passphrase: passphrase, salt: salt, parameters: argon))
            return MasterKeyLock.open(lockedByPassphrase, with: key, purpose: .passphrase).map(E2EKeys.init(master:))
        }
        guard iterations <= E2EKeys.maximumIterations else { throw CryptoError.derivationFailed }
        let keys = try E2EKeys.derive(passphrase: passphrase, salt: salt, iterations: iterations)
        return Self.constantTimeEquals(keys.keyCheck, keyCheck) ? keys : nil
    }

    private static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    /// The keys for this recovery key, or nil when it doesn't belong to this library (format 2 only).
    public func unlock(recoveryKey: RecoveryKey) -> E2EKeys? {
        guard version == 2, let lockedByRecoveryKey else { return nil }
        return MasterKeyLock.open(lockedByRecoveryKey, with: recoveryKey.lockKey, purpose: .recovery).map(E2EKeys.init(master:))
    }

    /// Verifies a 32-byte master key from a device-pairing QR (`lelvo-mk:1:`). Format 1 verifies `keyCheck`; format 2
    /// accepts a valid 32-byte key (bound to the library by the required `shortId` in the QR).
    public func unlock(masterKey: Data) -> E2EKeys? {
        guard encrypted, masterKey.count == 32 else { return nil }
        let keys = E2EKeys(master: SymmetricKey(data: masterKey))
        if version == 1 {
            return Self.constantTimeEquals(keys.keyCheck, keyCheck) ? keys : nil
        }
        return keys
    }
}

/// The master key, locked with AES-256-GCM. The purpose is authenticated, so a passphrase-locked copy can't be passed
/// off as the recovery copy or the other way round.
enum MasterKeyLock {
    enum Purpose: String { case passphrase, recovery }
    /// nonce (12) ‖ ciphertext (32) ‖ tag (16).
    static let sealedLength = 60

    // "Memvo" is the app's old name. These bytes are part of the key format: changing them locks out every
    // existing encrypted library.
    static func aad(_ purpose: Purpose) -> Data { Data("Memvo master key v2 \(purpose.rawValue)".utf8) }

    static func seal(_ master: SymmetricKey, with key: SymmetricKey, purpose: Purpose, nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> Data {
        let plain = master.withUnsafeBytes { Data($0) }
        guard let combined = try AES.GCM.seal(plain, using: key, nonce: nonce, authenticating: aad(purpose)).combined else {
            throw CryptoError.badFormat
        }
        return combined
    }

    static func open(_ sealed: Data, with key: SymmetricKey, purpose: Purpose) -> SymmetricKey? {
        guard let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key, authenticating: aad(purpose)), plain.count == 32 else { return nil }
        return SymmetricKey(data: plain)
    }
}

/// What a passphrase becomes before it locks a library. An iPhone's Smart Punctuation turns ' into ’ and -- into —
/// in a visible text field (the passphrase field's "Show"), while a hidden field and a Mac keep what was typed. The
/// same passphrase typed on two devices, or with Show on and off, then gave different keys and the library wouldn't
/// open. Typographic quotes, dashes and ellipses go back to the keys that make them. Nothing else changes, so a
/// passphrase without them is byte for byte what older versions of Lelvo use.
public enum Passphrase {
    public static func normalized(_ typed: String) -> String {
        var out = ""
        for c in typed {
            switch c {
            case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}": out.append("'")
            case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}": out.append("\"")
            case "\u{2014}": out += "--"
            case "\u{2026}": out += "..."
            case "\u{00A0}": out.append(" ")
            default: out.append(c)
            }
        }
        return out
    }

    /// What to try when unlocking: as typed first (how every library was locked before this), then normalized, then
    /// without a stray space at either end (pasted from a note, or added by a keyboard).
    public static func candidates(_ typed: String) -> [String] {
        var out: [String] = []
        for c in [typed, normalized(typed), normalized(typed).trimmingCharacters(in: .whitespacesAndNewlines)]
        where !c.isEmpty && !out.contains(c) { out.append(c) }
        return out
    }
}

/// A recovery key: 32 random bytes the user writes down, shown as 13 groups of 4 letters and digits
/// (RFC 4648 base32 without padding). It opens the library when the passphrase is forgotten.
public struct RecoveryKey: Equatable, Sendable {
    public let bytes: Data
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public init?(bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }

    public static func random() -> RecoveryKey { RecoveryKey(bytes: KeyDerivation.randomSalt(count: 32))! }

    /// The key that locks the master key's recovery copy. The "Memvo" label is the old app name and part of the format.
    var lockKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes), salt: Data(count: 32),
                               info: Data("Memvo recovery key v2".utf8), outputByteCount: 32)
    }

    /// "ABCD-EFGH-…", 13 groups.
    public var text: String {
        var bits = 0, value = 0, out: [Character] = []
        for byte in bytes {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(Self.alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(Self.alphabet[(value << (5 - bits)) & 31]) }
        return stride(from: 0, to: out.count, by: 4).map { String(out[$0..<min($0 + 4, out.count)]) }.joined(separator: "-")
    }

    /// The 13 four-character groups in order.
    public var groups: [String] { text.split(separator: "-").map(String.init) }

    /// First and last groups (0-based): quick to verify when a user skips cloud key backup.
    public static let confirmationIndices: [Int] = [0, 12]

    /// True when `input` matches the 4-character group at `index`, using the same case and typo rules as `init(text:)`.
    public func matchesGroup(_ input: String, at index: Int) -> Bool {
        let all = groups
        guard all.indices.contains(index) else { return false }
        let cleaned = Self.cleanCharacters(input)
        return cleaned.count == 4 && String(cleaned) == all[index]
    }

    private static func cleanCharacters(_ text: String) -> [Character] {
        text.uppercased().compactMap { c -> Character? in
            if c.isWhitespace || c.isNewline { return nil }
            switch c {
            case "0": return "O"
            case "1": return "I"
            case "8": return "B"
            case "-", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}": return nil
            default: return c
            }
        }
    }

    /// Reads a typed or pasted key: case, spaces, line breaks and dashes (including typographic dashes from Notes/PDF)
    /// don't matter, and the digits 0, 1 and 8 count as the letters O, I and B they're easily mistaken for.
    public init?(text: String) {
        let cleaned = Self.cleanCharacters(text)
        guard cleaned.count == 52 else { return nil }
        var bits = 0, value = 0, bytes: [UInt8] = []
        for c in cleaned {
            guard let index = Self.alphabet.firstIndex(of: c) else { return nil }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        self.init(bytes: Data(bytes.prefix(32)))
    }

    /// Parsed pairing/recovery QR payload. Carries no personal data — only the key (either a 52-char recovery key or a
    /// 32-byte master key from an already-unlocked device) and an optional 4-char library tag so the scanner can match
    /// or warn when a user scans the QR code for a different library.
    public struct QRPayload: Equatable, Sendable {
        public enum Secret: Equatable, Sendable {
            case recoveryKey(RecoveryKey)
            case masterKey(Data)
        }

        public let secret: Secret
        public let shortId: String?

        public var recoveryKey: RecoveryKey? {
            if case .recoveryKey(let key) = secret { return key }
            return nil
        }

        public var masterKeyData: Data? {
            if case .masterKey(let data) = secret { return data }
            return nil
        }

        /// String accepted by `LibraryService.unlock(secret:)` and `verify(...)` for both recovery-key and master-key QRs.
        public var unlockSecret: String {
            switch secret {
            case .recoveryKey(let key): return key.text
            case .masterKey(let data):
                return E2EKeys(master: SymmetricKey(data: data)).pairingQRPayload(shortId: shortId ?? "") ?? ""
            }
        }

        public init(key: RecoveryKey, shortId: String? = nil) {
            self.secret = .recoveryKey(key)
            self.shortId = shortId
        }

        public init(masterKey: Data, shortId: String?) {
            self.secret = .masterKey(masterKey)
            self.shortId = shortId
        }

        /// True unless both sides know their library tag and they disagree.
        public func matchesLibrary(shortId expected: String?) -> Bool {
            guard let mine = shortId, !mine.isEmpty, let expected, !expected.isEmpty else { return true }
            return mine.lowercased() == expected.lowercased()
        }
    }

    private static let qrScheme = "lelvo-rk:"
    private static let qrPrefixV1 = "lelvo-rk:1:"
    private static let masterKeyQRScheme = "lelvo-mk:"
    static let masterKeyQRPrefixV1 = "lelvo-mk:1:"

    /// Encodes the recovery key for QR codes printed on the recovery sheet or shown in "Link another device".
    public func qrPayload(shortId: String? = nil) -> String {
        let base = Self.qrPrefixV1 + text
        guard let cleanId = Self.cleanShortId(shortId) else { return base }
        return "\(base)?id=\(cleanId)"
    }

    /// Reads `lelvo-rk:1:<key>[?id=<shortId>]`, `lelvo-mk:1:<key>?id=<shortId>`, or a bare 52-character recovery key.
    public static func parseQR(_ raw: String) -> QRPayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix(qrScheme) {
            guard lower.hasPrefix(qrPrefixV1) else { return nil }
            let (key, shortId) = parsePrefixedBody(String(trimmed.dropFirst(qrPrefixV1.count)))
            guard let key else { return nil }
            return QRPayload(key: key, shortId: shortId)
        }
        if lower.hasPrefix(masterKeyQRScheme) {
            guard lower.hasPrefix(masterKeyQRPrefixV1) else { return nil }
            let (key, shortId) = parsePrefixedBody(String(trimmed.dropFirst(masterKeyQRPrefixV1.count)))
            // Master-key pairing QRs must carry a library shortId so they can never be applied to the wrong library.
            guard let key, let shortId, !shortId.isEmpty else { return nil }
            return QRPayload(masterKey: key.bytes, shortId: shortId)
        }
        guard let key = RecoveryKey(text: trimmed) else { return nil }
        return QRPayload(key: key, shortId: nil)
    }

    private static func parsePrefixedBody(_ body: String) -> (RecoveryKey?, String?) {
        let parts = body.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let key = RecoveryKey(text: String(parts[0])) else { return (nil, nil) }
        var shortId: String?
        if parts.count == 2 {
            for item in parts[1].split(separator: "&") {
                let kv = item.split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0].lowercased() == "id" {
                    shortId = cleanShortId(String(kv[1]))
                }
            }
        }
        return (key, shortId)
    }

    static func cleanShortId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.lowercased().filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
        guard !cleaned.isEmpty, cleaned.count <= 16 else { return nil }
        return cleaned
    }
}
