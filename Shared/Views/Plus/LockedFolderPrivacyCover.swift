import LelvoCore
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
/// Pure UIKit view controller backing the top-level App Lock & app-switcher privacy window.
/// Using UIKit directly (instead of `UIHostingController` + `@Published`) guarantees synchronous
/// rendering inside `willResignActive` / `didEnterBackground`, before iOS captures the app-switcher snapshot.
@MainActor
private final class PrivacyShieldViewController: UIViewController {
    var onUnlockTap: (() -> Void)?

    private let backingView = UIView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let unlockButton = UIButton(type: .system)
    private let hintLabel = UILabel()
    private let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        // Translucent solid backing behind thick blur ensures high-contrast sheets (like Settings)
        // stay completely unreadable in the iOS app-switcher snapshot in both light and dark modes.
        backingView.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.55)
        backingView.frame = view.bounds
        backingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backingView)

        blurView.frame = view.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blurView)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 40, weight: .semibold)
        iconView.image = UIImage(systemName: "lock.fill", withConfiguration: symbolConfig)
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .secondaryLabel

        titleLabel.font = UIFont.preferredFont(forTextStyle: .title3)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        var buttonConfig = UIButton.Configuration.filled()
        buttonConfig.cornerStyle = .capsule
        buttonConfig.buttonSize = .large
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 24, bottom: 12, trailing: 24)
        unlockButton.configuration = buttonConfig
        unlockButton.addTarget(self, action: #selector(unlockTapped), for: .touchUpInside)

        hintLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.textColor = .secondaryLabel

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(unlockButton)
        stack.addArrangedSubview(hintLabel)
        stack.setCustomSpacing(20, after: titleLabel)

        blurView.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: blurView.contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: blurView.contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: blurView.contentView.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: blurView.contentView.safeAreaLayoutGuide.trailingAnchor, constant: -32),
        ])
    }

    @objc private func unlockTapped() {
        onUnlockTap?()
    }

    func configure(mode: IOSPrivacyWindowController.Mode, unlocking: Bool, authError: String?) {
        loadViewIfNeeded()
        switch mode {
        case .hidden:
            break
        case .switcherBlur(let isLockedFolder):
            iconView.tintColor = .secondaryLabel
            titleLabel.text = isLockedFolder ? "Locked Folder" : "Lelvo"
            titleLabel.textColor = .secondaryLabel
            unlockButton.isHidden = true
            hintLabel.isHidden = true
        case .appLocked:
            iconView.tintColor = .tintColor
            titleLabel.text = "Lelvo is locked"
            titleLabel.textColor = .label
            var config = unlockButton.configuration ?? .filled()
            config.title = "Unlock with \(BiometricGate.biometryTitle)"
            config.showsActivityIndicator = unlocking
            unlockButton.configuration = config
            unlockButton.isEnabled = !unlocking
            unlockButton.isHidden = false
            if let authError {
                hintLabel.text = authError
                hintLabel.textColor = .systemRed
            } else {
                hintLabel.text = "Your iPhone passcode also works if \(BiometricGate.biometryTitle) doesn't recognize you."
                hintLabel.textColor = .secondaryLabel
            }
            hintLabel.isHidden = false
        }
        view.layoutIfNeeded()
    }
}

/// Dedicated top-level iOS window (`statusBar + 1`) for App Lock and app-switcher privacy blur.
/// - Sits above all `.sheet` (like Settings) and `.fullScreenCover` presentations.
/// - Sits below `UIWindow.Level.alert` so iOS Face ID & Passcode prompts always present cleanly above it.
/// - Pre-allocated in pure UIKit so showing it in `willResignActive` commits synchronously before iOS snapshots.
@MainActor
final class IOSPrivacyWindowController {
    static let shared = IOSPrivacyWindowController()

    enum Mode: Equatable {
        case hidden
        case switcherBlur(isLockedFolder: Bool)
        case appLocked
    }

    private(set) var mode: Mode = .hidden
    private var unlocking = false
    private var authError: String?

