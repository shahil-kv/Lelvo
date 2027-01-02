import Foundation
import LelvoCore
import Photos
#if os(iOS)
import BackgroundTasks
import UIKit

/// BGProcessingTask for overnight catch-up, BGAppRefreshTask for index sync, and (iOS 26+)
/// BGContinuedProcessingTask so a user-started backup keeps running with system progress UI.
enum BackgroundTasks {
    static let processingId = "app.lelvo.ios.backup.processing"
    static let refreshId = "app.lelvo.ios.index.refresh"
    static let continuedId = "app.lelvo.ios.backup.continued"

    /// Must run before the app finishes launching.
    static func register() {
        // Once per process, before any run: count the runs the last process didn't live to record.
        let killed = Prefs.recordKilledRuns()
        if killed > 0 { appLog("Backup runs ended with the last process: \(killed)") }
        let scheduler = BGTaskScheduler.shared
        scheduler.register(forTaskWithIdentifier: processingId, using: nil) { task in
            guard let task = task as? BGProcessingTask else { return }
            handleProcessing(task)
        }
        scheduler.register(forTaskWithIdentifier: refreshId, using: nil) { task in
            guard let task = task as? BGAppRefreshTask else { return }
            handleRefresh(task)
        }
    }

    /// Continued-processing tasks are registered just before their first submission (per Apple's guidance).
    @MainActor private static var continuedRegistered = false

    #if !targetEnvironment(macCatalyst)
    @available(iOS 26.0, *)
    @MainActor static func registerContinuedIfNeeded() {
        guard !continuedRegistered else { return }
        continuedRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: continuedId, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
            ContinuedBackup.handle(task)
        }
    }
    #endif

    static func scheduleAll() {
        scheduleProcessing()
        scheduleRefresh()
    }

    static func scheduleProcessing() {
        // Counting reads SQLite, so it stays off the main thread (this is called when the app goes to the background).
        Task.detached(priority: .utility) {
            let waiting = AppEnvironment.shared.engine.readyCount() > 0
            // Don't schedule background wakes when automatic backup is off and nothing is queued.
            guard Prefs.autoBackup || waiting else { return }
            let request = BGProcessingTaskRequest(identifier: processingId)
            request.requiresExternalPower = Prefs.chargingOnly
            request.requiresNetworkConnectivity = true
            // As soon as iOS likes while photos wait, otherwise once an hour.
            request.earliestBeginDate = waiting ? nil : Date().addingTimeInterval(60 * 60)
            do { try BGTaskScheduler.shared.submit(request) } catch { AppLog.shared.warn("Scheduling processing task failed: \(error)") }
        }
    }

    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshId)
        // iOS decides when it really runs; asking often costs nothing and it favours apps people open.
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        do { try BGTaskScheduler.shared.submit(request) } catch { AppLog.shared.warn("Scheduling refresh task failed: \(error)") }
    }

    private static func handleProcessing(_ task: BGProcessingTask) {
        // Submitted now as well as after the run: if iOS ends the process at expiry, the next one is still booked.
        scheduleProcessing()
        let flag = CancelFlag()
        task.expirationHandler = {
            flag.cancel()
            AppEnvironment.shared.engine.cancelCurrentRun()
        }
        Task {
            let summary = await processingWork(isCancelled: { flag.isCancelled })
            // After the run, so the schedule knows whether photos are still waiting.
            scheduleProcessing()
            task.setTaskCompleted(success: summary.error == nil)
        }
    }

    /// The long overnight run. Also used by the Background lab (Debug).
    @discardableResult
    static func processingWork(isCancelled: @escaping @Sendable () -> Bool) async -> BackupEngine.Summary {
        let env = AppEnvironment.shared
        guard env.isConfigured, !Prefs.backupPaused, (Prefs.autoBackup || env.engine.readyCount() > 0) else {
            return BackupEngine.Summary()
        }
        let started = Date()
        Prefs.markRunStarted(.processing, at: started)
        let summary = await env.engine.run(isCancelled: isCancelled)
        recordRun(.processing, started: started, summary: summary)
        // Awaited, so the notification is posted before the task tells iOS it's done and the app is suspended.
        await BackupNotifications.afterRun(startedAt: started, summary: summary)
        // Reading photos for search is only worth the battery on the charger.
        if Device.isCharging { await env.search.index(isCancelled: isCancelled) }
        return summary
    }

    private static func handleRefresh(_ task: BGAppRefreshTask) {
        scheduleRefresh()
        let flag = CancelFlag()
        task.expirationHandler = {
            flag.cancel()
            AppEnvironment.shared.engine.cancelCurrentRun()
        }
        Task {
            // iOS gives a refresh task about 30 s: stop uploading at 22 s so the bookkeeping finishes first.
            await refreshWork(deadline: Date().addingTimeInterval(22), isCancelled: { flag.isCancelled })
            task.setTaskCompleted(success: true)
        }
    }

    /// The short background run: photos and small videos. Also used by the Background lab (Debug).
    static func refreshWork(deadline: Date, isCancelled: @escaping @Sendable () -> Bool) async {
        let env = AppEnvironment.shared
        guard env.isConfigured, (try? await env.waitForStorage(timeout: 10)) != nil else { return }
        if Prefs.autoBackup, !Prefs.backupPaused {
            let started = Date()
            Prefs.markRunStarted(.refresh, at: started)
            // The engine scans the channel itself before it uploads.
            let summary = await env.engine.run(deadline: deadline, shortRun: true, isCancelled: isCancelled)
            recordRun(.refresh, started: started, summary: summary)
            await BackupNotifications.afterRun(startedAt: started, summary: summary)
        } else {
            _ = try? await env.library.scan(full: false)
        }
        await env.enforceCacheLimits()
    }
}

