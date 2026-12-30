import Foundation
import AuthenticationServices
import LelvoCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Microsoft OneDrive Personal sign-in (`ASWebAuthenticationSession` + PKCE, no Client secret).
/// Refresh token lives only in the device Keychain (`KeychainStore.onedriveRefreshToken`, never synced or logged).
@MainActor
final class OneDriveSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = OneDriveSignIn()

    private var session: ASWebAuthenticationSession?
    nonisolated static let transport: DriveTransport = BackgroundDriveTransport()

    nonisolated static var oauth: OneDriveOAuth? {
        let info = Bundle.main.infoDictionary
        return OneDriveOAuth(clientId: info?["OneDriveClientID"] as? String)
    }

    nonisolated static var isSignedIn: Bool {
        if case .missing = KeychainStore.read(.onedriveRefreshToken) { return false }
        return true
    }

    func signIn() async throws -> OneDriveTokenSource {
        guard let oauth = Self.oauth else { throw OneDriveOAuth.SignInError.failed }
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
                    finish(.failure(cancelled ? OneDriveOAuth.SignInError.cancelled : OneDriveOAuth.SignInError.failed))
                }
                s.presentationContextProvider = self
                s.prefersEphemeralWebBrowserSession = false
                session = s
                if !s.start() { finish(.failure(OneDriveOAuth.SignInError.failed)) }
            }
        }
        session = nil
        let code = try oauth.code(from: callback, for: attempt)
        let tokens = try await oauth.exchange(code: code, attempt: attempt, transport: Self.transport)
        guard let refresh = tokens.refresh, KeychainStore.set(refresh, for: .onedriveRefreshToken) else {
            throw OneDriveOAuth.SignInError.failed
        }
        AppEnvironment.shared.dropStorageCache()
        appLog("Signed in to OneDrive")
        return Self.makeTokenSource(oauth: oauth, initial: tokens)
    }

    nonisolated static func tokenSource() -> OneDriveTokenSource? {
        guard let oauth, isSignedIn else { return nil }
        return makeTokenSource(oauth: oauth, initial: nil)
    }

    nonisolated private static func makeTokenSource(oauth: OneDriveOAuth, initial: GoogleOAuth.Tokens?) -> OneDriveTokenSource {
        OneDriveTokenSource(
            oauth: oauth,
            transport: transport,
            initial: initial,
            loadRefresh: {
                switch KeychainStore.read(.onedriveRefreshToken) {
                case .found(let data): return String(decoding: data, as: UTF8.self)
                case .missing: return nil
                case .failed: throw KeychainUnavailable()
                }
            },
            saveRefresh: { KeychainStore.set($0, for: .onedriveRefreshToken) }
        )
    }

    nonisolated static func forget() {
        KeychainStore.set(nil as Data?, for: .onedriveRefreshToken)
        AppEnvironment.shared.dropStorageCache()
        appLog("Signed out of OneDrive on this device")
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
enum OneDriveReconnect {
    static func start() {
        Task { @MainActor in
            do {
                _ = try await OneDriveSignIn.shared.signIn()
                ToastCenter.shared.show(.success, "Signed in to OneDrive")
                ContinuedBackup.start(everything: false)
            } catch OneDriveOAuth.SignInError.cancelled {
            } catch {
                ToastCenter.shared.show(.failure, "Couldn't sign in to OneDrive", detail: error.localizedDescription, seconds: 5)
            }
        }
    }
}
