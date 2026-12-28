import SwiftUI
import UIKit
import UserNotifications
import LelvoCore

final class AppDelegate: NSObject, UIApplicationDelegate {
    static let processStart = CFAbsoluteTimeGetCurrent()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = NetworkStatus.shared
        let env = AppEnvironment.shared
        let tEnv = CFAbsoluteTimeGetCurrent()
        BackgroundTasks.register()
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        // Nothing talks to Telegram before a library is set up (D-008); sign-in starts TDLib itself.
        if Prefs.onboardingComplete, env.usesTelegram { env.td.start() }
        let tEnd = CFAbsoluteTimeGetCurrent()
        AppDiagnostics.install()
        appLog(AppMemory.deviceSummary())
        appLog(String(format: "Startup: didFinishLaunching %.0f ms (env=%.0f ms, sinceProcess=%.0f ms)",
                      (tEnd - t0) * 1000, (tEnv - t0) * 1000, (tEnd - Self.processStart) * 1000))
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        appLog("App: willTerminate (footprint \(AppMemory.footprintMB()) MB, thermal \(AppMemory.thermalStateName()))")
    }

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundUploadSession.shared.registerSystemCompletionHandler(identifier: identifier, handler: completionHandler)
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        let before = AppMemory.footprintMB()
        AppEnvironment.shared.media.trimMemory()
        ThumbnailPipeline.shared.clearMemory()
        SemanticSearchService.shared.trimMemory()
        let after = AppMemory.footprintMB()
        let activity = BackupActivity.shared
        let state = activity.isRunning ? "running (lanes=\(activity.diagnosticLanes), \(activity.done)/\(activity.total))" : "idle"
        AppLog.shared.warn("Memory warning: footprint \(before) -> \(after) MB, thermal \(AppMemory.thermalStateName()), backup \(state)")
    }
}

