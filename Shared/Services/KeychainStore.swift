import Foundation
import Security

/// Secrets live only in the Keychain, readable after first unlock so background uploads work,
/// and never synced to iCloud or other devices.
enum KeychainStore {
    enum Key: String, CaseIterable {
        case botToken, chatId, passphrase, fileKeySalt, fileMasterKey
        case tdApiId, tdApiHash, tdDatabaseKey, e2eMasterKey
        /// JSON blob of Locked folder membership per library (ids only — never file bytes).
        case lockedFolderIds
        /// Google Drive: the OAuth refresh token for `drive.file` (never logged, never synced).
        case googleRefreshToken
        /// Dropbox: the OAuth refresh token for the App Folder scope (never logged, never synced).
        case dropboxRefreshToken
        /// Microsoft OneDrive: the OAuth refresh token for `Files.ReadWrite.AppFolder` (never logged, never synced).
        case onedriveRefreshToken
        /// S3-compatible BYO cloud credentials (never logged, never synced).
        case s3AccessKeyId, s3SecretAccessKey
        /// Personal server / NAS WebDAV credentials (never logged, never synced).
        case webdavUsername, webdavPassword
        /// Partner / Collaborative albums X25519 private key (never logged, never synced).
        case partnerX25519PrivateKey
    }

    /// The Mac test app (`LelvoMacTestApp`) resets itself on every run. A Mac's keychain is shared between apps, so
    /// it needs entries of its own, or it would wipe the real app's sign-in.
    private static let service = Bundle.main.bundleIdentifier?.hasSuffix(".uitest") == true ? "app.lelvo.uitest" : "app.lelvo"

