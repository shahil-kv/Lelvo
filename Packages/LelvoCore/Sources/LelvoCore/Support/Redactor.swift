import Foundation

/// Strips secrets from text before it is logged or shared.
public enum Redactor {
    private static let rules: [(NSRegularExpression, String)] = [
        // Google OAuth: access tokens, refresh tokens, authorization codes; Drive resumable-upload session ids.
        (#"ya29\.[A-Za-z0-9._-]+"#, "<google-token>"),
        (#"\b1//[A-Za-z0-9._-]{10,}"#, "<google-token>"),
        (#"\b4/[A-Za-z0-9._-]{10,}"#, "<google-code>"),
        (#"upload_id=[A-Za-z0-9._-]+"#, "upload_id=<session>"),
        // Bot token: <digits>:<35 url-safe chars>, also inside api.telegram.org/bot<token>/ URLs.
        (#"\d{5,}:[A-Za-z0-9_-]{30,}"#, "<bot-token>"),
        // Channel / supergroup ids.
        (#"-100\d{6,}"#, "<chat-id>"),
        // Recovery keys (13 groups of 4 base32 chars separated by hyphens or spaces).
        (#"\b(?:[A-Za-z0-9]{4}[- ]){12}[A-Za-z0-9]{4}\b"#, "<recovery-key>"),
        // Phone numbers in international format (spaces, hyphens, parentheses).
        (#"\+\d[\d \-\(\)]{6,}\d"#, "<phone>"),
        // api_hash (32 hex characters).
        (#"\b[0-9a-fA-F]{32}\b"#, "<api-hash>"),
        // file_id values (long base64url strings).
        (#"\b[A-Za-z0-9_-]{60,}\b"#, "<file-id>")
    ].compactMap { pattern, template in (try? NSRegularExpression(pattern: pattern)).map { ($0, template) } }

    public static func redact(_ text: String, extraSecrets: [String] = []) -> String {
        var result = text
        for secret in extraSecrets where secret.count >= 4 {
            result = result.replacingOccurrences(of: secret, with: "<redacted>")
        }
        for (regex, template) in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }
}
