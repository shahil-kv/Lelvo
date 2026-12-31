import Foundation

/// Presets for personal servers and NAS appliances speaking standard WebDAV (RFC 4918).
public enum WebDAVPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case nextcloud
    case synology
    case hetzner
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nextcloud: "Nextcloud / OwnCloud"
        case .synology: "Synology / QNAP NAS"
        case .hetzner: "Hetzner Storage Box"
        case .custom: "Custom WebDAV Server"
        }
    }

    public var urlPlaceholder: String {
        switch self {
        case .nextcloud: "https://cloud.example.com/remote.php/dav/files/username/"
        case .synology: "https://nas.local:5006/"
        case .hetzner: "https://u123456.your-storagebox.de/"
        case .custom: "https://192.168.1.50:5006/webdav/"
        }
    }

    public var hint: String {
        switch self {
        case .nextcloud:
            "Find your WebDAV URL in Nextcloud → Files → Files settings. Use an App Password if 2FA is on."
        case .synology:
            "Enable WebDAV Server on your NAS (HTTPS port 5006 or local LAN IP like http://192.168.1.50:5005)."
        case .hetzner:
            "Enable WebDAV access in Hetzner Robot and enter your Storage Box URL and credentials."
        case .custom:
            "Works with any standard WebDAV server, home NAS, Tailscale IP, Koofr, or pCloud WebDAV."
        }
    }
}

/// Non-secret WebDAV connection config (persisted in UserDefaults; password stays in Keychain only).
public struct WebDAVConfig: Codable, Equatable, Hashable, Sendable {
    public var preset: WebDAVPreset
    public var serverURL: String
    public var folder: String

    public init(preset: WebDAVPreset = .nextcloud, serverURL: String, folder: String = "Lelvo") {
        self.preset = preset
        self.serverURL = Self.normalizeURL(serverURL)
        self.folder = Self.normalizeFolder(folder)
    }

    public var isValid: Bool {
        guard let url = URL(string: serverURL),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host, !host.isEmpty else {
            return false
        }
        return !folder.isEmpty
    }

    public var isPlainHTTP: Bool {
        serverURL.lowercased().hasPrefix("http://")
    }

    public var displayHost: String {
        URL(string: serverURL)?.host ?? serverURL
    }

    public var location: LibraryLocation {
        .webdav(endpoint: serverURL, folder: folder)
    }

    /// URL of the library folder itself (always ends with `/`).
    public func libraryFolderURL() -> URL? {
        guard let base = URL(string: serverURL) else { return nil }
        var url = base
        for segment in folder.split(separator: "/") {
            url.appendPathComponent(String(segment), isDirectory: true)
        }
        if !url.absoluteString.hasSuffix("/") {
            return URL(string: url.absoluteString + "/")
        }
        return url
    }

    /// URL of a file or subfolder inside the library folder.
    public func itemURL(relativePath: String, isDirectory: Bool = false) -> URL? {
        guard var url = libraryFolderURL() else { return nil }
        let parts = relativePath.split(separator: "/").map(String.init)
        for (idx, part) in parts.enumerated() {
            let isLast = idx == parts.count - 1
            url.appendPathComponent(part, isDirectory: isLast ? isDirectory : true)
        }
        if isDirectory && !url.absoluteString.hasSuffix("/") {
            return URL(string: url.absoluteString + "/")
        }
        return url
    }

    public static func normalizeURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed + "/"
    }

    public static func normalizeFolder(_ raw: String) -> String {
        let parts = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.isEmpty ? "Lelvo" : parts.joined(separator: "/")
    }
}

public struct WebDAVCredentials: Equatable, Sendable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.password = password
    }

    public var isValid: Bool { !username.isEmpty && !password.isEmpty }

    public var authorizationHeader: String {
        let raw = "\(username):\(password)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }
}

/// Smart clipboard parser for S3 / Cloudflare R2 / Backblaze B2 setup forms.
/// Extracts endpoint URL, bucket name, access key, secret key, and preset from pasted console snippets or URLs.
public struct S3ClipboardParseResult: Equatable, Sendable {
    public var preset: S3Preset?
    public var endpoint: String?
    public var bucket: String?
    public var region: String?
    public var accessKeyId: String?
    public var secretAccessKey: String?

    public var hasAnyField: Bool {
        endpoint != nil || bucket != nil || accessKeyId != nil || secretAccessKey != nil
    }
}

public enum S3ClipboardParser {
    public static func parse(_ text: String) -> S3ClipboardParseResult {
        var out = S3ClipboardParseResult()
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        for line in lines where !line.isEmpty {
            let lower = line.lowercased()
            if let value = extractValue(from: line, keys: ["endpoint", "s3_endpoint", "r2_endpoint", "url"]) {
                if let url = extractHTTPSURL(from: value) { out.endpoint = url }
            } else if out.endpoint == nil, let url = extractHTTPSURL(from: line) {
                out.endpoint = url
            }

            if let value = extractValue(from: line, keys: ["bucket", "bucket_name", "s3_bucket"]) {
                out.bucket = cleanToken(value)
            }
            if let value = extractValue(from: line, keys: ["region", "aws_region", "s3_region"]) {
                out.region = cleanToken(value)
            }
            if let value = extractValue(from: line, keys: ["secret_access_key", "aws_secret_access_key", "secret access key", "applicationkey", "secret key"]) {
                out.secretAccessKey = cleanToken(value)
            } else if !lower.contains("secret"),
                      let value = extractValue(from: line, keys: ["access_key_id", "aws_access_key_id", "access key id", "keyid", "access key"]) {
                out.accessKeyId = cleanToken(value)
            }
            if out.preset == nil {
                if lower.contains("r2.cloudflarestorage.com") {
                    out.preset = .cloudflareR2
                    out.region = out.region ?? "auto"
                } else if lower.contains("backblazeb2.com") {
                    out.preset = .backblazeB2
                } else if lower.contains("wasabisys.com") {
                    out.preset = .wasabi
                } else if lower.contains("amazonaws.com") {
                    out.preset = .awsS3
                }
            }
        }
        return out
    }

    private static func extractValue(from line: String, keys: [String]) -> String? {
        let lower = line.lowercased()
        for key in keys {
            for sep in ["=", ":"] {
                if let range = lower.range(of: key) {
                    let after = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                    if after.hasPrefix(sep) {
                        let val = after.dropFirst().trimmingCharacters(in: .whitespaces)
                        if !val.isEmpty { return val }
                    }
                }
            }
        }
        return nil
    }

    private static func extractHTTPSURL(from s: String) -> String? {
        let tokens = s.split(whereSeparator: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "," })
        for tok in tokens {
            let str = String(tok)
            if str.lowercased().hasPrefix("https://") || str.lowercased().hasPrefix("http://") {
                return str
            }
        }
        return nil
    }

    private static func cleanToken(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`,; "))
    }
}
