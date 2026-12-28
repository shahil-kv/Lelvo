import LelvoCore
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
/// Dedicated top-level iOS window (`alert + 1`) for App Lock and app-switcher privacy blur.
/// A SwiftUI `.overlay` on `WindowGroup` sits *underneath* `.sheet` (like Settings) and `.fullScreenCover`;
/// a top-level `UIWindow` covers the entire app instantaneously, including every open sheet and modal.
@MainActor
final class IOSPrivacyWindowController: ObservableObject {
    static let shared = IOSPrivacyWindowController()

    enum Mode: Equatable {
        case hidden
        case switcherBlur(isLockedFolder: Bool)
        case appLocked
    }

    @Published private(set) var mode: Mode = .hidden
    @Published private(set) var unlocking = false
    @Published private(set) var authError: String?

    private var appUnlocked: Bool
    private var backgroundedAt: TimeInterval?
    private var userCancelled = false
    private var window: UIWindow?
    private var observers: [NSObjectProtocol] = []
    private var started = false

    private init() {
        appUnlocked = !Prefs.defaults.bool(forKey: Prefs.Key.appLockEnabled)
    }

    private var appLockEnabled: Bool {
        Prefs.defaults.bool(forKey: Prefs.Key.appLockEnabled)
    }

    private var needsAppUnlock: Bool {
        appLockEnabled && !appUnlocked && BiometricGate.canEvaluate
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleWillResignActive() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidEnterBackground() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidBecomeActive() }
        })
        observers.append(nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDefaultsChanged() }
        })

        // Cold start with App Lock enabled: cover immediately before first frame flashes gallery.
        if needsAppUnlock {
            apply(mode: .appLocked)
            Task { await unlockApp() }
        }
    }

    private func handleDefaultsChanged() {
        if !appLockEnabled {
            appUnlocked = true
            backgroundedAt = nil
            authError = nil
            if mode == .appLocked {
                apply(mode: .hidden)
            }
        }
    }

    private func handleWillResignActive() {
        // Apple's own Face ID sheet triggers `willResignActive`; don't cover or re-lock while authenticating.
        guard !BiometricGate.isAuthenticating else { return }
        if needsAppUnlock {
            apply(mode: .appLocked)
        } else if appLockEnabled || LockedFolderStore.shared.unlockedThisSession {
            apply(mode: .switcherBlur(isLockedFolder: LockedFolderStore.shared.unlockedThisSession))
        }
    }

    private func handleDidEnterBackground() {
        guard !BiometricGate.isAuthenticating else { return }
        backgroundedAt = ProcessInfo.processInfo.systemUptime
        userCancelled = false
        if appLockEnabled {
            if Prefs.lockedFolderAutoLockMs == 0 {
                appUnlocked = false
                authError = nil
                apply(mode: .appLocked)
            } else {
                apply(mode: .switcherBlur(isLockedFolder: LockedFolderStore.shared.unlockedThisSession))
            }
        } else if LockedFolderStore.shared.unlockedThisSession {
            apply(mode: .switcherBlur(isLockedFolder: true))
        }
    }

    private func handleDidBecomeActive() {
        BiometricGate.refreshCapabilities()
        if let at = backgroundedAt {
            backgroundedAt = nil
            let elapsedMs = Int64((ProcessInfo.processInfo.systemUptime - at) * 1000)
            if appLockEnabled && LockedFolderPolicy.shouldAutoLock(elapsedMs: elapsedMs, graceMs: Prefs.lockedFolderAutoLockMs) {
                appUnlocked = false
                authError = nil
            }
        }
        if needsAppUnlock {
            apply(mode: .appLocked)
            if !userCancelled {
                Task { await unlockApp() }
            }
        } else {
            apply(mode: .hidden)
        }
    }

    func unlockApp(userInitiated: Bool = false) async {
        guard !unlocking else { return }
        guard needsAppUnlock else {
            apply(mode: .hidden)
            return
        }
        if userInitiated { userCancelled = false }
        unlocking = true
        authError = nil
        defer { unlocking = false }
        do {
            try await BiometricGate.unlock(reason: "Unlock Lelvo")
            appUnlocked = true
            userCancelled = false
            apply(mode: .hidden)
            Haptics.success()
        } catch BiometricGate.Failure.cancelled {
            // Stay locked on screen without looping; user can tap Unlock again.
            userCancelled = true
        } catch {
            authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't unlock. Try again."
            Haptics.error()
        }
    }

    private func apply(mode newMode: Mode) {
        mode = newMode
        switch newMode {
        case .hidden:
            window?.resignKey()
            window?.isHidden = true
        case .switcherBlur:
            ensureWindow()
            window?.isHidden = false
        case .appLocked:
            ensureWindow()
            window?.isHidden = false
            window?.makeKeyAndVisible()
        }
    }

    private func ensureWindow() {
        guard window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return
        }
        let host = UIHostingController(rootView: IOSPrivacyOverlayView(controller: self))
        host.view.backgroundColor = .clear
        let win = UIWindow(windowScene: scene)
        win.windowLevel = .alert + 1
        win.backgroundColor = .clear
        win.rootViewController = host
        self.window = win
    }
}