#else

/// macOS has no BGTaskScheduler and no background time limit. While Lelvo is open (window closed too), new photos are
/// backed up about a minute after Photos reports them, and a system-scheduled activity catches up every hour (the
/// engine still applies Wi-Fi only and charging only).
enum BackgroundTasks {
    private static let scheduler: NSBackgroundActivityScheduler = {
        let s = NSBackgroundActivityScheduler(identifier: "app.lelvo.mac.hourly")
        s.repeats = true
        s.interval = 60 * 60
        s.tolerance = 10 * 60
        s.qualityOfService = .utility
        return s
    }()
    private nonisolated(unsafe) static var scheduled = false
    private static let newPhotos = NewPhotosWatcher()

    static func register() {
        let killed = Prefs.recordKilledRuns()
        if killed > 0 { appLog("Backup runs ended with the last process: \(killed)") }
    }

    static func scheduleAll() {
        // Re-try registering the Photos observer whenever called (Photos permission may have been granted after launch).
        newPhotos.start()
        guard !scheduled else { return }
        scheduled = true
        scheduler.schedule { completion in
            Task {
                await catchUp(isCancelled: { scheduler.shouldDefer })
                let env = AppEnvironment.shared
                if Device.isCharging { await env.search.index(isCancelled: { scheduler.shouldDefer || !Device.isCharging }) }
                await env.enforceCacheLimits()
                completion(.finished)
            }
        }
    }

    /// Follows the channel, then uploads what is waiting when automatic backup is on.
    static func catchUp(isCancelled: @escaping @Sendable () -> Bool) async {
        let env = AppEnvironment.shared
        guard env.isConfigured, (try? await env.waitForStorage(timeout: 20)) != nil else { return }
        _ = try? await env.library.scan(full: false)
        guard Prefs.autoBackup, !Prefs.backupPaused, !env.engine.isRunning else { return }
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Backing up photos")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let started = Date()
        Prefs.markRunStarted(.processing, at: started)
        let summary = await env.engine.run(isCancelled: isCancelled)
        recordRun(.processing, started: started, summary: summary)
    }
}

/// Photos tells Lelvo about changes while it runs. Edits and favourites change the library too, so a change only
/// starts a backup when it queued something; changes within a minute are taken together.
private final class NewPhotosWatcher: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var registered = false
    private var pending: Task<Void, Never>?

    func start() {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let first = lock.withLock { () -> Bool in
            defer { registered = true }
            return !registered
        }
        // Off the main thread: registering opens the photo library via photolibraryd, which can stall
        // applicationDidFinishLaunching for 15+ s on a cold daemon.
        if first {
            Task.detached(priority: .utility) { PHPhotoLibrary.shared().register(self) }
        }
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        guard Prefs.autoBackup, !Prefs.backupPaused else { return }
        lock.withLock {
            pending?.cancel()
            pending = Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                let env = AppEnvironment.shared
                guard env.isConfigured, !env.engine.isRunning else { return }
                let fresh = env.engine.queueNewPhotos()
                guard fresh > 0 || env.engine.readyCount() > 0 else { return }
                appLog("New photos on the Mac: \(fresh) queued")
                await BackgroundTasks.catchUp(isCancelled: { false })
            }
        }
    }
}
#endif

