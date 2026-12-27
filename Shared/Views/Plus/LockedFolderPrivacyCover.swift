import LelvoCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Blurs sensitive content in the app switcher when Locked Folder is open OR when full App Lock is enabled,
/// and prompts for biometrics on launch/resume when App Lock is on.
struct LockedFolderPrivacyCover: ViewModifier {
    @ObservedObject private var locked = LockedFolderStore.shared
    @AppStorage(Prefs.Key.appLockEnabled) private var appLockEnabled = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var appUnlocked: Bool
    @State private var unlocking = false
    @State private var authError: String?
    #if os(macOS)
    /// Monotonic timestamp when Lelvo resigned active on macOS (scenePhase rarely fires `.background` on desktop).
    @State private var macResignedAt: TimeInterval?
    #endif

    init() {
        // Ente v1.3.70 / PRIOR_ART P7: initialize locked before the first frame draws so a background
        // launch or cold start never flashes the gallery before biometrics run.
        _appUnlocked = State(initialValue: !Prefs.defaults.bool(forKey: Prefs.Key.appLockEnabled))
    }

    private var needsAppUnlock: Bool {
        // Never trap the user if device passcode/biometrics were later disabled in system Settings (AGENTS.md Rule 1).
        appLockEnabled && !appUnlocked && BiometricGate.canEvaluate
    }

    private var showSwitcherBlur: Bool {
        (locked.unlockedThisSession || appLockEnabled) && scenePhase != .active
    }

    func body(content: Content) -> some View {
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
                    #if os(macOS)
                    macResignedAt = nil
                    #endif
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background && appLockEnabled {
                    appUnlocked = false
                    authError = nil
                } else if phase == .active && needsAppUnlock {
                    Task { await unlockApp() }
                }
            }
            #if os(macOS)
            // macOS desktop apps rarely transition `scenePhase` to `.background`; lock immediately on Hide (⌘H),
            // screen sleep, or fast-user switch, and apply the configured grace when switching away to another app.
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
                guard appLockEnabled, appUnlocked, !unlocking else { return }
                macResignedAt = ProcessInfo.processInfo.systemUptime
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if let at = macResignedAt {
                    macResignedAt = nil
                    let elapsedMs = Int64((ProcessInfo.processInfo.systemUptime - at) * 1000)
                    // Keep at least a 5-second grace on plain window-focus loss so system sheets don't cause loops.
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
    #endif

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
}

extension View {
    /// Blur Locked Folder / App Lock content in the app switcher and gate launch when App Lock is enabled.
    func lockedFolderPrivacyCover() -> some View {
        modifier(LockedFolderPrivacyCover())
    }
}
