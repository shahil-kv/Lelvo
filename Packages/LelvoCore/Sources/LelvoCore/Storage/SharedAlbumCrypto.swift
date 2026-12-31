import Foundation
import CryptoKit

/// Provider-aware capability flags so UI only surfaces features supported by the user's active cloud.
/// Follows `AGENTS.md` Rule 8 (Store-safe: never show dead or broken buttons) and Telegram API terms.
public struct StorageCapabilities: Equatable, Sendable {
    public let kind: StorageKind
    /// Zero-knowledge public share links (`lelvo.app/s/<id>#<key>`). Strictly Drive/S3 — never Telegram.
    public let supportsPublicShareLinks: Bool
    /// 3-tier encrypted Collaborative / Partner Albums. Strictly Drive/S3 — never Telegram.
    public let supportsCollaborativeAlbums: Bool
    /// iOS out-of-process `nsurlsessiond` background uploads (HTTP/HTTPS clouds only; TDLib uses MTProto).
    public let supportsSystemBackgroundUploads: Bool
    /// Multi-copy destination eligible (Telegram <-> Drive/S3).
    public let supportsMultiCopy: Bool

    public static func forKind(_ kind: StorageKind) -> StorageCapabilities {
        switch kind {
        case .telegram:
            return StorageCapabilities(
                kind: .telegram,
                supportsPublicShareLinks: false,
                supportsCollaborativeAlbums: false,
                supportsSystemBackgroundUploads: false,
                supportsMultiCopy: true
            )
        case .drive, .lelvoCloud:
            return StorageCapabilities(
                kind: kind,
                supportsPublicShareLinks: true,
                supportsCollaborativeAlbums: true,
                supportsSystemBackgroundUploads: true,
                supportsMultiCopy: true
            )
        case .dropbox, .onedrive, .s3, .webdav:
            return StorageCapabilities(
                kind: kind,
                supportsPublicShareLinks: kind == .s3,
                supportsCollaborativeAlbums: false,
                supportsSystemBackgroundUploads: true,
                supportsMultiCopy: true
            )
        }
    }
}

/// Ente-style 3-tier key hierarchy for Collaborative & Partner Shared Albums (Drive / S3 only — never Telegram).
///
/// Key hierarchy:
/// - **Tier 1 (`masterKey`):** User's existing 256-bit library master key (never leaves device or shared).
/// - **Tier 2 (`albumKey`):** Random 256-bit key per shared album:
///   - Wrapped for the owner using `masterKey` (`AES-256-GCM`, AAD `"lelvo-album-key-v1:<albumId>"`).
///   - Shared with a partner using **X25519 ECDH + HKDF-SHA256 + AES-256-GCM** (no server ever sees `albumKey`),
///     or via a zero-knowledge `#fragment` link.
/// - **Tier 3 (`itemKey`):** Per-photo key derived via `HKDF-SHA256(ikm: albumKey, salt: itemSalt, info: "lelvo-shared-item-v1:<itemId>")`.
///
/// Benefits:
/// - Compromising or revoking one shared album never exposes the owner's `masterKey` or other albums.
/// - Adding/removing partners or rotating access only re-wraps the tiny 32-byte `albumKey`, without re-encrypting photos.
public enum SharedAlbumCrypto {
    public enum AlbumCryptoError: Error, Equatable {
        case unsupportedProvider
        case invalidKeyLength
        case decryptionFailed
    }

    public struct PartnerKeyPair: Sendable {
        public let privateKey: Curve25519.KeyAgreement.PrivateKey
        public var publicKeyBytes: Data { privateKey.publicKey.rawRepresentation }

        public init(privateKey: Curve25519.KeyAgreement.PrivateKey = Curve25519.KeyAgreement.PrivateKey()) {
            self.privateKey = privateKey
        }
    }

    public struct WrappedAlbumKey: Codable, Equatable, Sendable {
        public let albumId: String
        /// Base64 of `nonce(12) || ciphertext(32) || tag(16)`.
        public let sealedBoxBase64: String
        /// Optional ephemeral X25519 public key (Base64, 32 bytes) when wrapped for a partner.
        public let ephemeralPublicKeyBase64: String?

        public init(albumId: String, sealedBoxBase64: String, ephemeralPublicKeyBase64: String? = nil) {
            self.albumId = albumId
            self.sealedBoxBase64 = sealedBoxBase64
            self.ephemeralPublicKeyBase64 = ephemeralPublicKeyBase64
        }
    }

    /// Rejects Telegram immediately so collaborative albums can never violate Telegram API terms.
    public static func validateProvider(_ kind: StorageKind) throws {
        guard StorageCapabilities.forKind(kind).supportsCollaborativeAlbums else {
            throw AlbumCryptoError.unsupportedProvider
        }
    }