/// Remembers a finished run (counts only) and writes one log line for it.
func recordRun(_ source: RunSource, started: Date, summary: BackupEngine.Summary) {
    Prefs.markRunEnded(source, at: started)
    let seconds = Date().timeIntervalSince(started)
    Prefs.record(RunRecord(source: source, startedAt: started, seconds: seconds,
                           uploaded: summary.uploaded, remaining: summary.remaining))
    appLog(String(format: "Run (%@): %.0f s, uploaded %d, %d waiting", source.rawValue, seconds, summary.uploaded, summary.remaining))
    // Any run that uploaded, in the app too, starts the stuck reminder's back-off again.
    if summary.uploaded > 0 {
        Prefs.defaults.set(0, forKey: Prefs.Key.remindersSent)
        Prefs.defaults.removeObject(forKey: Prefs.Key.reminderDueAt)
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

/// What a continued-processing backup last reported, for the log line when iOS ends it: iOS ends these tasks when their
/// progress stands still, and some ended after only ~30 s.
final class ProgressNote: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = -1
    private var movedAt = Date()
    private var doing = "starting"

    func report(_ completed: Int64, doing now: String) {
        lock.withLock {
            if completed != value { value = completed; movedAt = Date() }
            doing = now
        }
    }

    var summary: String {
        lock.withLock { String(format: "progress last moved %.0f s before, %@", Date().timeIntervalSince(movedAt), doing) }
    }
}

/// User-started "Back up now". On iOS 26+ it runs as a continued-processing task with progress in the
/// system UI; earlier versions run while the app is open (uploads still finish in the background).
#if os(iOS) && !targetEnvironment(macCatalyst)
/// Thread-safe "Lelvo is on screen", kept up to date from the app's lifecycle notifications.
final class ActiveFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var observing = false

    var value: Bool { lock.withLock { active } }

    @MainActor func observe() {
        guard !lock.withLock({ observing }) else { return }
        lock.withLock {
            observing = true
            active = UIApplication.shared.applicationState == .active
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in self?.set(true) }
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in self?.set(false) }
    }

    private func set(_ v: Bool) { lock.withLock { active = v } }
}

#endif

#if os(iOS)
/// Starts a backup when Lelvo opens and there is something to send. Each start shows an iOS progress indicator, so it
/// stays quiet when nothing is new and doesn't repeat for short visits.
enum AutoStart {
    @MainActor private static var lastStart = Date.distantPast
    /// A look is already running. Opening twice in that moment must not start two backups.
    @MainActor private static var looking = false

    @MainActor static func onOpen() {
        guard Prefs.autoBackup, !Prefs.backupPaused else { return }
        let activity = BackupActivity.shared
        let env = AppEnvironment.shared
        // A run iOS suspended in the background still says "Backing up" and blocks every start. Stop it, then look again.
        if env.engine.isRunning, !looking {
            looking = true
            Task {
                let free = await env.engine.stopFrozenRun()
                looking = false
                if free, Prefs.autoBackup, !Prefs.backupPaused { onOpen() }
            }
            return
        }
        guard env.isConfigured, !activity.isRunning, !activity.isStarting, !env.engine.isRunning,
              ContinuedBackup.foregroundTask == nil, !looking,
              Date().timeIntervalSince(lastStart) > 5 * 60,
              env.engine.blocker() == nil else {
            if !activity.isRunning, !activity.isStarting, !env.engine.isRunning, PhotoLibraryService.hasAccess {
                env.search.indexInForeground()
            }
            return
        }
        looking = true
        Task.detached(priority: .utility) {
            // Photos' change history: cheap when nothing changed, unlike reading the whole library.
            let fresh = env.engine.queueNewPhotos()
            let waiting = env.engine.readyCount()
            // Only a real start counts toward the 5 minutes. An open that finds nothing used to start the wait anyway,
            // so a video a short Camera run left behind (those runs skip videos) waited for a manual Back up.
            guard waiting > 0 else {
                await MainActor.run { looking = false }
                appLog("Auto-start on open: nothing new")
                if PhotoLibraryService.hasAccess { env.search.indexInForeground() }
                return
            }
            appLog("Auto-start on open: \(fresh) new photos, \(waiting) waiting")
            await MainActor.run {
                looking = false
                guard Prefs.autoBackup, !Prefs.backupPaused else { return }
                lastStart = Date()
                ContinuedBackup.start(everything: true)
            }
        }
    }
}
#endif