private struct IOSPrivacyOverlayView: View {
    @ObservedObject var controller: IOSPrivacyWindowController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch controller.mode {
        case .hidden:
            Color.clear
        case .switcherBlur(let isLockedFolder):
            ZStack {
                Rectangle().fill(.ultraThickMaterial)
                VStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "lock.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(isLockedFolder ? "Locked Folder" : "Lelvo")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
        case .appLocked:
            ZStack {
                Rectangle().fill(.ultraThickMaterial)
                VStack(spacing: DS.Spacing.md) {
                    LelvoMark()
                        .fill(Brand.gradient(for: colorScheme))
                        .aspectRatio(LelvoMark.aspectRatio, contentMode: .fit)
                        .frame(width: 56)
                    Text("Lelvo is locked")
                        .font(.title3.weight(.semibold))
                    Button {
                        Task { await controller.unlockApp(userInitiated: true) }
                    } label: {
                        HStack(spacing: DS.Spacing.xs) {
                            if controller.unlocking { ProgressView().controlSize(.small) }
                            Text("Unlock with \(BiometricGate.biometryTitle)")
                                .font(.headline)
                        }
                        .padding(.horizontal, DS.Spacing.lg)
                        .padding(.vertical, DS.Spacing.sm)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.unlocking)
                    if let authError = controller.authError {
                        Text(authError)
                            .font(.caption)
                            .foregroundStyle(DS.ColorToken.destructive)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(DS.Spacing.xl)
            }
            .ignoresSafeArea()
        }
    }
}
#endif

/// Blurs sensitive content in the app switcher when Locked Folder is open OR when full App Lock is enabled,
/// and prompts for biometrics on launch/resume when App Lock is on.
struct LockedFolderPrivacyCover: ViewModifier {
    #if os(macOS)
    @ObservedObject private var locked = LockedFolderStore.shared
    @AppStorage(Prefs.Key.appLockEnabled) private var appLockEnabled = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var appUnlocked: Bool
    @State private var unlocking = false
    @State private var authError: String?
    /// Monotonic timestamp when Lelvo resigned active on macOS (scenePhase rarely fires `.background` on desktop).
    @State private var macResignedAt: TimeInterval?

    init() {
        _appUnlocked = State(initialValue: !Prefs.defaults.bool(forKey: Prefs.Key.appLockEnabled))
    }

    private var needsAppUnlock: Bool {
        appLockEnabled && !appUnlocked && BiometricGate.canEvaluate
    }

    private var showSwitcherBlur: Bool {
        (locked.unlockedThisSession || appLockEnabled) && scenePhase != .active
    }
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .onAppear {
                IOSPrivacyWindowController.shared.startIfNeeded()
            }
        #else
        content
            .overlay {
                if needsAppUnlock {
                    ZStack {
                        Rectangle().fill(.ultraThickMaterial)
                        VStack(spacing: DS.Spacing.md) {
                            LelvoMark()
                                .fill(Brand.gradient(for: colorScheme))
                                .aspectRatio(LelvoMark.aspectRatio, contentMode: .fit)
                                .frame(width: 56)
                            Text("Lelvo is locked")
                                .font(.title3.weight(.semibold))
                            Button {
                                Task { await unlockApp() }
                            } label: {
                                HStack(spacing: DS.Spacing.xs) {
                                    if unlocking { ProgressView().controlSize(.small) }
                                    Text("Unlock with \(BiometricGate.biometryTitle)")
                                        .font(.headline)
                                }
                                .padding(.horizontal, DS.Spacing.lg)
                                .padding(.vertical, DS.Spacing.sm)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(unlocking)
                            if let authError {
                                Text(authError)
                                    .font(.caption)
                                    .foregroundStyle(DS.ColorToken.destructive)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .padding(DS.Spacing.xl)
                    }
                    .ignoresSafeArea()
                } else if showSwitcherBlur {
                    ZStack {
                        Rectangle().fill(.ultraThickMaterial)
                        VStack(spacing: DS.Spacing.sm) {
                            Image(systemName: "lock.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text(locked.unlockedThisSession ? "Locked Folder" : "Lelvo")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .transition(.opacity)
                }
            }
            .animation(nil, value: scenePhase)
            .onAppear {
                if needsAppUnlock {
                    Task { await unlockApp() }
                }
            }
            .onChange(of: appLockEnabled) { _, enabled in
                authError = nil
                if !enabled {
                    appUnlocked = true
                    macResignedAt = nil
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
                lockMacImmediately()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in
                lockMacImmediately()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in
                lockMacImmediately()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                guard appLockEnabled, appUnlocked, !unlocking, !BiometricGate.isAuthenticating else { return }
                macResignedAt = ProcessInfo.processInfo.systemUptime
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                BiometricGate.refreshCapabilities()
                if let at = macResignedAt {
                    macResignedAt = nil
                    let elapsedMs = Int64((ProcessInfo.processInfo.systemUptime - at) * 1000)
                    let graceMs = max(Prefs.lockedFolderAutoLockMs, LockedFolderPolicy.defaultAutoLockMs)
                    if appLockEnabled && LockedFolderPolicy.shouldAutoLock(elapsedMs: elapsedMs, graceMs: graceMs) {
                        appUnlocked = false
                        authError = nil
                    }
                }
                if needsAppUnlock {
                    Task { await unlockApp() }
                }
            }
        #endif
    }

    #if os(macOS)
    private func lockMacImmediately() {
        macResignedAt = nil
        if appLockEnabled {
            appUnlocked = false
            authError = nil
        }
        locked.lockSession()
    }

    private func unlockApp() async {
        guard !unlocking else { return }
        unlocking = true
        authError = nil
        defer { unlocking = false }
        do {
            try await BiometricGate.unlock(reason: "Unlock Lelvo")
            appUnlocked = true
            Haptics.success()
        } catch BiometricGate.Failure.cancelled {
            // Stay locked; user can tap Unlock again.
        } catch {
            authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't unlock. Try again."
            Haptics.error()
        }
    }
    #endif
}

extension View {
    /// Blur Locked Folder / App Lock content in the app switcher and gate launch when App Lock is enabled.
    func lockedFolderPrivacyCover() -> some View {
        modifier(LockedFolderPrivacyCover())
    }
}
