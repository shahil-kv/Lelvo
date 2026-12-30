import Foundation
import AuthenticationServices
import LelvoCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Dropbox sign-in (`ASWebAuthenticationSession` + PKCE, no App secret).
/// Refresh token lives only in the device Keychain (`KeychainStore.dropboxRefreshToken`, never synced or logged).
@MainActor
final class DropboxSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = DropboxSignIn()

    private var session: ASWebAuthenticationSession?
    nonisolated static let transport: DriveTransport = BackgroundDriveTransport()

    nonisolated static var oauth: DropboxOAuth? {
        let info = Bundle.main.infoDictionary
        return DropboxOAuth(appKey: info?["DropboxAppKey"] as? String)
    }

    nonisolated static var isSignedIn: Bool {
        if case .missing = KeychainStore.read(.dropboxRefreshToken) { return false }
        return true
    }

    func signIn() async throws -> DropboxTokenSource {
        guard let oauth = Self.oauth else { throw DropboxOAuth.SignInError.failed }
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
                    finish(.failure(cancelled ? DropboxOAuth.SignInError.cancelled : DropboxOAuth.SignInError.failed))
                }
                s.presentationContextProvider = self
                s.prefersEphemeralWebBrowserSession = false
                session = s
                if !s.start() { finish(.failure(DropboxOAuth.SignInError.failed)) }
            }
        }
        session = nil
        let code = try oauth.code(from: callback, for: attempt)
        let tokens = try await oauth.exchange(code: code, attempt: attempt, transport: Self.transport)
        guard let refresh = tokens.refresh, KeychainStore.set(refresh, for: .dropboxRefreshToken) else {
            throw DropboxOAuth.SignInError.failed
        }
        AppEnvironment.shared.dropStorageCache()
        appLog("Signed in to Dropbox")
        return Self.makeTokenSource(oauth: oauth, initial: tokens)
    }

    nonisolated static func tokenSource() -> DropboxTokenSource? {
        guard let oauth, isSignedIn else { return nil }
        return makeTokenSource(oauth: oauth, initial: nil)
    }

    nonisolated private static func makeTokenSource(oauth: DropboxOAuth, initial: GoogleOAuth.Tokens?) -> DropboxTokenSource {
        DropboxTokenSource(
            oauth: oauth,
            transport: transport,
            initial: initial,
            loadRefresh: {
                switch KeychainStore.read(.dropboxRefreshToken) {
                case .found(let data): return String(decoding: data, as: UTF8.self)
                case .missing: return nil
                case .failed: throw KeychainUnavailable()
                }
            },
            saveRefresh: { KeychainStore.set($0, for: .dropboxRefreshToken) }
        )
    }

    nonisolated static func forget() {
        KeychainStore.set(nil as Data?, for: .dropboxRefreshToken)
        AppEnvironment.shared.dropStorageCache()
        appLog("Signed out of Dropbox on this device")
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

@MainActor
enum DropboxReconnect {
    static func start() {
        Task { @MainActor in
            do {
                _ = try await DropboxSignIn.shared.signIn()
                ToastCenter.shared.show(.success, "Signed in to Dropbox")
                ContinuedBackup.start(everything: false)
            } catch DropboxOAuth.SignInError.cancelled {
            } catch {
                ToastCenter.shared.show(.failure, "Couldn't sign in to Dropbox", detail: error.localizedDescription, seconds: 5)
            }
        }
    }
}
