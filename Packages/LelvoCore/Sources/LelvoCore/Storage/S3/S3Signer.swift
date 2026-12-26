import CryptoKit
import Foundation

/// Presets for popular S3-compatible clouds so users don't have to guess regions or path-style settings.
public enum S3Preset: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case cloudflareR2
    case backblazeB2
    case awsS3
    case wasabi
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cloudflareR2: return "Cloudflare R2"
        case .backblazeB2: return "Backblaze B2"
        case .awsS3: return "Amazon S3"
        case .wasabi: return "Wasabi"
        case .custom: return "Custom S3 / MinIO"
        }
    }

    public var defaultRegion: String {
        switch self {
        case .cloudflareR2: return "auto"
        case .backblazeB2: return "us-west-004"
        case .awsS3: return "us-east-1"
        case .wasabi: return "us-east-1"
        case .custom: return "us-east-1"
        }
    }

    public var endpointPlaceholder: String {
        switch self {
        case .cloudflareR2: return "https://<account-id>.r2.cloudflarestorage.com"
        case .backblazeB2: return "https://s3.us-west-004.backblazeb2.com"
        case .awsS3: return "https://s3.us-east-1.amazonaws.com"
        case .wasabi: return "https://s3.wasabisys.com"
        case .custom: return "https://minio.example.com"
        }
    }

    public var defaultUsePathStyle: Bool {
        switch self {
        case .awsS3: return false
        case .cloudflareR2, .backblazeB2, .wasabi, .custom: return true
        }
    }
}

/// Non-secret connection settings for an S3-compatible library. Credentials (`accessKeyId`, `secretAccessKey`)
/// are stored separately in Keychain / SecretStore and never serialized into plain prefs or logs.
public struct S3Config: Codable, Equatable, Sendable {
    public let preset: S3Preset
    public let endpoint: String
    public let region: String
    public let bucket: String
    public let prefix: String
    public let usePathStyle: Bool

    public init(
        preset: S3Preset,
        endpoint: String,
        region: String,
        bucket: String,
        prefix: String = "lelvo/",
        usePathStyle: Bool? = nil
    ) {
        self.preset = preset
        self.endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let r = region.trimmingCharacters(in: .whitespacesAndNewlines)
        self.region = r.isEmpty ? preset.defaultRegion : r
        self.bucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.prefix = cleanPrefix.isEmpty ? "" : "\(cleanPrefix)/"
        self.usePathStyle = usePathStyle ?? preset.defaultUsePathStyle
    }

    public var isValid: Bool {
        guard !bucket.isEmpty, !region.isEmpty, let url = URL(string: endpoint),
              let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Builds the full object URL for `key` (or bucket root when `key` is empty).
    public func objectURL(key: String = "", query: [(String, String)] = []) -> URL? {
        guard let base = URL(string: endpoint), var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let cleanKey = key.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if usePathStyle {
            let basePath = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let parts = [basePath, bucket, cleanKey].filter { !$0.isEmpty }
            comps.path = "/" + parts.joined(separator: "/")
        } else {
            guard let host = comps.host else { return nil }
            comps.host = "\(bucket).\(host)"
            comps.path = cleanKey.isEmpty ? "/" : "/\(cleanKey)"
        }
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        return comps.url
    }
}

public struct S3Credentials: Equatable, Sendable {
    public let accessKeyId: String
    public let secretAccessKey: String