@main
struct LelvoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase
    /// True for this process launch only, so the opening plays on a cold launch and never on a return from the background.
    @State private var launching = !UITestSupport.isRunning
    @State private var loggedFirstAppear = false
    /// True on cold launch and after `.background`, so quick `.inactive -> .active` bounces (Face ID,
    /// Control Center, Task Switcher peek) don't re-run relink, search indexing, and Drive catch-up every 2s.
    @State private var needsForegroundRefresh = true

    init() {
        // iOS keeps Keychain items across Delete App + reinstall, while UserDefaults is wiped.
        // Run before anything else (even before didFinishLaunching) so no service sees stale tokens.
        // Never wipes on an in-place upgrade (where onboardingComplete or introDone is already set).
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Prefs.Key.installedMarker) {
            if !defaults.bool(forKey: Prefs.Key.onboardingComplete) && !defaults.bool(forKey: Prefs.Key.introDone) {
                KeychainStore.wipe()
            }
            defaults.set(true, forKey: Prefs.Key.installedMarker)
        }
        UITestSupport.prepareIfNeeded()
        #if DEBUG
        ScrollBenchmark.runIfRequested()
        QAHooks.runIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                // Debug only: the live Drive check (phase-3-drive.md, 3.4) or clean Plus paywall capture.
                if ProcessInfo.processInfo.arguments.contains("-driveConformance") {
                    DriveConformanceView()
                } else if ProcessInfo.processInfo.arguments.contains("-showPlusPaywall") {
                    NavigationStack { PlusPaywallView(context: nil, isModal: false) }
                } else {
                    RootView()
                }
                #else
                RootView()
                #endif
            }
                .id(model.sessionId)
                .environmentObject(model)
                .environmentObject(BackupActivity.shared)
                .lockedFolderPrivacyCover()
                .launchOverlay(isLaunching: $launching)
                .onAppear {
                    guard !loggedFirstAppear else { return }
                    loggedFirstAppear = true
                    appLog(String(format: "Startup: first view appear %.0f ms since process start",
                                  (CFAbsoluteTimeGetCurrent() - AppDelegate.processStart) * 1000))
                }
        }
        .onChange(of: scenePhase) { _, phase in
            let env = AppEnvironment.shared
            switch phase {
            case .active:
                LockedFolderStore.shared.noteBecameActive()
                if model.onboardingComplete { TrashSync.shared.startForegroundPolling() }
                guard needsForegroundRefresh else { return }
                needsForegroundRefresh = false
                if PlusStore.offered { PlusStore.shared.refreshEntitlement() }
                // On-device search, places, documents, and memory scoring work offline even without backup connected.
                // Skip starting it right away when auto-backup is about to run so we don't scan 20k+ PHAssets twice
                // on launch; AutoStart starts search indexing if nothing needs backing up, and BackupEngine starts it
                // once a backup run finishes.
                let willAutoBackup = model.onboardingComplete && Prefs.autoBackup && !Prefs.backupPaused && !env.library.hasPendingRestore
                if PhotoLibraryService.hasAccess, !willAutoBackup { env.search.indexInForeground() }
                Task.detached(priority: .utility) { HandOffFiles.shared.clearLeftoversOnce() }
                guard model.onboardingComplete else { return }
                if env.usesTelegram { env.td.start() }
                Task { await env.enforceCacheLimits() }
                Task.detached(priority: .utility) {
                    await TrashSync.shared.onOpen()
                    // Also when that stopped early (offline, a FLOOD_WAIT): changes waiting from last time still go.
                    await MetaSync.shared.send()
                }
                TrashSync.shared.startForegroundPolling()
                if env.library.hasPendingRestore {
                    env.library.resumeRestoreInBackground()
                }
                Task.detached(priority: .utility) {
                    guard env.library.needsRepairScan, (try? await env.waitForStorage(timeout: 30)) != nil else { return }
                    _ = try? await env.library.scan(full: true)
                }
                #if DEBUG
                CloudReadCheck.runIfRequested()
                if ProcessInfo.processInfo.arguments.contains("-clearCacheTest") {
                    Task.detached {
                        try? await env.waitForStorage(timeout: 30)
                        let before = env.media.cacheUsage
                        appLog("Clear test: before \(Format.bytes(before.total)) (thumbnails \(Format.bytes(before.thumbnails)), viewed \(Format.bytes(before.originals)), Telegram \(Format.bytes(before.telegram)))")
                        await env.media.clearCaches()
                    }
                }
                #endif
                // A backup iOS paused in the background goes on now that Lelvo is open again.
                if !env.library.hasPendingRestore {
                    ContinuedBackup.resumeIfPending()
                    // Automatic backup: start on open so new photos go up without a tap.
                    if Prefs.autoBackup, !Prefs.backupPaused { AutoStart.onOpen() }
                }
                // Cheap no-op unless restored items are still unlinked (e.g. right after a reinstall).
                Task.detached(priority: .userInitiated) { env.engine.relinkRestoredItems() }
            case .inactive:
                // Don't lock here: Control Center and the app switcher fire `.inactive` and would
                // force Face ID on every peek (Ente/Google wait for real background + grace).
                TrashSync.shared.stopForegroundPolling()
            case .background:
                needsForegroundRefresh = true
                let beforeTrim = AppMemory.footprintMB()
                // Proactively drop decoded thumbnail caches on backgrounding so iOS keeps Lelvo alive instead of
                // Jetsam-killing it; disk cache and PhotoKit refill visible tiles in milliseconds on return.
                ThumbnailPipeline.shared.clearMemory()
                env.media.trimMemory()
                SemanticSearchService.shared.stopIndexing()
                SemanticSearchService.shared.trimMemory()
                env.photos.gridImages.stopCachingImagesForAllAssets()
                appLog("App: entered background (footprint \(beforeTrim) -> \(AppMemory.footprintMB()) MB, thermal \(AppMemory.thermalStateName()))")
                TrashSync.shared.stopForegroundPolling()
                LockedFolderStore.shared.noteEnteredBackground()
                Task.detached(priority: .userInitiated) { await TrashSync.shared.send(); await MetaSync.shared.send() }
                env.search.stopForeground()
                env.originalsCache.flush()
                env.thumbnailCache.flush()
                if model.onboardingComplete {
                    BackgroundTasks.scheduleAll()
                    // SQLite count off the main thread; books the stuck reminder from what is still waiting.
                    if BackupNotifications.allowed {
                        Task.detached(priority: .utility) {
                            let counts = (try? env.store.counts()) ?? [:]
                            await BackupNotifications.bookReminder(waiting: (counts[.queued] ?? 0) + (counts[.uploading] ?? 0))
                        }
                    }
                }
            default: break
            }
        }
    }
}