enum ContinuedBackup {
    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// Whether Lelvo is on screen, readable from iOS's background callbacks (which don't run on the main thread).
    private static let appActive = ActiveFlag()
    #endif
    @MainActor static var foregroundTask: Task<Void, Never>?
    /// A user-started backup that iOS ended before it finished; resumed when Lelvo is next on screen.
    @MainActor private static var resumePending = false
    /// A second-copy run that iOS ended before it finished; resumed when Lelvo is next on screen.
    @MainActor private static var resumeSecondCopyPending = false
    /// True while a foreground or continued task is already running Step 2 inline, so `BackupEngine` doesn't spawn a second one.
    @MainActor static var handlesSecondCopyInline = false
    /// What the next submitted `BGContinuedProcessingTask` should run.
    private enum PendingMode { case primary(includeNew: Bool), secondCopy(userStarted: Bool) }
    @MainActor private static var pendingMode: PendingMode = .primary(includeNew: false)
    /// iOS started the task asked for by the last `start`.
    private static let continuedLock = NSLock()
    private static var _continuedTaskBegan = false
    private static var continuedTaskBegan: Bool {
        get { continuedLock.withLock { _continuedTaskBegan } }
        set { continuedLock.withLock { _continuedTaskBegan = newValue } }
    }

    /// Called when Lelvo comes to the front (and after iOS ends a backup): starts the unfinished one again.
    @MainActor
    static func resumeIfPending() {
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active else { return }
        #endif
        if resumePending, !Prefs.backupPaused {
            resumePending = false
            appLog("Resuming the backup that iOS paused")
            start(everything: includeNew)
            return
        }
        if resumeSecondCopyPending, !MultiCopyService.shared.isPausedByUser, MultiCopyService.shared.hasActiveSecondCopy {
            resumeSecondCopyPending = false
            appLog("Resuming second-copy mirroring that iOS paused")
            startSecondCopy(userStarted: false)
        }
    }
    /// Whether the run started by `start` also queues every photo not yet in the cloud.
    private nonisolated(unsafe) static var includeNew = false

