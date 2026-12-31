import Foundation
import LelvoCore

/// Manages WebDAV personal server / NAS configuration (Nextcloud, Synology, Hetzner Storage Box, custom server)
/// and live `PROPFIND` connection testing on iOS and macOS.
/// Username and password live strictly in Apple Keychain (`KeychainStore`) — never UserDefaults, SQLite, or logs.
@MainActor
final class WebDAVConnectionService: ObservableObject {
    static let shared = WebDAVConnectionService()

    @Published private(set) var savedConfig: WebDAVConfig?
    @Published private(set) var isTesting = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private nonisolated static let configKey = "webdav.config.v1"

    private init() {
        if let data = Prefs.defaults.data(forKey: Self.configKey),
           let cfg = try? JSONDecoder().decode(WebDAVConfig.self, from: data) {
            savedConfig = cfg
        }
    }

    var isConfigured: Bool {
        savedConfig != nil && loadCredentials()?.isValid == true
    }

    nonisolated static func loadSavedConfigAndCredentials() -> (WebDAVConfig, WebDAVCredentials)? {
        guard let data = Prefs.defaults.data(forKey: configKey),
              let cfg = try? JSONDecoder().decode(WebDAVConfig.self, from: data),
              cfg.isValid,
              let user = KeychainStore.string(for: .webdavUsername),
              let pass = KeychainStore.string(for: .webdavPassword),
              !user.isEmpty, !pass.isEmpty else { return nil }
        return (cfg, WebDAVCredentials(username: user, password: pass))
    }

    func loadCredentials() -> WebDAVCredentials? {
        guard let user = KeychainStore.string(for: .webdavUsername),
              let pass = KeychainStore.string(for: .webdavPassword),
              !user.isEmpty, !pass.isEmpty else { return nil }
        return WebDAVCredentials(username: user, password: pass)
    }

    /// Runs a live authenticated `PROPFIND` (`Depth: 0`) against the WebDAV server URL.
    func testConnection(config: WebDAVConfig, credentials: WebDAVCredentials) async -> Bool {
        errorMessage = nil
        statusMessage = nil
        guard config.isValid, let url = URL(string: config.serverURL) else {
            errorMessage = "Enter a valid server URL (for example https://nas.local:5006/)."
            return false
        }
        guard credentials.isValid else {
            errorMessage = "Enter both username and password."
            return false
        }
        guard !isTesting else { return false }
        isTesting = true
        defer { isTesting = false }

        do {
            var req = URLRequest(url: url)
            req.httpMethod = "PROPFIND"
            req.timeoutInterval = 20
            req.setValue(credentials.authorizationHeader, forHTTPHeaderField: "Authorization")
            req.setValue("0", forHTTPHeaderField: "Depth")
            req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("<?xml version=\"1.0\" encoding=\"utf-8\"?><d:propfind xmlns:d=\"DAV:\"><d:prop><d:resourcetype/></d:prop></d:propfind>".utf8)

            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                errorMessage = "Unexpected response from the server."
                return false
            }
            switch http.statusCode {
            case 200..<300, 207:
                statusMessage = "Connected to \(config.displayHost)."
                AppLog.shared.log("WebDAV: connection verified for \(config.preset.rawValue)")
                return true
            case 401, 403:
                errorMessage = "Sign-in failed. Check your username, password, or App Password."
                return false
            case 404:
                errorMessage = "WebDAV path not found (HTTP 404). Check the server URL."
                return false
            case 405:
                errorMessage = "This URL doesn't accept WebDAV requests (HTTP 405). Check that WebDAV is enabled."
                return false
            default:
                errorMessage = "Server returned HTTP \(http.statusCode). Check the URL and try again."
                return false
            }
        } catch {
            errorMessage = "Couldn't reach the server. Check the URL, port, and your network."
            AppLog.shared.warn("WebDAV: connection test failed (\(error.localizedDescription))")
            return false
        }
    }

    func save(config: WebDAVConfig, credentials: WebDAVCredentials) {
        if let data = try? JSONEncoder().encode(config) {
            Prefs.defaults.set(data, forKey: Self.configKey)
        }
        KeychainStore.set(credentials.username, for: .webdavUsername)
        KeychainStore.set(credentials.password, for: .webdavPassword)
        savedConfig = config
        AppEnvironment.shared.dropStorageCache()
        statusMessage = "\(config.displayHost) saved securely."
        errorMessage = nil
    }

    func clear() {
        Prefs.defaults.removeObject(forKey: Self.configKey)
        KeychainStore.set(nil as String?, for: .webdavUsername)
        KeychainStore.set(nil as String?, for: .webdavPassword)
        savedConfig = nil
        AppEnvironment.shared.dropStorageCache()
        statusMessage = "Server configuration removed from this \(Device.name)."
        errorMessage = nil
    }
}