#if DEBUG
/// Diagnostic (launch argument `-verifyCloudReads`): reads the first and last 64 KB of every backed-up
/// video through the player's code path and logs which ones can't be read.
enum CloudReadCheck {
    private static var started = false

    @MainActor static func runIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-verifyCloudReads") || args.contains("-verifyCloudReadsName"), !started else { return }
        started = true
        Task.detached(priority: .utility) {
            let env = AppEnvironment.shared
            try? await env.waitForStorage(timeout: 60)
            // Optional `-verifyCloudReadsName <filename>` limits the check to one file.
            let args = ProcessInfo.processInfo.arguments
            let only = args.firstIndex(of: "-verifyCloudReadsName").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
            let videos = ((try? env.store.items(status: .backedUp)) ?? [])
                .filter { $0.kind == .video && $0.isViewableFromCloud && (only == nil || $0.filename == only) }
            appLog("Cloud read check: \(videos.count) videos")
            var failed = 0
            for item in videos {
                do {
                    let size = try await env.reader.plaintextSize(item, role: "o")
                    let head = try await env.reader.read(item, role: "o", range: 0..<min(size, 65536), streaming: true)
                    let tail = try await env.reader.read(item, role: "o", range: max(0, size - 65536)..<size, streaming: true)
                    if head.isEmpty || tail.isEmpty { throw MediaReader.ReadError.missing }
                    if item.hasStreamingCopy {
                        // What the preloader fetches for a fast version, timed (new ones use 256 KiB chunks).
                        let t = Date()
                        let start = try await env.reader.read(item, role: "sp", range: 0..<(512 << 10), streaming: true)
                        if start.isEmpty { throw MediaReader.ReadError.missing }
                        appLog(String(format: "Cloud read check: %@ fast version start in %.2f s", item.filename, Date().timeIntervalSince(t)))
                    }
                    if args.contains("-verifyCloudReadsFull") {
                        // Sequential 1 MB reads like the player, timing the slow ones.
                        let started = Date()
                        var offset: Int64 = 0
                        while offset < size {
                            let t = Date()
                            let chunk = try await env.reader.read(item, role: "o", range: offset..<min(size, offset + (1 << 20)), streaming: true)
                            if chunk.isEmpty { throw MediaReader.ReadError.missing }
                            let dt = Date().timeIntervalSince(t)
                            if dt > 1 { appLog(String(format: "Cloud read check: %@ slice at %lld took %.1f s", item.filename, offset, dt)) }
                            offset += Int64(chunk.count)
                        }
                        let total = Date().timeIntervalSince(started)
                        appLog(String(format: "Cloud read check: %@ read fully in %.1f s (%.1f MB/s)", item.filename, total, Double(size) / 1_048_576 / max(total, 0.01)))
                    }
                } catch {
                    failed += 1
                    AppLog.shared.error("Cloud read check: \(item.filename) failed: \(error.localizedDescription)")
                }
            }
            appLog("Cloud read check finished: \(videos.count - failed) OK, \(failed) failed")
        }
    }
}
#endif