    /// `everything`: "Back up now" (all photos not in the cloud). Otherwise only already-queued items
    /// (photos chosen with Back up, retries) are uploaded.
    @MainActor
    static func start(everything: Bool = false) {
        // Already on its way. A second request is what used to make the second tap "work": iOS refused it, and the fallback
        // ran the backup in the app.
        let activity = BackupActivity.shared
        guard !activity.isRunning, !activity.isStarting else { return }
        // If the user previously tapped Pause while both primary & second copy were running, resuming backup
        // resumes parallel second-copy mirroring cleanly too.
        MultiCopyService.shared.resumeForPrimaryBackup()
        activity.isStarting = true
        Task { @MainActor in
            // Every path clears this; never leave the button stuck if one doesn't.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            activity.isStarting = false
        }
        includeNew = everything
        pendingMode = .primary(includeNew: everything)
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            BackgroundTasks.registerContinuedIfNeeded()
            appActive.observe()
            let request = BGContinuedProcessingTaskRequest(identifier: BackgroundTasks.continuedId,
                                                           title: "Backing up to \(StorageWords.current.name)",
                                                           subtitle: "Preparing…")
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
                appLog("Submitted continued-processing backup")
                continuedTaskBegan = false
                // iOS can accept the request and never run it, which left "Back up now" doing nothing.
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !continuedTaskBegan, foregroundTask == nil, !AppEnvironment.shared.engine.isRunning else { return }
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: BackgroundTasks.continuedId)
                    AppLog.shared.warn("iOS didn't start the continued-processing backup; running in app")
                    runInForeground()
                }
                return
            } catch {
                AppLog.shared.warn("Continued processing unavailable (\(error.localizedDescription)); running in app")
            }
        }
        #endif
        runInForeground()
    }

    /// Starts Step 2 (copying to the secondary cloud) with the same iOS 26 `BGContinuedProcessingTask`
    /// (Dynamic Island / Lock Screen Live Activity + background continuity) as primary backup.
    @MainActor
    static func startSecondCopy(userStarted: Bool = true) {
        let mc = MultiCopyService.shared
        guard mc.hasActiveSecondCopy, !mc.isRepairing, !mc.isStartingCopy else { return }
        guard !BackupActivity.shared.isRunning, !BackupActivity.shared.isStarting else { return }
        if !userStarted && mc.isPausedByUser { return }
        mc.markStartingCopy(true)
        Task { @MainActor in
            // Safety fallback: never leave the button stuck if iOS refuses the task unexpectedly.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !MultiCopyService.shared.isRepairing && !MultiCopyService.shared.isAuditing {
                MultiCopyService.shared.markStartingCopy(false)
            }
        }
        pendingMode = .secondCopy(userStarted: userStarted)
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            BackgroundTasks.registerContinuedIfNeeded()
            appActive.observe()
            let targetName = mc.secondaryProviderName
            let request = BGContinuedProcessingTaskRequest(identifier: BackgroundTasks.continuedId,
                                                           title: "Copying to \(targetName)",
                                                           subtitle: "Preparing…")
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
                appLog("Submitted continued-processing second copy")
                continuedTaskBegan = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !continuedTaskBegan, foregroundTask == nil, !MultiCopyService.shared.isRepairing else { return }
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: BackgroundTasks.continuedId)
                    AppLog.shared.warn("iOS didn't start continued-processing second copy; running in app")
                    runSecondCopyInForeground(userStarted: userStarted)
                }
                return
            } catch {
                AppLog.shared.warn("Continued processing unavailable for second copy (\(error.localizedDescription)); running in app")
            }
        }
        #endif
        runSecondCopyInForeground(userStarted: userStarted)
    }

    @MainActor
    static func runInForeground() {
        guard foregroundTask == nil else { return }
        foregroundTask = Task {
            handlesSecondCopyInline = true
            defer { handlesSecondCopyInline = false }
            let flag = CancelFlag()
            #if os(iOS)
            let bg = UIApplication.shared.beginBackgroundTask(withName: "Backup") {
                flag.cancel()
                AppEnvironment.shared.engine.cancelCurrentRun()
                Task { @MainActor in MultiCopyService.shared.stopMirroring(userInitiated: false) }
            }
            let started = Date()
            Prefs.markRunStarted(.app, at: started)
            let summary = await AppEnvironment.shared.engine.run(userStarted: true, includeNew: includeNew, isCancelled: { flag.isCancelled })
            recordRun(.app, started: started, summary: summary)
            if summary.remaining > 0 { BackgroundTasks.scheduleAll() }
            if flag.isCancelled, !Prefs.backupPaused, summary.remaining > 0 {
                resumePending = true
                resumeIfPending()
            }
            if !flag.isCancelled, summary.error == nil {
                await MultiCopyService.shared.awaitCurrentMirrorIfRunning()
                if !flag.isCancelled, summary.uploaded > 0, MultiCopyService.shared.shouldAutoMirrorNow {
                    _ = await MultiCopyService.shared.runMirrorSession(userStarted: false, isCancelled: { flag.isCancelled })
                }
            }
            UIApplication.shared.endBackgroundTask(bg)
            #else
            // Keeps App Nap and idle sleep from throttling a long upload while the window is in the background.
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                 reason: "Backing up to \(StorageWords.current.name)")
            let started = Date()
            let summary = await AppEnvironment.shared.engine.run(userStarted: true, includeNew: includeNew, isCancelled: { flag.isCancelled })
            recordRun(.app, started: started, summary: summary)
            if !flag.isCancelled, summary.error == nil {
                await MultiCopyService.shared.awaitCurrentMirrorIfRunning()
                if !flag.isCancelled, summary.uploaded > 0, MultiCopyService.shared.shouldAutoMirrorNow {
                    _ = await MultiCopyService.shared.runMirrorSession(userStarted: false, isCancelled: { flag.isCancelled })
                }
            }
            ProcessInfo.processInfo.endActivity(activity)
            #endif
            foregroundTask = nil
        }
    }

    @MainActor
    static func runSecondCopyInForeground(userStarted: Bool) {
        guard foregroundTask == nil else { return }
        foregroundTask = Task {
            let flag = CancelFlag()
            #if os(iOS)
            let bg = UIApplication.shared.beginBackgroundTask(withName: "SecondCopy") {
                flag.cancel()
                Task { @MainActor in MultiCopyService.shared.stopMirroring(userInitiated: false) }
            }
            _ = await MultiCopyService.shared.runMirrorSession(userStarted: userStarted, isCancelled: { flag.isCancelled })
            UIApplication.shared.endBackgroundTask(bg)
            #else
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                 reason: "Copying to \(MultiCopyService.shared.secondaryProviderName)")
            _ = await MultiCopyService.shared.runMirrorSession(userStarted: userStarted, isCancelled: { flag.isCancelled })
            ProcessInfo.processInfo.endActivity(activity)
            #endif
            foregroundTask = nil
        }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    @available(iOS 26.0, *)
    static func handle(_ task: BGContinuedProcessingTask) {
        continuedTaskBegan = true
        let flag = CancelFlag()
        let started = Date()
        let note = ProgressNote()
        task.expirationHandler = {
            let p = ProcessInfo.processInfo
            appLog(String(format: "iOS ended the continued-processing backup after %.0f s (app %@, thermal %d, low power %@; %@)",
                          Date().timeIntervalSince(started), appActive.value ? "on screen" : "in background",
                          p.thermalState.rawValue, p.isLowPowerModeEnabled ? "on" : "off", note.summary))
            flag.cancel()
            AppEnvironment.shared.engine.cancelCurrentRun()
            Task { @MainActor in MultiCopyService.shared.stopMirroring(userInitiated: false) }
            task.updateTitle("Backup paused", subtitle: "Open Lelvo to continue")
        }
        task.progress.totalUnitCount = ContinuedTaskProgress.unitsPerItem
        // iOS ends a continued-processing task whose progress stops moving. Report sub-percent upload bytes
        // (10,000 units per item) and creep slowly during file prep (export, hashing, encryption) so progress
        // stays monotonic on every tick instead of freezing during big videos or preparation.
        let ticker = Task { @MainActor in
            var tracker = ContinuedTaskProgress()
            var lastTitle = ""
            var lastSubtitle = ""
            var trackingSecondCopy = false
            while !Task.isCancelled {
                let a = BackupActivity.shared
                let mc = MultiCopyService.shared
                if a.isRunning || a.isStarting {
                    if trackingSecondCopy {
                        trackingSecondCopy = false
                        tracker = ContinuedTaskProgress()
                    }
                    let inFlight = a.lanes.values.reduce(0.0) { $0 + ($1.total > 0 ? Double($1.sent) / Double($1.total) : 0) }
                    let step = tracker.advance(done: a.done, total: a.total, inFlightFraction: inFlight,
                                               active: a.isRunning || a.isStarting || !a.lanes.isEmpty)
                    if task.progress.totalUnitCount != step.total { task.progress.totalUnitCount = step.total }
                    if task.progress.completedUnitCount != step.completed { task.progress.completedUnitCount = step.completed }
                    let doing = a.lanes.isEmpty ? (a.message ?? "no upload running")
                        : a.lanes.values.map { $0.sent > 0 ? "uploading" : "preparing a file" }.sorted().joined(separator: " + ")
                    note.report(step.completed, doing: doing)
                    if a.total > 0 {
                        let title = "Backing up to \(StorageWords.current.name)"
                        let subtitle = ContinuedTaskProgress.runningSubtitle(
                            done: a.done,
                            total: a.total,
                            failed: a.failed,
                            shortTimeLeft: a.shortOverallTimeLeft,
                            notice: a.notice
                        )
                        if title != lastTitle || subtitle != lastSubtitle {
                            lastTitle = title
                            lastSubtitle = subtitle
                            task.updateTitle(title, subtitle: subtitle)
                        }
                    }
                } else if mc.isRepairing || mc.isStartingCopy || mc.isAuditing {
                    if !trackingSecondCopy {
                        trackingSecondCopy = true
                        tracker = ContinuedTaskProgress()
                    }
                    let inFlight = mc.lanes.values.reduce(0.0) { $0 + ($1.total > 0 ? Double($1.sent) / Double($1.total) : 0) }
                    let step = tracker.advance(done: mc.displayDone, total: mc.displayTotal, inFlightFraction: inFlight,
                                               active: mc.isRepairing || mc.isStartingCopy || mc.isAuditing || !mc.lanes.isEmpty)
                    if task.progress.totalUnitCount != step.total { task.progress.totalUnitCount = step.total }
                    if task.progress.completedUnitCount != step.completed { task.progress.completedUnitCount = step.completed }
                    let doing = mc.lanes.isEmpty ? "checking copies"
                        : mc.lanes.values.map { $0.sent > 0 ? "copying" : "downloading" }.sorted().joined(separator: " + ")
                    note.report(step.completed, doing: doing)
                    let title = "Copying to \(mc.secondaryProviderName)"
                    let subtitle = mc.displayTotal > 0
                        ? ContinuedTaskProgress.runningSubtitle(
                            done: mc.displayDone,
                            total: mc.displayTotal,
                            failed: mc.failedInRun,
                            shortTimeLeft: mc.shortOverallTimeLeft,
                            notice: mc.notice
                        )
                        : "Checking copies…"
                    if title != lastTitle || subtitle != lastSubtitle {
                        lastTitle = title
                        lastSubtitle = subtitle
                        task.updateTitle(title, subtitle: subtitle)
                    }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        Prefs.markRunStarted(.continued, at: started)
        Task {
            let mode = await MainActor.run { pendingMode }
            switch mode {
            case .primary(let includeNew):
                await MainActor.run { handlesSecondCopyInline = true }
                let summary = await AppEnvironment.shared.engine.run(userStarted: true, includeNew: includeNew, isCancelled: { flag.isCancelled })
                recordRun(.continued, started: started, summary: summary)
                await MultiCopyService.shared.awaitCurrentMirrorIfRunning()
                var secondCopyResult: (copied: Int, remaining: Int, failed: Int, error: String?)?
                let shouldChain = await MainActor.run {
                    !flag.isCancelled && summary.error == nil && summary.uploaded > 0 && MultiCopyService.shared.shouldAutoMirrorNow
                }
                if shouldChain {
                    secondCopyResult = await MultiCopyService.shared.runMirrorSession(userStarted: false, isCancelled: { flag.isCancelled })
                }
                await MainActor.run { handlesSecondCopyInline = false }
                ticker.cancel()
                if let mcRes = secondCopyResult {
                    let target = await MainActor.run { MultiCopyService.shared.secondaryProviderName }
                    let banner = ContinuedTaskProgress.finishedBanner(
                        uploaded: mcRes.copied,
                        failed: mcRes.failed,
                        cancelled: flag.isCancelled,
                        fallbackSummary: mcRes.error ?? "Copied to \(target)."
                    )
                    task.updateTitle(banner.title, subtitle: banner.subtitle)
                    task.setTaskCompleted(success: mcRes.error == nil || flag.isCancelled)
                    if flag.isCancelled, mcRes.remaining > 0 {
                        await MainActor.run {
                            if !MultiCopyService.shared.isPausedByUser {
                                resumeSecondCopyPending = true
                                resumeIfPending()
                            }
                        }
                    }
                } else {
                    let banner = ContinuedTaskProgress.finishedBanner(
                        uploaded: summary.uploaded,
                        failed: summary.failed,
                        cancelled: flag.isCancelled,
                        fallbackSummary: summary.text
                    )
                    task.updateTitle(banner.title, subtitle: banner.subtitle)
                    task.setTaskCompleted(success: summary.error == nil || flag.isCancelled)
                    if flag.isCancelled, !Prefs.backupPaused, summary.remaining > 0 {
                        BackgroundTasks.scheduleAll()
                        await MainActor.run {
                            resumePending = true
                            resumeIfPending()
                        }
                    }
                }
            case .secondCopy(let userStarted):
                let mcRes = await MultiCopyService.shared.runMirrorSession(userStarted: userStarted, isCancelled: { flag.isCancelled })
                ticker.cancel()
                let target = await MainActor.run { MultiCopyService.shared.secondaryProviderName }
                let banner = ContinuedTaskProgress.finishedBanner(
                    uploaded: mcRes.copied,
                    failed: mcRes.failed,
                    cancelled: flag.isCancelled,
                    fallbackSummary: mcRes.error ?? "Copied to \(target)."
                )
                task.updateTitle(banner.title, subtitle: banner.subtitle)
                task.setTaskCompleted(success: mcRes.error == nil || flag.isCancelled)
                if flag.isCancelled, mcRes.remaining > 0 {
                    await MainActor.run {
                        if !MultiCopyService.shared.isPausedByUser {
                            resumeSecondCopyPending = true
                            resumeIfPending()
                        }
                    }
                }
            }
        }
    }
    #endif
}
