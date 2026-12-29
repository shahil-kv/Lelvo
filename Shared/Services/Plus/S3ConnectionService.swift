import Foundation
import Security
import LelvoCore

/// Manages S3-compatible BYO cloud configuration (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO)
/// and live SigV4 connection testing on iOS and macOS (Step 8, Plus).
/// Credentials are stored strictly in Apple Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) —
/// never in UserDefaults, SQLite, or logs (AGENTS.md Rule 4).
@MainActor
final class S3ConnectionService: ObservableObject {
    static let shared = S3ConnectionService()

    @Published private(set) var savedConfig: S3Config?
    @Published private(set) var isTesting = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private nonisolated static let configKey = "s3.config.v1"
    private nonisolated static let legacyKeychainService = "app.lelvo.s3"
    private nonisolated static let legacyAccessKeyAccount = "accessKeyId"
    private nonisolated static let legacySecretKeyAccount = "secretAccessKey"

    private init() {
        Self.migrateLegacyKeychainIfNeeded()
        if let data = Prefs.defaults.data(forKey: Self.configKey),
           let cfg = try? JSONDecoder().decode(S3Config.self, from: data) {
            savedConfig = cfg
        }
    }

    var isConfigured: Bool {
        savedConfig != nil && loadCredentials()?.isValid == true
    }

    nonisolated static func loadSavedConfigAndCredentials() -> (S3Config, S3Credentials)? {
        migrateLegacyKeychainIfNeeded()
        guard let data = Prefs.defaults.data(forKey: configKey),
              let cfg = try? JSONDecoder().decode(S3Config.self, from: data),
              cfg.isValid,
              let ak = KeychainStore.string(for: .s3AccessKeyId),
              let sk = KeychainStore.string(for: .s3SecretAccessKey),
              !ak.isEmpty, !sk.isEmpty else { return nil }
        return (cfg, S3Credentials(accessKeyId: ak, secretAccessKey: sk))
    }

    /// One-time migration from the legacy standalone `app.lelvo.s3` Keychain service into `KeychainStore`
    /// so `KeychainStore.wipe()` clears S3 credentials on sign-out / fresh iOS reinstall.
    private nonisolated static func migrateLegacyKeychainIfNeeded() {
        if KeychainStore.string(for: .s3AccessKeyId) == nil,
           let legacyAK = readLegacyKeychain(account: legacyAccessKeyAccount), !legacyAK.isEmpty {
            if KeychainStore.set(legacyAK, for: .s3AccessKeyId) {
                deleteLegacyKeychain(account: legacyAccessKeyAccount)
            }
        }
        if KeychainStore.string(for: .s3SecretAccessKey) == nil,
           let legacySK = readLegacyKeychain(account: legacySecretKeyAccount), !legacySK.isEmpty {
            if KeychainStore.set(legacySK, for: .s3SecretAccessKey) {
                deleteLegacyKeychain(account: legacySecretKeyAccount)
            }
        }
    }

    private nonisolated static func readLegacyKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyKeychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private nonisolated static func deleteLegacyKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyKeychainService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    func loadCredentials() -> S3Credentials? {
        Self.migrateLegacyKeychainIfNeeded()
        guard let ak = KeychainStore.string(for: .s3AccessKeyId),
              let sk = KeychainStore.string(for: .s3SecretAccessKey),
              !ak.isEmpty, !sk.isEmpty else { return nil }
        return S3Credentials(accessKeyId: ak, secretAccessKey: sk)
    }

    /// Runs a live SigV4-signed `GET /<bucket>?list-type=2&max-keys=1` check against the S3 endpoint.
    func testConnection(config: S3Config, credentials: S3Credentials) async -> Bool {
        errorMessage = nil
        statusMessage = nil
        guard config.isValid else {
            errorMessage = "Enter a valid HTTPS endpoint, bucket name, and region."
            return false
        }
        guard credentials.isValid else {
            errorMessage = "Enter both Access Key ID and Secret Access Key."
            return false
        }
        var query: [(String, String)] = [("list-type", "2"), ("max-keys", "1")]
        if !config.prefix.isEmpty { query.append(("prefix", config.prefix)) }
        guard let url = config.objectURL(key: "", query: query) else {
            errorMessage = "Couldn't build the S3 bucket URL. Check the endpoint."
            return false
        }

        guard !isTesting else { return false }
        isTesting = true
        defer { isTesting = false }

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 20
            let signed = S3Signer.sign(
                method: "GET",
                url: url,
                region: config.region,
                credentials: credentials,
                payloadSHA256: S3Signer.emptyPayloadSHA256
            )
            for (k, v) in signed where k.lowercased() != "host" {
                req.setValue(v, forHTTPHeaderField: k)
            }

            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                errorMessage = "Unexpected response from the S3 server."
                return false
            }
            switch http.statusCode {
            case 200..<300:
                statusMessage = "Connected to \(config.preset.title) · \(config.bucket)."
                AppLog.shared.log("S3: connection verified for \(config.preset.rawValue)")
                return true
            case 401, 403:
                errorMessage = "Access denied. Check your Access Key ID, Secret Key, and bucket permissions."
                return false
            case 404:
                errorMessage = "Bucket not found. Check the bucket name and path-style setting."
                return false
            case 301, 400:
                errorMessage = "Endpoint or region mismatch (HTTP \(http.statusCode)). Check your region."
                return false
            default:
                errorMessage = "S3 server returned HTTP \(http.statusCode). Try again."
                return false
            }
        } catch {
            errorMessage = "Couldn't reach the S3 endpoint. Check the URL and your connection."
            AppLog.shared.warn("S3: connection test failed (\(error.localizedDescription))")
            return false
        }
    }

    func save(config: S3Config, credentials: S3Credentials) {
        if let data = try? JSONEncoder().encode(config) {
            Prefs.defaults.set(data, forKey: Self.configKey)
        }
        KeychainStore.set(credentials.accessKeyId, for: .s3AccessKeyId)
        KeychainStore.set(credentials.secretAccessKey, for: .s3SecretAccessKey)
        Self.deleteLegacyKeychain(account: Self.legacyAccessKeyAccount)
        Self.deleteLegacyKeychain(account: Self.legacySecretKeyAccount)
        savedConfig = config
        AppEnvironment.shared.dropStorageCache()
        statusMessage = "\(config.preset.title) saved securely."
        errorMessage = nil
    }

    func clear() {
        Prefs.defaults.removeObject(forKey: Self.configKey)
        KeychainStore.set(nil as String?, for: .s3AccessKeyId)
        KeychainStore.set(nil as String?, for: .s3SecretAccessKey)
        Self.deleteLegacyKeychain(account: Self.legacyAccessKeyAccount)
        Self.deleteLegacyKeychain(account: Self.legacySecretKeyAccount)
        savedConfig = nil
        AppEnvironment.shared.dropStorageCache()
        statusMessage = "S3 configuration removed from this \(Device.name)."
        errorMessage = nil
    }
}