    /// Generates a fresh 256-bit (32-byte) random album key (Tier 2).
    public static func generateAlbumKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 { bytes[i] = UInt8.random(in: 0...255) }
        return Data(bytes)
    }

    /// Wraps `albumKey` with the owner's `masterKey` so the owner can store it in their own library.
    public static func wrapForOwner(albumKey: Data, albumId: String, masterKey: Data) throws -> WrappedAlbumKey {
        guard albumKey.count == 32, masterKey.count == 32 else { throw AlbumCryptoError.invalidKeyLength }
        let aad = Data("lelvo-album-key-v1:\(albumId)".utf8)
        let box = try AES.GCM.seal(albumKey, using: SymmetricKey(data: masterKey), authenticating: aad)
        guard let combined = box.combined else { throw AlbumCryptoError.decryptionFailed }
        return WrappedAlbumKey(albumId: albumId, sealedBoxBase64: combined.base64EncodedString())
    }

    /// Unwraps `wrapped` using the owner's `masterKey`.
    public static func unwrapForOwner(_ wrapped: WrappedAlbumKey, masterKey: Data) throws -> Data {
        guard masterKey.count == 32,
              let combined = Data(base64Encoded: wrapped.sealedBoxBase64) else {
            throw AlbumCryptoError.decryptionFailed
        }
        let aad = Data("lelvo-album-key-v1:\(wrapped.albumId)".utf8)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: SymmetricKey(data: masterKey), authenticating: aad)
        } catch {
            throw AlbumCryptoError.decryptionFailed
        }
    }

    /// Wraps `albumKey` for a partner using **X25519 ECDH + HKDF-SHA256 + AES-256-GCM** (Ente-style partner key exchange).
    /// Only the holder of `partnerPublicKeyBytes`'s matching private key can unwrap it.
    public static func wrapForPartner(
        albumKey: Data,
        albumId: String,
        partnerPublicKeyBytes: Data
    ) throws -> WrappedAlbumKey {
        guard albumKey.count == 32 else { throw AlbumCryptoError.invalidKeyLength }
        let recipientPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: partnerPublicKeyBytes)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: recipientPub)
        let kek = shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("lelvo-partner-salt-v1".utf8),
            sharedInfo: Data("lelvo-partner-wrap-v1:\(albumId)".utf8),
            outputByteCount: 32
        )
        let aad = Data("lelvo-partner-aad-v1:\(albumId)".utf8)
        let box = try AES.GCM.seal(albumKey, using: kek, authenticating: aad)
        guard let combined = box.combined else { throw AlbumCryptoError.decryptionFailed }
        return WrappedAlbumKey(
            albumId: albumId,
            sealedBoxBase64: combined.base64EncodedString(),
            ephemeralPublicKeyBase64: ephemeral.publicKey.rawRepresentation.base64EncodedString()
        )
    }

    /// Partner unwraps `wrapped` using their X25519 private key.
    public static func unwrapForPartner(
        _ wrapped: WrappedAlbumKey,
        partnerPrivateKey: Curve25519.KeyAgreement.PrivateKey
    ) throws -> Data {
        guard let combined = Data(base64Encoded: wrapped.sealedBoxBase64),
              let ephB64 = wrapped.ephemeralPublicKeyBase64,
              let ephBytes = Data(base64Encoded: ephB64) else {
            throw AlbumCryptoError.decryptionFailed
        }
        do {
            let ephPub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephBytes)
            let shared = try partnerPrivateKey.sharedSecretFromKeyAgreement(with: ephPub)
            let kek = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self,
                salt: Data("lelvo-partner-salt-v1".utf8),
                sharedInfo: Data("lelvo-partner-wrap-v1:\(wrapped.albumId)".utf8),
                outputByteCount: 32
            )
            let aad = Data("lelvo-partner-aad-v1:\(wrapped.albumId)".utf8)
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: kek, authenticating: aad)
        } catch {
            throw AlbumCryptoError.decryptionFailed
        }
    }

    /// Tier 3: Derives a unique per-item 256-bit symmetric key from `albumKey` + `itemSalt` + `itemId`.
    public static func deriveItemKey(albumKey: Data, itemId: String, itemSalt: Data) throws -> Data {
        guard albumKey.count == 32, itemSalt.count >= 16 else { throw AlbumCryptoError.invalidKeyLength }
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: albumKey),
            salt: itemSalt,
            info: Data("lelvo-shared-item-v1:\(itemId)".utf8),
            outputByteCount: 32
        )
        return derived.withUnsafeBytes { Data($0) }
    }

    /// Encrypts a shared album photo/payload using its Tier 3 item key.
    public static func encryptItem(
        _ plaintext: Data,
        albumKey: Data,
        itemId: String,
        itemSalt: Data
    ) throws -> Data {
        let itemKey = try deriveItemKey(albumKey: albumKey, itemId: itemId, itemSalt: itemSalt)
        let aad = Data("lelvo-shared-item-v1:\(itemId)".utf8)
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: itemKey), authenticating: aad)
        guard let combined = box.combined else { throw AlbumCryptoError.decryptionFailed }
        return combined
    }

    /// Decrypts a shared album photo/payload using its Tier 3 item key.
    public static func decryptItem(
        _ ciphertext: Data,
        albumKey: Data,
        itemId: String,
        itemSalt: Data
    ) throws -> Data {
        let itemKey = try deriveItemKey(albumKey: albumKey, itemId: itemId, itemSalt: itemSalt)
        let aad = Data("lelvo-shared-item-v1:\(itemId)".utf8)
        do {
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            return try AES.GCM.open(box, using: SymmetricKey(data: itemKey), authenticating: aad)
        } catch {
            throw AlbumCryptoError.decryptionFailed
        }
    }
}
