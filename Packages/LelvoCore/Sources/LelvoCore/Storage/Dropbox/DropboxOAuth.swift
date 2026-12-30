import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Dropbox OAuth 2.0 Authorization Code flow with PKCE (S256) and offline refresh tokens (`token_access_type=offline`).
/// Public client only — no App secret is ever stored or shipped in the app (AGENTS.md 4).
public struct DropboxOAuth: Sendable {
    static let authEndpoint = URL(string: "https://www.dropbox.com/oauth2/authorize")!
    static let tokenEndpoint = URL(string: "https://api.dropboxapi.com/oauth2/token")!
    public static let scopes = "account_info.read files.metadata.read files.metadata.write files.content.read files.content.write"

    public let appKey: String

    public init?(appKey: String?) {
        guard let key = appKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.count >= 8,
              key.allSatisfy({ $0.isLetter || $0.isNumber }) else {
            return nil
        }
        self.appKey = key
    }

    /// Official Dropbox native scheme matching `db-<appKey>://2/token`.
    public var callbackScheme: String { "db-\(appKey)" }
    public var redirectURI: String { "\(callbackScheme)://2/token" }

    public struct Attempt: Sendable {
        public let url: URL
        public let state: String
        let verifier: String
    }

    public func start() -> Attempt {
        let verifier = GoogleOAuth.random(48)
        let state = GoogleOAuth.random(16)
        var c = URLComponents(url: Self.authEndpoint, resolvingAgainstBaseURL: false)!
        c.queryItems = [
            .init(name: "client_id", value: appKey),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "token_access_type", value: "offline"),
            .init(name: "scope", value: Self.scopes),
            .init(name: "code_challenge", value: GoogleOAuth.challenge(verifier)),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
        ]
        return Attempt(url: c.url!, state: state, verifier: verifier)
    }

    public enum SignInError: Error, Equatable, LocalizedError {
        case cancelled
        case denied
        case failed

        public var errorDescription: String? {
            switch self {
            case .cancelled: "Sign-in was cancelled."
            case .denied: "Dropbox didn't give Lelvo access. Try again and allow access to the Lelvo app folder."
            case .failed: "Dropbox sign-in didn't finish. Check your connection and try again."
            }
        }
    }

    public func code(from callback: URL, for attempt: Attempt) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == attempt.state else { throw SignInError.denied }
        if value("error") != nil { throw SignInError.denied }
        guard let code = value("code"), !code.isEmpty else { throw SignInError.failed }
        return code
    }

    public func exchange(code: String, attempt: Attempt, transport: DriveTransport) async throws -> GoogleOAuth.Tokens {
        try await token([
            "code": code,
            "grant_type": "authorization_code",
            "client_id": appKey,
            "redirect_uri": redirectURI,
            "code_verifier": attempt.verifier,
        ], keepRefresh: nil, transport: transport)
    }

    public func refresh(_ refreshToken: String, transport: DriveTransport) async throws -> GoogleOAuth.Tokens {
        try await token([
            "refresh_token": refreshToken,
            "grant_type": "refresh_token",
            "client_id": appKey,
        ], keepRefresh: refreshToken, transport: transport)
    }

    private func token(_ form: [String: String], keepRefresh: String?, transport: DriveTransport) async throws -> GoogleOAuth.Tokens {
        var req = URLRequest(url: Self.tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let resp: DriveHTTPResponse
        do {
            resp = try await transport.send(req, body: GoogleOAuth.form(form))
        } catch is CancellationError {
            throw StorageError.cancelled
        } catch {
            throw StorageError.networkUnavailable
        }
        return try GoogleOAuth.tokens(resp, keepRefresh: keepRefresh, now: Date())
    }
}

/// Single-flight Dropbox access token manager backed by the device Keychain refresh token.
public actor DropboxTokenSource: DriveTokenSource {
    private let oauth: DropboxOAuth
    private let transport: DriveTransport
    private let loadRefresh: @Sendable () throws -> String?
    private let saveRefresh: @Sendable (String) -> Void
    private var cached: GoogleOAuth.Tokens?
    private var refreshing: Task<GoogleOAuth.Tokens, Error>?
    private var generation: UInt64 = 0

    public init(
        oauth: DropboxOAuth,
        transport: DriveTransport,
        initial: GoogleOAuth.Tokens? = nil,
        loadRefresh: @escaping @Sendable () throws -> String?,
        saveRefresh: @escaping @Sendable (String) -> Void
    ) {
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

    public func forget() {
        generation &+= 1
        refreshing?.cancel()
        refreshing = nil
        cached = nil
    }
}