    public init(accessKeyId: String, secretAccessKey: String) {
        self.accessKeyId = accessKeyId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secretAccessKey = secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool { !accessKeyId.isEmpty && !secretAccessKey.isEmpty }
}

/// Pure, dependency-free AWS Signature Version 4 (`AWS4-HMAC-SHA256`) request signer for S3-compatible clouds.
public enum S3Signer {
    public static let unsignedPayload = "UNSIGNED-PAYLOAD"
    public static let emptyPayloadSHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    /// Produces the exact signed HTTP headers (`Host`, `x-amz-date`, `x-amz-content-sha256`, `Authorization`, plus extras).
    public static func sign(
        method: String,
        url: URL,
        region: String,
        credentials: S3Credentials,
        payloadSHA256: String = emptyPayloadSHA256,
        extraHeaders: [String: String] = [:],
        date: Date = Date()
    ) -> [String: String] {
        let (amzDate, dateStamp) = formatTimestamps(date)
        let host = hostHeader(for: url)

        var headers: [String: String] = [:]
        for (k, v) in extraHeaders {
            headers[k.lowercased()] = v.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        headers["host"] = host
        headers["x-amz-content-sha256"] = payloadSHA256
        headers["x-amz-date"] = amzDate

        let sortedKeys = headers.keys.sorted()
        let canonicalHeaders = sortedKeys.map { "\($0):\(headers[$0]!)\n" }.joined()
        let signedHeaders = sortedKeys.joined(separator: ";")

        let canonicalURI = encodePath(url.path.isEmpty ? "/" : url.path)
        let canonicalQuery = canonicalQueryString(for: url)

        let canonicalRequest = [
            method.uppercased(),
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadSHA256,
        ].joined(separator: "\n")

        let scope = "\(dateStamp)/\(region)/s3/aws4_request"
        let requestHash = sha256Hex(Data(canonicalRequest.utf8))
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            scope,
            requestHash,
        ].joined(separator: "\n")

        let kDate = hmacSHA256(key: Data("AWS4\(credentials.secretAccessKey)".utf8), message: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, message: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, message: Data("s3".utf8))
        let kSigning = hmacSHA256(key: kService, message: Data("aws4_request".utf8))
        let signature = hex(hmacSHA256(key: kSigning, message: Data(stringToSign.utf8)))

        let auth = "AWS4-HMAC-SHA256 Credential=\(credentials.accessKeyId)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"

        var out = extraHeaders
        out["Host"] = host
        out["x-amz-date"] = amzDate
        out["x-amz-content-sha256"] = payloadSHA256
        out["Authorization"] = auth
        return out
    }

    public static func sha256Hex(_ data: Data) -> String {
        hex(Data(SHA256.hash(data: data)))
    }

    private static func hmacSHA256(key: Data, message: Data) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))
        return Data(mac)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func formatTimestamps(_ date: Date) -> (amzDate: String, dateStamp: String) {
        let cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        let c = cal.dateComponents(in: utc, from: date)
        let dateStamp = String(format: "%04d%02d%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
        let amzDate = String(format: "%@T%02d%02d%02dZ", dateStamp, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return (amzDate, dateStamp)
    }

    private static func hostHeader(for url: URL) -> String {
        let host = url.host ?? ""
        if let port = url.port,
           !((url.scheme == "https" && port == 443) || (url.scheme == "http" && port == 80)) {
            return "\(host):\(port)"
        }
        return host
    }

    private static func encodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map { awsURIEncode(String($0)) }
            .joined(separator: "/")
    }

    private static func canonicalQueryString(for url: URL) -> String {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !items.isEmpty else {
            return ""
        }
        return items
            .map { (awsURIEncode($0.name), awsURIEncode($0.value ?? "")) }
            .sorted { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
    }

    /// Strict RFC 3986 unreserved-character encoding required by AWS SigV4.
    public static func awsURIEncode(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            let isUnreserved = (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E // - . _ ~
            if isUnreserved {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}

/// Lightweight parser for S3 `ListObjectsV2` XML responses.
public struct S3ListEntry: Equatable, Sendable {
    public let key: String
    public let size: Int64
    public let lastModified: String?

    public init(key: String, size: Int64, lastModified: String? = nil) {
        self.key = key
        self.size = size
        self.lastModified = lastModified
    }
}

public struct S3ListPage: Equatable, Sendable {
    public let entries: [S3ListEntry]
    public let nextContinuationToken: String?

    public init(entries: [S3ListEntry], nextContinuationToken: String?) {
        self.entries = entries
        self.nextContinuationToken = nextContinuationToken
    }
}

public enum S3ListXMLParser {
    public static func parse(_ data: Data) -> S3ListPage {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return S3ListPage(entries: delegate.entries, nextContinuationToken: delegate.nextToken)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var entries: [S3ListEntry] = []
        var nextToken: String?
        private var inContents = false
        private var currentElement = ""
        private var buffer = ""
        private var key = ""
        private var size: Int64 = 0
        private var lastModified: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            currentElement = elementName
            buffer = ""
            if elementName == "Contents" {
                inContents = true
                key = ""
                size = 0
                lastModified = nil
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            buffer += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if inContents {
                switch elementName {
                case "Key": key = text
                case "Size": size = Int64(text) ?? 0
                case "LastModified": lastModified = text.isEmpty ? nil : text
                case "Contents":
                    if !key.isEmpty { entries.append(S3ListEntry(key: key, size: size, lastModified: lastModified)) }
                    inContents = false
                default: break
                }
            } else if elementName == "NextContinuationToken", !text.isEmpty {
                nextToken = text
            }
            buffer = ""
        }
    }
}
