import SwiftUI
import LelvoCore

/// UI-wide state: onboarding status and deep-link navigation (e.g. from the Free Up Space shortcut).
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Tab: Hashable { case gallery, collections, search, backup }

    /// A library is set up and signed in: everything that talks to storage (TDLib, sync, backup) keys off this.
    @Published var onboardingComplete = Prefs.onboardingComplete
    /// The welcome pages were seen. Without a library, the app opens on this device's photos and a "Turn on backup"
    /// card; nothing talks to any storage until the person chooses one (D-008).
    @Published var introDone = Prefs.introDone
    /// The storage sign-in started from "Turn on backup" is on screen.
    @Published var turningOnBackup = false
    /// "Choose where to back up" is on screen.
    @Published var showStorageChooser = false
    /// Settings sheet is on screen (iOS). Owned here instead of per-tab `@State` so stacked `.sheet` modifiers on
    /// `GalleryView` never drop presentations or leave a local boolean stuck at `true`.
    @Published var showSettings = false
    /// The storage picked in the chooser, for the sign-in that follows.
    @Published var chosenStorage: StorageKind = .telegram

    /// Opens Settings. If a prior presentation was dropped during a sheet or session transition, resetting
    /// `false → true` guarantees SwiftUI presents the sheet instead of ignoring a `true → true` write.
    func openSettings() {
        appLog("UI: openSettings() (alreadyShown=\(showSettings))")
        if showSettings {
            showSettings = false
            Task { @MainActor in
                await Task.yield()
                self.showSettings = true
            }
        } else {
            showSettings = true
        }
    }

    /// Opens "Choose where to back up". If a prior presentation was dropped during a sheet or session transition,
    /// resetting `false → true` guarantees SwiftUI presents the sheet instead of ignoring a `true → true` write.
    func openStorageChooser() {
        appLog("UI: openStorageChooser() (onboardingComplete=\(onboardingComplete), alreadyShown=\(showStorageChooser))")
        if showStorageChooser {
            showStorageChooser = false
            Task { @MainActor in
                await Task.yield()
                self.showStorageChooser = true
            }
        } else {
            showStorageChooser = true
        }
    }

    /// Back Up with no storage connected opens the chooser instead of queueing photos for a library that doesn't
    /// exist yet (they would upload later to whichever library came next). Returns false when it did that.
    func storageReadyForBackup() -> Bool {
        guard onboardingComplete else { openStorageChooser(); return false }
        return true
    }
    @Published var selectedTab: Tab = .gallery
    @Published var showFreeUpSpace = false
    /// The Telegram session ended (logged out elsewhere, revoked): show sign-in again.
    @Published var needsSignIn = false
    private var authObserver: UUID?
    private var sessionEndObserver: NSObjectProtocol?
    private var deviceRevokeObserver: NSObjectProtocol?

    init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-UITestTab"), i + 1 < args.count {
            switch args[i + 1] {
            case "collections": selectedTab = .collections
            case "search": selectedTab = .search
            case "backup": selectedTab = .backup
            default: selectedTab = .gallery
            }
        }
        #endif
        // Without a session nothing here can reach the library, so this works like Sign out and reset. The channel and the
        // photos on this device aren't touched; signing in again brings the library back, with the photos deleted from it.
        sessionEndObserver = NotificationCenter.default.addObserver(forName: TDService.sessionEndedElsewhere, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let model = AppModel.shared
                guard model.onboardingComplete, !UITestSupport.isDemo, !DemoMode.isActive else { return }
                // A Telegram session ending says nothing about a library in Drive: never reset one for it.
                guard AppEnvironment.shared.usesTelegram else { return }
                model.reset(keepingChoices: true)
            }
        }
        deviceRevokeObserver = NotificationCenter.default.addObserver(forName: LinkedDevicesService.didRevokeCurrentDevice, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let model = AppModel.shared
                guard model.onboardingComplete, !UITestSupport.isDemo, !DemoMode.isActive else { return }
                ToastCenter.shared.show(.failure, "Signed out", detail: "This device was removed from your library.")
                model.reset(keepingChoices: true)
            }
        }
        authObserver = TDService.shared.observeAuth { _ in
            Task { @MainActor in
                // Re-read the current state: the startup "no client yet" state must not flash sign-in.
                let step = TDService.shared.auth
                let model = AppModel.shared
                // With a Drive library, Telegram isn't signed in by design: that is neither a sign-in to ask for nor a
                // reason to reset. Without this, TDLib's "waiting for a phone number" would wipe the Drive setup.
                guard AppEnvironment.shared.usesTelegram else { model.needsSignIn = false; return }
                // Telegram asked for a phone number while a library is still set up, without the "logging out" that
                // marks a session ended elsewhere. Signing in over the app kept the old library and its index, which
                // another account would then see. Handle it like a session ended elsewhere. Not re-entrant: this runs
                // in its own main-actor task after TDService has finished notifying, and reset() clears
                // onboardingComplete before anything else, so the auth changes the reset itself causes skip this.
                if case .waitPhone = step, model.onboardingComplete, !UITestSupport.isDemo, !DemoMode.isActive,
                   AppEnvironment.shared.library.isConfigured {
                    appLog("Telegram asked to sign in again with a library still set up; removing it from this \(Device.name)")
                    model.reset(keepingChoices: true)
                    return
                }
                // Every step of signing in counts, not only the phone number: after the number, Telegram waits for the
                // code (and maybe the 2-step password), and treating that as signed in hid the sign-in screen.
                let signedOut: Bool
                switch step {
                case .waitPhone, .waitCode, .waitPassword, .waitEmail, .waitOtherDevice, .waitRegistration: signedOut = true
                case .needsCredentials: signedOut = TDCredentials.load() == nil
                case .starting, .ready, .loggingOut, .closed: signedOut = false
                }
                model.needsSignIn = signedOut && model.onboardingComplete && !UITestSupport.isDemo && !DemoMode.isActive
            }
        }
    }

    func finishIntro() {
        UserDefaults.standard.set(true, forKey: Prefs.Key.introDone)
        introDone = true
    }

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: Prefs.Key.onboardingComplete)
        UserDefaults.standard.set(true, forKey: Prefs.Key.introDone)
        introDone = true
        turningOnBackup = false
        showStorageChooser = false
        onboardingComplete = true
        needsSignIn = false
        LockedFolderStore.shared.reloadForLibrary()
        BackgroundTasks.scheduleAll()
        // Coming from no-storage mode, scenePhase is already .active so the foreground open hooks won't re-fire.
        // Start sync, search indexing, and (if enabled) automatic backup right away.
        guard !DemoMode.isActive, !UITestSupport.isDemo else { return }
        let env = AppEnvironment.shared
        Task.detached(priority: .utility) {
            await TrashSync.shared.onOpen()
            await MetaSync.shared.send()
        }
        TrashSync.shared.startForegroundPolling()
        env.search.indexInForeground()
        if env.library.hasPendingRestore {
            // Let the background restore finish indexing the channel before auto-backup queues uploads.
            env.library.resumeRestoreInBackground()
            return
        }
        #if os(iOS)
        if Prefs.autoBackup, !Prefs.backupPaused { AutoStart.onOpen() }
        #else
        if Prefs.autoBackup, !Prefs.backupPaused, !BackupActivity.shared.isRunning, !BackupActivity.shared.isStarting {
            ContinuedBackup.start(everything: true)
        }
        #endif
    }

    func openFreeUpSpace() {
        selectedTab = .backup
        showFreeUpSpace = true
    }

    /// Bumped by `reset()` so the signed-in screens are rebuilt with nothing of the old account in memory.
    @Published private(set) var sessionId = UUID()
    /// The wipe `reset()` started. It can still be running while the welcome screen is up.
    private var resetTask: Task<Void, Never>?

    /// Signs out smoothly: stops background polling, wipes local index/caches/Keychain first (after any
    /// presenting sheet finishes dismissing), then performs ONE clean animated transition to the signed-out
    /// state while slower TDLib network teardown finishes in the background.
    func reset(
        keepingChoices: Bool = false,
        afterSheetDismissal: Bool = false,
        openStorageChooser: Bool = false
    ) {
        TrashSync.shared.stopForegroundPolling()
        // Persist signed-out state synchronously so force-quitting during the async wipe never leaves the user signed in.
        UserDefaults.standard.set(false, forKey: Prefs.Key.onboardingComplete)
        LockedFolderStore.shared.lockSession()
        let wasShowingSettings = showSettings
        if wasShowingSettings { showSettings = false }
        let keepIntro = introDone
        let previous = resetTask
        resetTask = Task {
            await previous?.value
            if afterSheetDismissal || wasShowingSettings {
                // Let the Settings sheet finish its native UIKit slide-down (~350–400 ms) before replacing RootView.
                try? await Task.sleep(for: .milliseconds(450))
            }
            await AppEnvironment.shared.resetEverything(
                keepingChoices: keepingChoices,
                preserveIntroDone: keepIntro
            ) { [weak self] in
                guard let self else { return }
                // Never animate `.id(sessionId)` on the root TabView: on iOS 26/27, an animated identity swap keeps
                // two UITabBarController + UICollectionView + sheet-host hierarchies alive at once and crashes when
                // the old tree tears down.
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    self.showSettings = false
                    self.onboardingComplete = false
                    self.needsSignIn = false
                    self.turningOnBackup = false
                    self.showStorageChooser = false
                    self.showFreeUpSpace = false
                    self.selectedTab = .gallery
                    self.sessionId = UUID()
                }
                if openStorageChooser {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(350))
                        self?.openStorageChooser()
                    }
                }
            }
        }
    }

    /// Returns once a running reset has finished. Sign-in waits for this so it never sees the old session.
    func waitForReset() async {
        await resetTask?.value
    }
}

