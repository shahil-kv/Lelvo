import SwiftUI

/// Blurs sensitive content in the app switcher when Locked Folder is open OR when full App Lock is enabled,
/// and prompts for biometrics on resume when App Lock is on.
struct LockedFolderPrivacyCover: ViewModifier {
    @ObservedObject private var locked = LockedFolderStore.shared
    @AppStorage(Prefs.Key.appLockEnabled) private var appLockEnabled = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var appUnlocked: Bool
    @State private var unlocking = false
    @State private var authError: String?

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
                if appLockEnabled {
                    appUnlocked = false
                    Task { await unlockApp() }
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
    }

    private func unlockApp() async {
        guard !unlocking else { return }
        unlocking = true
        authError = nil
        defer { unlocking = false }
        do {
            try await BiometricGate.unlock(reason: "Unlock Lelvo")
            appUnlocked = true
        } catch BiometricGate.Failure.cancelled {
            // Stay locked; user can tap Unlock again.
        } catch {
            authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't unlock. Try again."
        }
    }
}

extension View {
    /// Blur Locked Folder / App Lock content in the app switcher and gate launch when App Lock is enabled.
    func lockedFolderPrivacyCover() -> some View {
        modifier(LockedFolderPrivacyCover())
    }
}