    private var appUnlocked: Bool
    private var resignedAt: TimeInterval?
    private var userCancelled = false
    private var window: UIWindow?
    private var shieldVC: PrivacyShieldViewController?
    private var observers: [NSObjectProtocol] = []
    private var pendingPromptTask: Task<Void, Never>?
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
        // Pre-warm the pure UIKit window up front so `willResignActive` toggles `isHidden = false` in <0.1 ms.
        ensureWindow()

        let nc = NotificationCenter.default
        // Observe both UIScene (fires earliest in SwiftUI App lifecycle) and UIApplication notifications.
        observers.append(nc.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleWillResignActive() }
        })
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleWillResignActive() }
        })
        observers.append(nc.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidEnterBackground() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidEnterBackground() }
        })
        observers.append(nc.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidBecomeActive() }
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
            scheduleAutoUnlockPrompt(delayMs: 250)
        }
    }

    private func handleDefaultsChanged() {
        if !appLockEnabled {
            pendingPromptTask?.cancel()
            pendingPromptTask = nil
            appUnlocked = true
            resignedAt = nil
            userCancelled = false
            authError = nil
            if mode == .appLocked {
                apply(mode: .hidden)
            }
        }
    }

    private func handleWillResignActive() {
        // Apple's own Face ID sheet and in-app StoreKit / OAuth sheets trigger `willResignActive`;
        // never cover or lock while one of those is active.
        guard !BiometricGate.isAuthenticating, !BiometricGate.isSystemSheetActive else { return }
        pendingPromptTask?.cancel()
        pendingPromptTask = nil
        if resignedAt == nil {
            resignedAt = ProcessInfo.processInfo.systemUptime
        }
        if appLockEnabled {
            if Prefs.lockedFolderAutoLockMs == 0 {
                // Immediately: even entering the iOS Task Switcher or Notification Center locks the app
                // so switching back always requires Face ID / Passcode.
                appUnlocked = false
                userCancelled = false
                authError = nil
                appLog("AppLock: locked on resignActive (autoLock=0)")
            }
            apply(mode: .switcherBlur(isLockedFolder: LockedFolderStore.shared.unlockedThisSession))
        } else if LockedFolderStore.shared.unlockedThisSession {
            apply(mode: .switcherBlur(isLockedFolder: true))
        }
    }

    private func handleDidEnterBackground() {
        // Apple's Face ID sheet only triggers `willResignActive`, never `didEnterBackground`.
        // Always record leave time and lock when the user actually leaves the app.
        pendingPromptTask?.cancel()
        pendingPromptTask = nil
        if resignedAt == nil {
            resignedAt = ProcessInfo.processInfo.systemUptime
        }
        userCancelled = false
        if appLockEnabled {
            if Prefs.lockedFolderAutoLockMs == 0 {
                appUnlocked = false
                authError = nil
                apply(mode: .appLocked)
                appLog("AppLock: locked on didEnterBackground (autoLock=0)")
            } else {
                apply(mode: .switcherBlur(isLockedFolder: LockedFolderStore.shared.unlockedThisSession))
            }
        } else if LockedFolderStore.shared.unlockedThisSession {
            apply(mode: .switcherBlur(isLockedFolder: true))
        }
    }

    private func handleDidBecomeActive() {
        BiometricGate.refreshCapabilities()
        if let at = resignedAt {
            resignedAt = nil
            let elapsedMs = Int64((ProcessInfo.processInfo.systemUptime - at) * 1000)
            let graceMs = Prefs.lockedFolderAutoLockMs
            if appLockEnabled && LockedFolderPolicy.shouldAutoLock(elapsedMs: elapsedMs, graceMs: graceMs) {
                appUnlocked = false
                userCancelled = false
                authError = nil
                appLog("AppLock: locked on becomeActive (elapsed=\(elapsedMs)ms, grace=\(graceMs)ms)")
            }
        }
        if needsAppUnlock {
            apply(mode: .appLocked)
            if !userCancelled {
                // Wait briefly for the app-switcher zoom animation to finish; calling `LAContext` at 0 ms
                // inside `didBecomeActive` causes iOS to abort Face ID with `LAError.systemCancel`.
                scheduleAutoUnlockPrompt(delayMs: 180)
            }
        } else {
            apply(mode: .hidden)
        }
    }

    private func scheduleAutoUnlockPrompt(delayMs: Int) {
        pendingPromptTask?.cancel()
        pendingPromptTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            guard UIApplication.shared.applicationState == .active,
                  self.needsAppUnlock,
                  !self.userCancelled,
                  !self.unlocking else { return }
            await self.unlockApp(userInitiated: false)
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
        refreshShield()
        defer {
            unlocking = false
            if mode == .appLocked { refreshShield() }
        }
        do {
            appLog("AppLock: requesting biometric unlock (userInitiated=\(userInitiated))")
            try await BiometricGate.unlock(reason: "Unlock Lelvo")
            appUnlocked = true
            resignedAt = nil
            userCancelled = false
            apply(mode: .hidden)
            Haptics.success()
            appLog("AppLock: unlocked")
        } catch BiometricGate.Failure.cancelled {
            // User explicitly tapped Cancel: stay locked without looping; tapping the button unlocks again.
            userCancelled = true
            appLog("AppLock: user cancelled unlock")
        } catch BiometricGate.Failure.interrupted {
            // iOS interrupted the sheet mid-transition (`systemCancel`/`appCancel`): stay locked,
            // and allow the next `didBecomeActive` to auto-prompt again.
            appLog("AppLock: biometric prompt interrupted by system")
        } catch {
            authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't unlock. Try again."
            Haptics.error()
            appLog("AppLock: unlock failed")
        }
    }

    private func refreshShield() {
        shieldVC?.configure(mode: mode, unlocking: unlocking, authError: authError)
    }

    private func apply(mode newMode: Mode) {
        let alreadyApplied = (mode == newMode) && (window?.isHidden == (newMode == .hidden))
        mode = newMode
        guard !alreadyApplied else { return }
        switch newMode {
        case .hidden:
            if let win = window, !win.isHidden {
                win.resignKey()
                win.isHidden = true
                // Restore key window status to the main app window so search bars & sheets receive input.
                win.windowScene?.windows
                    .first(where: { $0 !== win && !$0.isHidden })?
                    .makeKey()
            }
        case .switcherBlur:
            ensureWindow()
            refreshShield()
            if let win = window {
                win.isHidden = false
                win.layoutIfNeeded()
                CATransaction.flush()
            }
        case .appLocked:
            ensureWindow()
            refreshShield()
            if let win = window {
                win.isHidden = false
                win.makeKeyAndVisible()
                win.layoutIfNeeded()
                CATransaction.flush()
            }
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
        let vc = PrivacyShieldViewController()
        vc.onUnlockTap = { [weak self] in
            guard let self else { return }
            Task { await self.unlockApp(userInitiated: true) }
        }
        vc.loadViewIfNeeded()
        let win = UIWindow(windowScene: scene)
        win.windowLevel = .statusBar + 1
        win.backgroundColor = .clear
        win.rootViewController = vc
        win.isHidden = true
        self.shieldVC = vc
        self.window = win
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
                guard appLockEnabled, appUnlocked, !unlocking, !BiometricGate.isAuthenticating, !BiometricGate.isSystemSheetActive else { return }
                if Prefs.lockedFolderAutoLockMs == 0 {
                    appUnlocked = false
                    authError = nil
                    macResignedAt = nil
                } else {
                    macResignedAt = ProcessInfo.processInfo.systemUptime
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                BiometricGate.refreshCapabilities()
                if let at = macResignedAt {
                    macResignedAt = nil
                    let elapsedMs = Int64((ProcessInfo.processInfo.systemUptime - at) * 1000)
                    let graceMs = Prefs.lockedFolderAutoLockMs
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
        } catch BiometricGate.Failure.cancelled, BiometricGate.Failure.interrupted {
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