/// Launch arguments used only by the UI tests and benchmarks. Release builds ignore them, so nothing outside a
/// debug build can wipe the settings or replace the library with demo items.
enum UITestSupport {
    #if DEBUG
    static var isDemo: Bool { ProcessInfo.processInfo.arguments.contains("-UITestDemoLibrary") }
    /// Any UI test or benchmark run. The opening animation is skipped, so its tap-to-skip can't swallow a test's tap.
    static var isRunning: Bool { ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-UITest") || $0 == "-autoScrollTest" } }
    #else
    static let isDemo = false
    static let isRunning = false
    #endif

    /// `-TestUploadLimitMiB <n>`: splits uploads above n MiB, so resuming a split upload can be tried with a small video
    /// instead of one over 2 GB.
    static var uploadLimitOverride: Int64? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-TestUploadLimitMiB"), i + 1 < args.count, let mib = Int64(args[i + 1]), mib > 1 else { return nil }
        return mib * PartLayout.mib
        #else
        return nil
        #endif
    }

    static func prepareIfNeeded() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-UITestReset") {
            if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
            KeychainStore.wipe()
        }
        guard isDemo else { return }
        UserDefaults.standard.set(true, forKey: Prefs.Key.onboardingComplete)
        let store = AppEnvironment.shared.store
        // `-UITestDemoFromPhotos` (website screenshots): the photos already on the device become the backed-up library,
        // except every ninth one, which stays "not backed up" so that state shows too.
        if args.contains("-UITestDemoFromPhotos"), PhotoLibraryService.hasAccess {
            var items: [MediaItem] = []
            var index = 0
            AppEnvironment.shared.photos.fetchAllAssets().enumerateObjects { asset, _, _ in
                defer { index += 1 }
                guard index % 9 != 8 else { return }
                var item = MediaItem(localIdentifier: asset.localIdentifier, sha256: String(format: "%064d", index),
                                     filename: "IMG_\(4000 + index).HEIC", kind: PhotoLibraryService.kind(of: asset),
                                     creationDate: asset.creationDate, pixelWidth: asset.pixelWidth, pixelHeight: asset.pixelHeight,
                                     duration: asset.mediaType == .video ? asset.duration : nil, fileSize: 3_400_000, status: .backedUp)
                item.uploadedAt = asset.creationDate
                item.setParts([RemoteFile(messageId: Int64(index + 1), fileId: "demo", fileUniqueId: "demo\(index)", size: 3_400_000)],
                              role: "o", expected: 1)
                items.append(item)
            }
            try? store.deleteAll()
            try? store.upsert(items)
            return
        }
        // `-UITestDemoCount N` (benchmarks): a bigger library; default 300 for the UI tests.
        let requested = args.firstIndex(of: "-UITestDemoCount").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil }
        // `-UITestDemoKeep`: open the library the last run made, to measure a normal launch instead of the seeding. If a
        // size was asked for, only one of that size counts, or a benchmark would quietly measure a small library.
        if args.contains("-UITestDemoKeep"), let existing = try? store.allItems(), !existing.isEmpty,
           requested == nil || existing.count == requested { return }
        ScrollLibrarySeed.load(count: requested ?? 300, albums: args.contains("-UITestDemoAlbums"))
        #endif
    }
}

