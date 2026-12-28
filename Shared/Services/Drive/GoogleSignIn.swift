import Foundation
import AuthenticationServices
import LelvoCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Google sign-in for Drive (phase-3-drive.md, "Sign-in"): Google's own page in the system browser session
/// (`ASWebAuthenticationSession`, never a web view), PKCE, no client secret. The refresh token lives only in the
/// Keychain (`KeychainStore.googleRefreshToken`, this device only, never synced or logged).
@MainActor
final class GoogleSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleSignIn()

    private var session: ASWebAuthenticationSession?
    /// One transport for every Drive and token call of the app (uses `nsurlsessiond` for uploads on iOS).
    nonisolated static let transport: DriveTransport = BackgroundDriveTransport()

    /// This platform's OAuth client from Info.plist (`GOOGLE_IOS_CLIENT_ID` / `GOOGLE_MAC_CLIENT_ID`); nil when this
    /// build has none, and then Drive isn't offered.
    nonisolated static var oauth: GoogleOAuth? {
        let info = Bundle.main.infoDictionary
        return GoogleOAuth(clientId: info?["GoogleClientID"] as? String) ?? GoogleOAuth(clientId: info?["GoogleClientIDFallback"] as? String)
    }

    /// True also when the Keychain can't answer yet (before the first unlock after a restart): the token is most
    /// likely there, and calling it signed out would ask the user to sign in again for nothing.
    nonisolated static var isSignedIn: Bool {
        if case .missing = KeychainStore.read(.googleRefreshToken) { return false }
        return true
    }

    /// Opens Google's consent page and keeps the refresh token. Throws `GoogleOAuth.SignInError` or a `StorageError`.
    func signIn() async throws -> GoogleTokenSource {
        guard let oauth = Self.oauth else { throw GoogleOAuth.SignInError.failed }
        let attempt = oauth.start()
        let callback: URL = try await BiometricGate.withSystemSheet {
            try await withCheckedThrowingContinuation { cont in
                var resumed = false
                let finish: (Result<URL, Error>) -> Void = { result in
                    guard !resumed else { return }
                    resumed = true
                    cont.resume(with: result)
                }
                let s = ASWebAuthenticationSession(url: attempt.url, callbackURLScheme: oauth.callbackScheme) { url, error in
                    if let url { finish(.success(url)); return }
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    finish(.failure(cancelled ? GoogleOAuth.SignInError.cancelled : GoogleOAuth.SignInError.failed))
                }
                s.presentationContextProvider = self
                // Shares Google's sign-in with Safari, so a signed-in user only picks an account.
                s.prefersEphemeralWebBrowserSession = false
                session = s
                if !s.start() { finish(.failure(GoogleOAuth.SignInError.failed)) }
            }
        }
        session = nil
        let code = try oauth.code(from: callback, for: attempt)
        let tokens = try await oauth.exchange(code: code, attempt: attempt, transport: Self.transport)
        // Google sends a refresh token on first consent; without one this device couldn't stay signed in.
        guard let refresh = tokens.refresh, KeychainStore.set(refresh, for: .googleRefreshToken) else {
            throw GoogleOAuth.SignInError.failed
        }
        AppEnvironment.shared.dropStorageCache()
        appLog("Signed in to Google Drive")
        return Self.makeTokenSource(oauth: oauth, initial: tokens)
    }

    /// Tokens from the Keychain for this launch; nil when not signed in on this device.
    nonisolated static func tokenSource() -> GoogleTokenSource? {
        guard let oauth, isSignedIn else { return nil }
        return makeTokenSource(oauth: oauth, initial: nil)
    }

    nonisolated private static func makeTokenSource(oauth: GoogleOAuth, initial: GoogleOAuth.Tokens?) -> GoogleTokenSource {
        GoogleTokenSource(oauth: oauth, transport: transport, initial: initial,
                          loadRefresh: {
                              switch KeychainStore.read(.googleRefreshToken) {
                              case .found(let data): return String(decoding: data, as: UTF8.self)
                              case .missing: return nil
                              case .failed: throw KeychainUnavailable()
                              }
                          },
                          saveRefresh: { KeychainStore.set($0, for: .googleRefreshToken) })
    }

    /// Signs this device out of Drive. Never revokes the grant: that would sign the user's other devices out too
    /// (spike 3.1, Q13). Removing access everywhere is in the Google account's own settings.
    nonisolated static func forget() {
        KeychainStore.set(nil as Data?, for: .googleRefreshToken)
        AppEnvironment.shared.dropStorageCache()
        appLog("Signed out of Google Drive on this device")
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if canImport(UIKit)
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
            return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
            #else
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
            #endif
        }
    }
}

/// The Keychain didn't answer (data protection before the first unlock, a busy daemon). The token stays.
struct KeychainUnavailable: Error {}

/// "Sign in to Google again" after Drive access ended: Google's page, then the backup carries on. Nothing on this device
/// or in Drive is removed, unlike Telegram's "sign in again" (a reset).
@MainActor
enum GoogleReconnect {
    static func start() {
        Task { @MainActor in
            do {
                _ = try await GoogleSignIn.shared.signIn()
                ToastCenter.shared.show(.success, "Signed in to Google Drive")
                ContinuedBackup.start(everything: false)
            } catch GoogleOAuth.SignInError.cancelled {
            } catch {
                ToastCenter.shared.show(.failure, "Couldn't sign in to Google", detail: error.localizedDescription, seconds: 5)
            }
        }
    }
}

/// Saved Drive upload sessions in Application Support (excluded from backups). A session URI lets anyone holding it
/// upload into that session, so it is kept out of logs; it expires on its own after about a week.
final class DriveUploadSessionFile: DriveUploadSessionStore, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    init(directory: URL) {
        url = directory.appendingPathComponent("drive-upload-sessions.json")
    }

    private func read() -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func write(_ map: [String: String]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    func session(for key: String) -> String? { lock.withLock { read()[key] } }
    func save(_ uri: String, for key: String) { lock.withLock { var m = read(); m[key] = uri; write(m) } }
    func clear(_ key: String) { lock.withLock { var m = read(); m[key] = nil; write(m) } }
    func clearAll() { lock.withLock { try? FileManager.default.removeItem(at: url) } }
}