    private static func query(_ key: Key) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key.rawValue]
    }

    /// Stores `data`, or removes the item for nil. On a Mac, an item stored by another build of the app (each local
    /// build signs differently) can be read but not deleted; then it's overwritten instead, and a failure is logged
    /// (the key name and status only) rather than ignored.
    @discardableResult
    static func set(_ data: Data?, for key: Key) -> Bool {
        let deleted = SecItemDelete(query(key) as CFDictionary)
        guard let data else {
            if deleted == errSecSuccess || deleted == errSecItemNotFound {
                AppLog.invalidateSecretCache()
                return true
            }
            AppLog.shared.warn("Keychain: couldn't remove \(key.rawValue) (status \(deleted))")
            return false
        }
        var attrs = query(key)
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(attrs as CFDictionary, nil)
        if added == errSecDuplicateItem {
            let updated = SecItemUpdate(query(key) as CFDictionary,
                                        [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary)
            if updated == errSecSuccess {
                AppLog.invalidateSecretCache()
                return true
            }
            AppLog.shared.warn("Keychain: couldn't replace \(key.rawValue) (status \(updated))")
            return false
        }
        if added == errSecSuccess {
            AppLog.invalidateSecretCache()
            return true
        }
        AppLog.shared.warn("Keychain: couldn't store \(key.rawValue) (status \(added))")
        return false
    }

    enum Read {
        case found(Data)
        case missing
        /// The item may well exist; the Keychain didn't answer (locked data, a busy daemon). Never treat as missing.
        case failed(OSStatus)
    }

    static func read(_ key: Key) -> Read {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess: return (out as? Data).map(Read.found) ?? .missing
        case errSecItemNotFound: return .missing
        // Not logged here: AppLog reads the Keychain for every line it writes, so a warning would come back to this.
        default: return .failed(status)
        }
    }

    static func data(for key: Key) -> Data? {
        if case .found(let data) = read(key) { return data }
        return nil
    }

    @discardableResult
    static func set(_ string: String?, for key: Key) -> Bool {
        set(string.map { Data($0.utf8) }, for: key)
    }

    static func string(for key: Key) -> String? {
        data(for: key).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Removes every local item; returns the keys that couldn't be removed.
    /// Deliberately leaves opt-in iCloud Keychain recovery backups intact so signing out or reinstalling can still recover.
    @discardableResult
    static func wipe() -> [Key] {
        deleteAllLocalRecoveryKeys()
        return Key.allCases.filter { !set(nil as Data?, for: $0) }
    }

    // MARK: - Opt-in iCloud Keychain recovery key backup

    /// Separate service for opt-in iCloud Keychain recovery keys, keyed by `LibraryLocation.key`.
    private static var cloudRecoveryService: String { "\(service).recovery" }

    /// Shared iCloud Keychain access group between iOS (`app.lelvo.ios`) and provisioned macOS (`app.lelvo.mac`).
    private static let sharedCloudAccessGroup = "47PTVGK8BJ.app.lelvo.shared"

    /// True when this build is signed with the shared `47PTVGK8BJ.app.lelvo.shared` Keychain Access Group entitlement
    /// (all signed iOS builds and Developer ID provisioned macOS builds). Local ad-hoc Mac builds and forks return
    /// `errSecMissingEntitlement` and degrade cleanly without error.
    private static let hasSharedCloudAccessGroup: Bool = {
        var q = cloudRecoveryQuery(locationKey: "__probe_shared__", accessGroup: sharedCloudAccessGroup)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        return status == errSecSuccess || status == errSecItemNotFound
    }()

    /// iCloud Keychain sync (`kSecAttrSynchronizable`) works on signed iOS builds and on provisioned macOS builds
    /// (Developer ID with profile / Mac App Store) via the Data Protection Keychain. Local ad-hoc signed Mac builds
    /// return `errSecMissingEntitlement`, so macOS probes once and degrades cleanly without error.
    static let isCloudBackupAvailable: Bool = {
        #if os(iOS)
        return true
        #else
        if hasSharedCloudAccessGroup { return true }
        var q = cloudRecoveryQuery(locationKey: "__probe__", accessGroup: nil)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        return status == errSecSuccess || status == errSecItemNotFound
        #endif
    }()

    private static func cloudRecoveryQuery(locationKey: String, accessGroup: String?) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: cloudRecoveryService,
            kSecAttrAccount as String: locationKey,
            kSecAttrSynchronizable as String: kCFBooleanTrue as Any
        ]
        if let accessGroup {
            q[kSecAttrAccessGroup as String] = accessGroup
        }
        #if os(macOS)
        // Required on macOS so synchronizable items go to the Data Protection Keychain (iCloud Keychain), not login.keychain.
        q[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any
        #endif
        return q
    }

    /// Saves a library's recovery key text to iCloud Keychain (opt-in, end-to-end encrypted by Apple).
    @discardableResult
    static func saveCloudRecoveryKey(_ text: String, for locationKey: String) -> Bool {
        guard isCloudBackupAvailable, let data = text.data(using: .utf8) else { return false }
        let group = hasSharedCloudAccessGroup ? sharedCloudAccessGroup : nil
        let query = cloudRecoveryQuery(locationKey: locationKey, accessGroup: group)
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attrs as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if updated != errSecSuccess { AppLog.shared.warn("Keychain: couldn't update iCloud recovery key (status \(updated))") }
            return updated == errSecSuccess
        }
        if status != errSecSuccess { AppLog.shared.warn("Keychain: couldn't save iCloud recovery key (status \(status))") }
        return status == errSecSuccess
    }

    /// Reads an opt-in recovery key backed up to iCloud Keychain for `locationKey`, if present.
    /// Checks the shared iOS/macOS access group first; if found only in the legacy per-app group, silently migrates
    /// it into the shared group so the user's Mac and iPhone share it immediately.
    static func readCloudRecoveryKey(for locationKey: String) -> String? {
        guard isCloudBackupAvailable else { return nil }
        if hasSharedCloudAccessGroup, let shared = readCloudRecoveryKeyRaw(locationKey: locationKey, accessGroup: sharedCloudAccessGroup) {
            return shared
        }
        if let legacy = readCloudRecoveryKeyRaw(locationKey: locationKey, accessGroup: nil) {
            if hasSharedCloudAccessGroup {
                _ = saveCloudRecoveryKey(legacy, for: locationKey)
            }
            return legacy
        }
        return nil
    }

    private static func readCloudRecoveryKeyRaw(locationKey: String, accessGroup: String?) -> String? {
        var q = cloudRecoveryQuery(locationKey: locationKey, accessGroup: accessGroup)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func hasCloudRecoveryKey(for locationKey: String) -> Bool {
        guard isCloudBackupAvailable else { return false }
        if hasSharedCloudAccessGroup {
            var q = cloudRecoveryQuery(locationKey: locationKey, accessGroup: sharedCloudAccessGroup)
            q[kSecReturnAttributes as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            if SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess { return true }
        }
        var legacy = cloudRecoveryQuery(locationKey: locationKey, accessGroup: nil)
        legacy[kSecReturnAttributes as String] = true
        legacy[kSecMatchLimit as String] = kSecMatchLimitOne
        if SecItemCopyMatching(legacy as CFDictionary, nil) == errSecSuccess {
            // Silently migrate legacy per-app iCloud Keychain entry into the shared iOS/macOS group so Mac sees it
            // automatically with zero user interaction.
            if hasSharedCloudAccessGroup, let text = readCloudRecoveryKeyRaw(locationKey: locationKey, accessGroup: nil) {
                _ = saveCloudRecoveryKey(text, for: locationKey)
            }
            return true
        }
        return false
    }

    @discardableResult
    static func deleteCloudRecoveryKey(for locationKey: String) -> Bool {
        guard isCloudBackupAvailable else { return true }
        var ok = true
        if hasSharedCloudAccessGroup {
            let s = SecItemDelete(cloudRecoveryQuery(locationKey: locationKey, accessGroup: sharedCloudAccessGroup) as CFDictionary)
            ok = ok && (s == errSecSuccess || s == errSecItemNotFound)
        }
        let s = SecItemDelete(cloudRecoveryQuery(locationKey: locationKey, accessGroup: nil) as CFDictionary)
        return ok && (s == errSecSuccess || s == errSecItemNotFound)
    }

    // MARK: - Local device Keychain recovery key (works on all iOS and macOS builds, including DMG)

    /// Separate local-only service so macOS DMG builds and users with iCloud Keychain off can still show a
    /// "Link a device" QR after creating, scanning, or rotating a recovery key. Never syncs off-device.
    private static var localRecoveryService: String { "\(service).recovery.local" }

    private static func localRecoveryQuery(locationKey: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: localRecoveryService,
            kSecAttrAccount as String: locationKey
        ]
    }

    @discardableResult
    static func saveLocalRecoveryKey(_ text: String, for locationKey: String) -> Bool {
        guard let data = text.data(using: .utf8) else { return false }
        let query = localRecoveryQuery(locationKey: locationKey)
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attrs as CFDictionary, nil)
        return status == errSecSuccess
    }

    static func readLocalRecoveryKey(for locationKey: String) -> String? {
        var q = localRecoveryQuery(locationKey: locationKey)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func deleteLocalRecoveryKey(for locationKey: String) -> Bool {
        let status = SecItemDelete(localRecoveryQuery(locationKey: locationKey) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func deleteAllLocalRecoveryKeys() {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: localRecoveryService
        ]
        SecItemDelete(q as CFDictionary)
    }
}
