import Foundation
import LocalAuthentication
import os

/// Face ID / Touch ID / Optic ID, or device passcode. Used for App Lock and Locked Folder.
/// Caches `canEvaluate` and `biometryTitle` so SwiftUI `body` renders never block the main thread on `coreauthd` XPC.
enum BiometricGate {
    enum Failure: LocalizedError {
        case unavailable, cancelled, interrupted, failed
        var errorDescription: String? {
            switch self {
            case .unavailable: return "This device can't use Face ID, Touch ID or a passcode."
            case .cancelled, .interrupted: return nil
            case .failed: return "Couldn't unlock. Try again."
            }
        }
    }

    private struct Cache {
        var loaded = false
        var canEvaluate = false
        var biometryTitle = "Passcode"
        var authenticatingCount = 0
        var systemSheetCount = 0
    }

    private static let state = OSAllocatedUnfairLock(initialState: Cache())

    /// True while a system Face ID / Touch ID / passcode prompt is actively on screen.
    /// Prevents `willResignActive` fired by Apple's own Face ID sheet from falsely re-locking App Lock.
    static var isAuthenticating: Bool {
        state.withLock { $0.authenticatingCount > 0 }
    }

    /// True while an in-app system sheet (StoreKit purchase/restore, Google OAuth) is on screen.
    /// Prevents `willResignActive` fired by those sheets from triggering App Lock mid-flow.
    static var isSystemSheetActive: Bool {
        state.withLock { $0.systemSheetCount > 0 }
    }

    static func withSystemSheet<T>(_ body: () async throws -> T) async rethrows -> T {
        state.withLock { $0.systemSheetCount += 1 }
        defer { state.withLock { $0.systemSheetCount = max(0, $0.systemSheetCount - 1) } }
        return try await body()
    }

    /// True when biometrics or device passcode can unlock. Fast cached read; call `refreshCapabilities()` on foreground.
    static var canEvaluate: Bool {
        ensureLoaded()
        return state.withLock { $0.canEvaluate }
    }

    /// Short label for the unlock button ("Face ID", "Touch ID", "Optic ID", or "Passcode"). Fast cached read.
    static var biometryTitle: String {
        ensureLoaded()
        return state.withLock { $0.biometryTitle }
    }

    /// Refreshes cached biometry availability off the main thread (call when returning to foreground).
    static func refreshCapabilities() {
        Task.detached(priority: .utility) {
            let (canEval, title) = probeCapabilities()
            state.withLock {
                $0.loaded = true
                $0.canEvaluate = canEval
                $0.biometryTitle = title
            }
        }
    }

    private static func ensureLoaded() {
        let already = state.withLock { $0.loaded }
        guard !already else { return }
        let (canEval, title) = probeCapabilities()
        state.withLock {
            $0.loaded = true
            $0.canEvaluate = canEval
            $0.biometryTitle = title
        }
    }

    private static func probeCapabilities() -> (Bool, String) {
        let context = LAContext()
        var error: NSError?
        let canEval = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        let title: String
        switch context.biometryType {
        case .faceID: title = "Face ID"
        case .touchID: title = "Touch ID"
        case .opticID: title = "Optic ID"
        case .none: title = "Passcode"
        @unknown default: title = "Passcode"
        }
        return (canEval, title)
    }

    static func unlock(reason: String = "Unlock Locked Folder") async throws {
        state.withLock { $0.authenticatingCount += 1 }
        defer {
            state.withLock { $0.authenticatingCount = max(0, $0.authenticatingCount - 1) }
        }
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        #if os(iOS)
        context.localizedFallbackTitle = "Use Passcode"
        #else
        context.localizedFallbackTitle = "Use Password"
        #endif
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            state.withLock { $0.loaded = true; $0.canEvaluate = false }
            throw Failure.unavailable
        }
        do {
            // `.deviceOwnerAuthentication` tries Face ID / Touch ID first and automatically falls back
            // to the device passcode after failed attempts or biometric lockout.
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            if !ok { throw Failure.failed }
        } catch let err as LAError {
            switch err.code {
            case .userCancel:
                throw Failure.cancelled
            case .appCancel, .systemCancel:
                throw Failure.interrupted
            default:
                throw Failure.failed
            }
        }
    }
}
