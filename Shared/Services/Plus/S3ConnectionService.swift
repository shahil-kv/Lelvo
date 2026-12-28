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
    private nonisolated static let keychainService = "app.lelvo.s3"
    private nonisolated static let accessKeyAccount = "accessKeyId"
    private nonisolated static let secretKeyAccount = "secretAccessKey"

    private init() {
        if let data = Prefs.defaults.data(forKey: Self.configKey),
           let cfg = try? JSONDecoder().decode(S3Config.self, from: data) {
            savedConfig = cfg
        }
    }

    var isConfigured: Bool {
        savedConfig != nil && loadCredentials()?.isValid == true
    }

    nonisolated static func loadSavedConfigAndCredentials() -> (S3Config, S3Credentials)? {
        guard let data = Prefs.defaults.data(forKey: configKey),
              let cfg = try? JSONDecoder().decode(S3Config.self, from: data),
              cfg.isValid,
              let ak = readKeychainStatic(account: accessKeyAccount),
              let sk = readKeychainStatic(account: secretKeyAccount),
              !ak.isEmpty, !sk.isEmpty else { return nil }
        return (cfg, S3Credentials(accessKeyId: ak, secretAccessKey: sk))
    }

    private nonisolated static func readKeychainStatic(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func loadCredentials() -> S3Credentials? {
        guard let ak = readKeychain(account: Self.accessKeyAccount),
              let sk = readKeychain(account: Self.secretKeyAccount),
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
        writeKeychain(account: Self.accessKeyAccount, value: credentials.accessKeyId)
        writeKeychain(account: Self.secretKeyAccount, value: credentials.secretAccessKey)
        savedConfig = config
        AppEnvironment.shared.dropStorageCache()
        statusMessage = "\(config.preset.title) saved securely."
        errorMessage = nil
    }

    func clear() {
        Prefs.defaults.removeObject(forKey: Self.configKey)
        deleteKeychain(account: Self.accessKeyAccount)
        deleteKeychain(account: Self.secretKeyAccount)
        savedConfig = nil
        AppEnvironment.shared.dropStorageCache()
        statusMessage = "S3 configuration removed from this \(Device.name)."
        errorMessage = nil
    }

    // MARK: - Keychain

    private func writeKeychain(account: String, value: String) {
        deleteKeychain(account: account)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: account,
            kSecValueData: Data(value.utf8),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        _ = SecItemAdd(query as CFDictionary, nil)
    }

    private func readKeychain(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychain(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.keychainService,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
