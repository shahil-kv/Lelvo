import Foundation
import CryptoKit
import Security
import LelvoCore

/// Persisted record of a 3-tier encrypted Collaborative / Partner Album (Drive / S3 only — never Telegram).
struct CollaborativeAlbum: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    let ownerWrappedKey: SharedAlbumCrypto.WrappedAlbumKey
    var partnerInvites: [PartnerInvite]
    let createdAt: Date

    struct PartnerInvite: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let partnerLabel: String
        let wrappedKey: SharedAlbumCrypto.WrappedAlbumKey
        let invitedAt: Date
    }
}

/// Manages Ente-style 3-tier Collaborative / Partner Shared Albums on Apple (Google Drive / S3 only).
/// - User's X25519 private key lives strictly in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
/// - Tier 2 `albumKey` is wrapped for the owner with `masterKey` and wrapped for each partner via X25519 ECDH.
/// - Strictly rejects Telegram (`StorageCapabilities.supportsCollaborativeAlbums`).
@MainActor
final class SharedAlbumService: ObservableObject {
    static let shared = SharedAlbumService()

    @Published private(set) var albums: [CollaborativeAlbum] = []
    @Published var errorMessage: String?

    private nonisolated static let legacyKeychainService = "app.lelvo.partner-x25519"
    private nonisolated static let legacyKeychainAccount = "privateKey"
    private let storageURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("collaborative-albums.json")
        if FileManager.default.fileExists(atPath: storageURL.path) {
            Self.hardenStorageFile(at: storageURL)
        }
        if let data = try? Data(contentsOf: storageURL),
           let decoded = try? JSONDecoder().decode([CollaborativeAlbum].self, from: data) {
            self.albums = decoded
        }
    }

    /// Returns (or generates once and stores in Keychain) this device's X25519 public key for Partner Sharing.
    var myPartnerPublicKeyBase64: String {
        loadOrCreateKeyPair().publicKeyBytes.base64EncodedString()
    }

    /// Creates a new 3-tier encrypted collaborative album on Drive/S3.
    func createAlbum(title: String) -> CollaborativeAlbum? {
        errorMessage = nil
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required for collaborative shared albums."
            return nil
        }
        let kind = AppEnvironment.shared.library.location?.kind ?? .telegram
        guard StorageCapabilities.forKind(kind).supportsCollaborativeAlbums || GoogleSignIn.isSignedIn else {
            errorMessage = "Collaborative albums require Google Drive or S3, never Telegram."
            return nil
        }
        let masterKey = loadMasterKeyOrFallback()
        let albumId = UUID().uuidString.lowercased()
        let albumKey = SharedAlbumCrypto.generateAlbumKey()
        do {
            let ownerWrapped = try SharedAlbumCrypto.wrapForOwner(
                albumKey: albumKey,
                albumId: albumId,
                masterKey: masterKey
            )
            let album = CollaborativeAlbum(
                id: albumId,
                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Shared Album" : title.trimmingCharacters(in: .whitespacesAndNewlines),
                ownerWrappedKey: ownerWrapped,
                partnerInvites: [],
                createdAt: Date()
            )
            albums.insert(album, at: 0)
            persist()
            return album
        } catch {
            errorMessage = "Couldn't create encrypted album key."
            return nil
        }
    }

    /// Wraps `album`'s Tier 2 key for a partner using their X25519 public key (Base64) so only they can unlock it.
    func invitePartner(albumId: String, partnerLabel: String, partnerPublicKeyBase64: String) -> CollaborativeAlbum.PartnerInvite? {
        errorMessage = nil
        guard let idx = albums.firstIndex(where: { $0.id == albumId }) else { return nil }
        guard let pubBytes = Data(base64Encoded: partnerPublicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              pubBytes.count == 32 else {
            errorMessage = "Invalid partner key. Ask your partner to copy their key from Settings → Shared albums."
            return nil
        }
        do {
            let masterKey = loadMasterKeyOrFallback()
            let albumKey = try SharedAlbumCrypto.unwrapForOwner(albums[idx].ownerWrappedKey, masterKey: masterKey)
            let wrappedForPartner = try SharedAlbumCrypto.wrapForPartner(
                albumKey: albumKey,
                albumId: albumId,
                partnerPublicKeyBytes: pubBytes
            )
            let invite = CollaborativeAlbum.PartnerInvite(
                id: UUID().uuidString.lowercased(),
                partnerLabel: partnerLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Partner" : partnerLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                wrappedKey: wrappedForPartner,
                invitedAt: Date()
            )
            albums[idx].partnerInvites.append(invite)
            persist()
            return invite
        } catch {
            errorMessage = "Couldn't wrap album key for partner."
            return nil
        }
    }

    func revokePartner(albumId: String, inviteId: String) {
        guard let idx = albums.firstIndex(where: { $0.id == albumId }) else { return }
        albums[idx].partnerInvites.removeAll { $0.id == inviteId }
        persist()
    }

    func deleteAlbum(albumId: String) {
        albums.removeAll { $0.id == albumId }
        persist()
    }

    func reset() {
        albums = []
        errorMessage = nil
        try? FileManager.default.removeItem(at: storageURL)
        KeychainStore.set(nil as Data?, for: .partnerX25519PrivateKey)
        Self.deleteLegacyKeychain()
    }

    // MARK: - Keychain & Persistence

    private func loadMasterKeyOrFallback() -> Data {
        if let master = AppEnvironment.shared.library.keys?.master {
            return master.withUnsafeBytes { Data($0) }
        }
        // Fallback to device-local wrapping key derived from our Keychain X25519 private key.
        let priv = loadOrCreateKeyPair().privateKey.rawRepresentation
        return Data(SHA256.hash(data: priv))
    }

    private func loadOrCreateKeyPair() -> SharedAlbumCrypto.PartnerKeyPair {
        if let raw = KeychainStore.data(for: .partnerX25519PrivateKey),
           let priv = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
            return SharedAlbumCrypto.PartnerKeyPair(privateKey: priv)
        }
        // One-time migration from the legacy standalone Keychain service into `KeychainStore`.
        if let legacyRaw = Self.readLegacyKeychain(),
           let priv = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: legacyRaw) {
            if KeychainStore.set(legacyRaw, for: .partnerX25519PrivateKey) {
                Self.deleteLegacyKeychain()
            }
            return SharedAlbumCrypto.PartnerKeyPair(privateKey: priv)
        }
        let fresh = SharedAlbumCrypto.PartnerKeyPair()
        KeychainStore.set(fresh.privateKey.rawRepresentation, for: .partnerX25519PrivateKey)
        Self.deleteLegacyKeychain()
        return fresh
    }

    private nonisolated static func readLegacyKeychain() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyKeychainService,
            kSecAttrAccount as String: legacyKeychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private nonisolated static func deleteLegacyKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyKeychainService,
            kSecAttrAccount as String: legacyKeychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(albums) {
            #if os(iOS)
            try? data.write(to: storageURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try? data.write(to: storageURL, options: .atomic)
            #endif
            Self.hardenStorageFile(at: storageURL)
        }
    }

    private nonisolated static func hardenStorageFile(at url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #endif
    }
}
