import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OAuth 2.0 for installed apps with PKCE (S256), Google's iOS client type, no client secret (phase-3-drive.md,
/// "Sign-in"; spike 3.1). The app opens `authorizationURL` in `ASWebAuthenticationSession` (never a web view: Google
/// refuses those) and hands the callback back here. Tokens and codes never reach a log or an error message.
public struct GoogleOAuth: Sendable {
    public static let scope = "https://www.googleapis.com/auth/drive.file"
    static let authEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!

    public let clientId: String

    public init?(clientId: String?) {
        guard let id = clientId?.trimmingCharacters(in: .whitespaces), id.hasSuffix(".apps.googleusercontent.com") else { return nil }
        self.clientId = id
    }

    /// Google's iOS client type redirects to the reversed client id.
    public var callbackScheme: String { clientId.split(separator: ".").reversed().joined(separator: ".") }
    public var redirectURI: String { "\(callbackScheme):/oauth2redirect" }

    /// One sign-in attempt: the browser URL plus what the callback must be checked against.
    public struct Attempt: Sendable {
        public let url: URL
        public let state: String
        let verifier: String
    }

    public func start() -> Attempt {
        let verifier = Self.random(48)
        let state = Self.random(16)
        var c = URLComponents(url: Self.authEndpoint, resolvingAgainstBaseURL: false)!
        c.queryItems = [
            .init(name: "client_id", value: clientId), .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: Self.scope),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
            .init(name: "code_challenge", value: Self.challenge(verifier)), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
        ]
        return Attempt(url: c.url!, state: state, verifier: verifier)
    }

    public enum SignInError: Error, Equatable, LocalizedError {
        case cancelled
        /// The user said no on Google's page, or the answer didn't come from this attempt.
        case denied
        case failed

        public var errorDescription: String? {
            switch self {
            case .cancelled: "Sign-in was cancelled."
            case .denied: "Google didn't give Lelvo access. Try again and allow access to the files Lelvo makes."
            case .failed: "Google sign-in didn't finish. Check your connection and try again."
            }
        }
    }

    /// The authorization code from Google's redirect.
    public func code(from callback: URL, for attempt: Attempt) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == attempt.state else { throw SignInError.denied }
        if value("error") != nil { throw SignInError.denied }
        guard let code = value("code"), !code.isEmpty else { throw SignInError.failed }
        // `drive.file` must be among the scopes granted: Google lets the user untick it.
        if let scopes = value("scope"), !scopes.split(separator: " ").contains(Substring(Self.scope)) { throw SignInError.denied }
        return code
    }

    public struct Tokens: Sendable, Equatable {
        public var access: String
        public var refresh: String?
        public var expires: Date
    }

    public func exchange(code: String, attempt: Attempt, transport: DriveTransport) async throws -> Tokens {
        try await token(["code": code, "client_id": clientId, "redirect_uri": redirectURI,
                         "grant_type": "authorization_code", "code_verifier": attempt.verifier], keepRefresh: nil, transport: transport)
    }

    public func refresh(_ refreshToken: String, transport: DriveTransport) async throws -> Tokens {
        try await token(["refresh_token": refreshToken, "client_id": clientId, "grant_type": "refresh_token"],
                        keepRefresh: refreshToken, transport: transport)
    }

    private func token(_ form: [String: String], keepRefresh: String?, transport: DriveTransport) async throws -> Tokens {
        var r = URLRequest(url: Self.tokenEndpoint)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = Self.form(form)
        let resp: DriveHTTPResponse
        do { resp = try await transport.send(r, body: body) } catch is CancellationError { throw StorageError.cancelled } catch {
            throw StorageError.networkUnavailable
        }
        return try Self.tokens(resp, keepRefresh: keepRefresh, now: Date())
    }

    static func tokens(_ resp: DriveHTTPResponse, keepRefresh: String?, now: Date) throws -> Tokens {
        let json = (try? JSONSerialization.jsonObject(with: resp.body)) as? [String: Any] ?? [:]
        guard resp.status == 200, let access = json["access_token"] as? String, !access.isEmpty else {
            switch json["error"] as? String {
            // The grant is gone: removed by the user, or revoked from another device (spike 3.1).
            case "invalid_grant": throw StorageError.authRevoked
            case _ where resp.status >= 500: throw StorageError.transientServerError
            case _ where resp.status == 429: throw StorageError.rateLimited(retryAfterSeconds: 0)
            // Only Google's own JSON error says the sign-in is wrong. Anything else (a hotel or airport Wi-Fi login
            // page answering in Google's place, an empty answer) means Google wasn't reached: wait, don't sign out.
            case nil: throw StorageError.networkUnavailable
            default: throw StorageError.authExpired
            }
        }
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return Tokens(access: access, refresh: (json["refresh_token"] as? String) ?? keepRefresh,
                      expires: now.addingTimeInterval(max(60, expiresIn - 120)))
    }

    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    static func random(_ bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()
        return base64URL(Data((0..<bytes).map { _ in UInt8.random(in: 0...255, using: &g) }))
    }

    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func form(_ d: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(d.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
    }
}

/// Access tokens for Drive calls from the refresh token kept on this device. One refresh at a time: parallel uploads
/// wait for the same one instead of each asking Google.
public actor GoogleTokenSource: DriveTokenSource {
    private let oauth: GoogleOAuth
    private let transport: DriveTransport
    /// nil when this device isn't signed in. Throws when the Keychain can't answer right now (before the first unlock
    /// after a restart): that is a wait, never a sign-out.
    private let loadRefresh: @Sendable () throws -> String?
    private let saveRefresh: @Sendable (String) -> Void
    private var cached: GoogleOAuth.Tokens?
    private var refreshing: Task<GoogleOAuth.Tokens, Error>?
    private var generation: UInt64 = 0

    public init(oauth: GoogleOAuth, transport: DriveTransport, initial: GoogleOAuth.Tokens? = nil,
                loadRefresh: @escaping @Sendable () throws -> String?, saveRefresh: @escaping @Sendable (String) -> Void) {
        self.oauth = oauth
        self.transport = transport
        self.cached = initial
        self.loadRefresh = loadRefresh
        self.saveRefresh = saveRefresh
    }

    public func accessToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let cached, cached.expires > Date() { return cached.access }
        let gen = generation
        if let refreshing {
            let fresh: GoogleOAuth.Tokens
            do { fresh = try await refreshing.value } catch {
                if generation != gen { throw StorageError.authExpired }
                throw error
            }
            guard generation == gen else { throw StorageError.authExpired }
            return fresh.access
        }
        let saved: String?
        if let kept = cached?.refresh { saved = kept } else {
            do { saved = try loadRefresh() } catch { throw StorageError.transientServerError }
        }
        guard let refresh = saved else { throw StorageError.authExpired }
        let oauth = oauth, transport = transport
        let task = Task { try await oauth.refresh(refresh, transport: transport) }
        refreshing = task
        defer { if generation == gen { refreshing = nil } }
        let fresh: GoogleOAuth.Tokens
        do { fresh = try await task.value } catch {
            if generation != gen { throw StorageError.authExpired }
            throw error
        }
        guard generation == gen else { throw StorageError.authExpired }
        cached = fresh
        if let r = fresh.refresh, r != refresh { saveRefresh(r) }
        return fresh.access
    }

    /// Forgets the tokens in memory (sign out of this device; the Keychain entry is removed by the caller).
    public func forget() {
        generation &+= 1
        refreshing?.cancel()
        refreshing = nil
        cached = nil
    }
}
