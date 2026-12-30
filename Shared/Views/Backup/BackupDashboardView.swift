import SwiftUI
import Photos
import AVKit
import LelvoCore

@MainActor
final class BackupStatsModel: ObservableObject {
    @Published var backedUp = 0
    @Published var pending = 0
    @Published var failed = 0
    @Published var cloudOnly = 0
    @Published var onDevice = 0
    /// True once the counts were read: before that, 0 photos means "not known yet", not "none".
    @Published var loaded = false
    @Published var notQueued = 0
    /// Everything "Back Up Now" would upload.
    @Published var left = 0
    /// Failed items a retry can help.
    @Published var retryable = 0
    @Published var missingFromCloud = 0
    /// The header and Retry wording for the failed items, from the shared rule (`BackupCounts`).
    var failureWords: BackupCounts {
        var c = BackupCounts()
        c.failed = failed; c.retryable = retryable; c.missingFromCloud = missingFromCloud
        return c
    }
    /// Photos here that the user deleted from the backup.
    @Published var removedFromBackup = 0
    /// Photos set aside as unreadable (ignore list).
    @Published var skipped = 0
    private var observers: [NSObjectProtocol] = []
    private var pendingRefresh: Task<Void, Never>?
    /// Cached PhotoKit snapshot so 2–5 s backup stat refreshes don't re-scan the whole Photos library.
    private var photoSnapshot: PhotoSnapshot?
    /// Bumped whenever `photoSnapshot` is invalidated so an in-flight refresh can't overwrite with stale data.
    private var photoSnapshotGeneration = 0

    private struct PhotoSnapshot: Sendable {
        let onDevice: Int
        let allIds: Set<String>
        let candidates: [String]
    }

    /// Snapshot of backup-filter prefs so unrelated UserDefaults writes (e.g. `lastBackupAt` ticks during backup)
    /// never throw away the 27k-photo `photoSnapshot` and trigger full PhotoKit scans mid-upload.
    private struct FilterPrefsKey: Equatable {
        let includeScreenshots: Bool
        let skipScreenRecordings: Bool
        let skipMessagingFolders: Bool
        let includeHidden: Bool
        let backupVideos: Bool
        let mediaFilter: Prefs.MediaFilter
        let albumMode: Prefs.AlbumMode
        let albumIds: Set<String>
        let dateFrom: Date?

        static var current: Self {
            Self(
                includeScreenshots: Prefs.includeScreenshots,
                skipScreenRecordings: Prefs.skipScreenRecordings,
                skipMessagingFolders: Prefs.skipMessagingFolders,
                includeHidden: Prefs.includeHidden,
                backupVideos: Prefs.backupVideos,
                mediaFilter: Prefs.mediaFilter,
                albumMode: Prefs.albumMode,
                albumIds: Prefs.albumIds,
                dateFrom: Prefs.dateFrom
            )
        }
    }

    private var lastFilterPrefs = FilterPrefsKey.current

    init() {
        observers.append(NotificationCenter.default.addObserver(forName: LibraryStore.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.scheduleRefresh() }
        })
        for name in [Notification.Name.photoLibraryChanged, PhotoAvailability.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.photoSnapshot = nil
                    self.photoSnapshotGeneration &+= 1
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let now = FilterPrefsKey.current
                guard now != self.lastFilterPrefs else { return }
                self.lastFilterPrefs = now
                self.photoSnapshot = nil
                self.photoSnapshotGeneration &+= 1
            }
        })
    }

    /// The store changes constantly during a backup; recount at most every 2 s, or every 5–10 s on large libraries.
    func scheduleRefresh() {
        guard pendingRefresh == nil else { return }
        let running = BackupActivity.shared.isRunning
        let seconds: UInt64 = lastTotal > 10_000 ? (running ? 10 : 5) : (running ? 3 : 2)
        pendingRefresh = Task {
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            pendingRefresh = nil
            refresh()
        }
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// Accurate counts: verified items only count as backed up (#17).
    /// One recount at a time: on a large library one can take longer than the gap between two.
    private var refreshing = false
    private var refreshAgain = false
    private var lastTotal = 0

    func refresh() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        let env = AppEnvironment.shared
        let cachedSnapshot = self.photoSnapshot
        let snapshotGen = self.photoSnapshotGeneration
        let backupRunning = BackupActivity.shared.isRunning
        let cachedRemoved = self.removedFromBackup
        Task.detached(priority: .utility) {
            // Only scan PhotoKit for deleted queued items when idle: running this every few seconds during a
            // 25k-item backup decodes tens of thousands of SQLite rows and hammers `photosd` XPC.
            if !backupRunning {
                env.engine.dropDeletedQueuedItems()
            }
            let counts = (try? env.store.counts()) ?? [:]
            let queuedCount = (counts[.queued] ?? 0) + (counts[.uploading] ?? 0)
            // Fast path during large active backups: avoid decoding 25k full queued `MediaItem` structs on every
            // stats tick; the full exact recount runs automatically the moment the backup stops.
            let fastLargeQueue = backupRunning && queuedCount > 500
            let queued: [MediaItem] = fastLargeQueue
                ? []
                : (((try? env.store.items(status: .queued)) ?? []) + ((try? env.store.items(status: .uploading)) ?? []))
            let failedItems = (try? env.store.items(status: .failed)) ?? []
            let ignored = (try? env.store.ignoredAmong(failedItems)) ?? []
            let skippedCount = (try? env.store.ignoredAssetCount()) ?? 0
            let autoBackup = Prefs.autoBackup
            // Ids only: decoding every backed-up item here every few seconds kept a large library busy during a backup.
            let all = (try? env.store.localIdentifiers(status: .backedUp)) ?? []
            var onDevice = 0, cloudOnly = 0, removed = cachedRemoved, backedUpCount = counts[.backedUp] ?? 0
            var work: BackupCounts
            var nextSnapshot = cachedSnapshot
            if DemoMode.isActive {
                // App Review demo: the sample items waiting for "Back up now" stand in for this iPhone's photos.
                work = BackupCounts.compute(queued: queued, failed: failedItems, candidates: [], known: [], offBackup: [], autoBackup: autoBackup, ignored: ignored)
                work.notQueued = DemoMode.pendingItems().count
                // The rest of the sample library is only in the cloud, so the counts add up before and after the run.
                onDevice = DemoMode.phoneItemCount
                backedUpCount = onDevice - work.notQueued
                cloudOnly = max(all.count - backedUpCount, 0)
            } else if PhotoLibraryService.hasAccess {
                let snapshot: PhotoSnapshot
                if let cachedSnapshot {
                    snapshot = cachedSnapshot
                } else {
                    snapshot = autoreleasepool {
                        let assets = env.photos.fetchAllAssets()
                        var allIds = Set<String>()
                        allIds.reserveCapacity(assets.count)
                        assets.enumerateObjects { a, _, _ in allIds.insert(a.localIdentifier) }
                        let candidates = env.photos.backupCandidates().map(\.localIdentifier)
                        return PhotoSnapshot(onDevice: assets.count, allIds: allIds, candidates: candidates)
                    }
                    nextSnapshot = snapshot
                }
                onDevice = snapshot.onDevice
                if fastLargeQueue {
                    var fast = BackupCounts.compute(queued: [], failed: failedItems, candidates: snapshot.candidates,
                                                    known: (try? env.store.knownLocalIdentifiers()) ?? [],
                                                    offBackup: (try? env.store.offBackupLocalIdentifiers()) ?? [],
                                                    autoBackup: autoBackup, ignored: ignored)
                    fast.activeQueue = queuedCount
                    work = fast
                } else {
                    work = BackupCounts.compute(queued: queued, failed: failedItems, candidates: snapshot.candidates,
                                                known: (try? env.store.knownLocalIdentifiers()) ?? [],
                                                offBackup: (try? env.store.offBackupLocalIdentifiers()) ?? [], autoBackup: autoBackup, ignored: ignored)
                }
                cloudOnly = all.filter { $0.map { !snapshot.allIds.contains($0) } ?? true }.count
                if !backupRunning {
                    removed = RemovedFromBackupModel.photos().count
                }
            } else {
                nextSnapshot = nil
                work = BackupCounts.compute(queued: queued, failed: failedItems, candidates: [], known: [], offBackup: [], autoBackup: autoBackup, ignored: ignored)
                cloudOnly = all.count
            }
            let (onDeviceCount, cloudOnlyCount, removedCount, backedUpTotal, result, updatedSnapshot) = (onDevice, cloudOnly, removed, backedUpCount, work, nextSnapshot)
            await MainActor.run {
                guard self.photoSnapshotGeneration == snapshotGen else {
                    self.refreshing = false
                    self.refreshAgain = false
                    self.refresh()
                    return
                }
                self.photoSnapshot = updatedSnapshot
                self.backedUp = backedUpTotal
                self.pending = result.pending(autoBackup: autoBackup)
                self.failed = result.failed
                self.retryable = result.retryable
                self.missingFromCloud = result.missingFromCloud
                self.cloudOnly = cloudOnlyCount
                self.onDevice = onDeviceCount
                self.loaded = true
                self.notQueued = result.notQueued
                self.left = result.left
                self.removedFromBackup = removedCount
                self.skipped = skippedCount
                self.lastTotal = counts.values.reduce(0, +)
                self.refreshing = false
                if self.refreshAgain { self.refreshAgain = false; self.scheduleRefresh() }
            }
        }
    }
}

struct BackupDashboardView: View {
    @EnvironmentObject private var activity: BackupActivity
    @EnvironmentObject private var app: AppModel
    @StateObject private var stats = BackupStatsModel()
    @ObservedObject private var plus = PlusStore.shared
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @State private var runJustEnded = false
    @State private var pinnedLaneKey: String?
    @AppStorage(Prefs.Key.wifiOnly) private var wifiOnly = true
    @AppStorage(Prefs.Key.photosOnMobile) private var photosOnMobile = true
    @AppStorage(Prefs.Key.chargingOnly) private var chargingOnly = false
    @AppStorage(Prefs.Key.backupPaused) private var paused = false
    @AppStorage(Prefs.Key.keepAwakeDuringBackup) private var keepAwake = true
    @AppStorage(Prefs.Key.autoBackup) private var autoBackup = false
    @AppStorage(Prefs.Key.firstFullBackupAt) private var firstFullBackupAt: Double = 0
    @AppStorage(Prefs.Key.howBackupWorksShown) private var howBackupWorksShown = false
    private var firstFullBackupDone: Bool { firstFullBackupAt > 0 }
    @State private var showAutomationGuide = false
    @State private var showMultiCopyPaywall = false
    @State private var showMultiCopyAdd = false

    private var secondCopyRemaining: Int {
        guard PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.hasActiveSecondCopy else { return 0 }
        return max(stats.backedUp - min(multiCopy.verifiedSecondaryItemCount, stats.backedUp), 0)
    }

    private var primaryNeedsWork: Bool {
        activity.isRunning || activity.isStarting || stats.pending > 0 || stats.notQueued > 0 || stats.retryable > 0
            || activity.lastSummary?.error != nil
    }

    private var isSecondCopyHeroActive: Bool {
        !primaryNeedsWork && PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.hasActiveSecondCopy
    }

    private var isSecondCopyRunningHero: Bool {
        // Always show Step 2's live progress whenever it is actively running and Step 1 is idle,
        // even if a new photo was taken mid-copy or an older primary pause error is still present.
        !activity.isRunning && !activity.isStarting
            && PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.hasActiveSecondCopy
            && multiCopy.isRepairing
    }

    private var isSecondCopyStartingHero: Bool {
        !activity.isRunning && !activity.isStarting
            && PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.hasActiveSecondCopy
            && !multiCopy.isRepairing && (multiCopy.isStartingCopy || multiCopy.isAuditing)
    }

    private var isSecondCopyPendingHero: Bool {
        isSecondCopyHeroActive && !multiCopy.isRepairing && !multiCopy.isStartingCopy && !multiCopy.isAuditing
            && secondCopyRemaining > 0 && multiCopy.secondaryDestination?.state == .active
    }
    @State private var showHowBackupWorks = false
    #if os(iOS)
    @State private var dimmedMode = false
    #endif

    /// The first time nothing is left to send, so the Camera automation is offered when they trust Lelvo.
    private func markFirstFullBackup() {
        guard firstFullBackupAt == 0, stats.backedUp > 0, stats.pending == 0, stats.notQueued == 0 else { return }
        firstFullBackupAt = Date().timeIntervalSince1970
    }

    #if os(iOS)
    @AppStorage(Prefs.Key.autoBackupNudges) private var nudges = 0
    @AppStorage(Prefs.Key.autoBackupNudgedAt) private var nudgedAt: Double = 0
    @State private var showNudge = false

    /// A backup they started just ended with everything safe: ask about automatic backup now, once they've seen it work.
    private func nudgeAutoBackupIfDue() {
        guard BackgroundRuns.shouldNudgeAutoBackup(autoBackup: autoBackup, timesShown: nudges,
                                                   lastShown: nudgedAt > 0 ? Date(timeIntervalSince1970: nudgedAt) : nil,
                                                   now: Date()) else { return }
        // Counted when shown, so swiping it away counts as "Not now".
        nudges += 1
        nudgedAt = Date().timeIntervalSince1970
        // After the success haptic and the header's change to "Backup complete".
        Task { try? await Task.sleep(for: .seconds(0.6)); showNudge = true }
    }
    #endif

    var body: some View {
        NavigationStack {
            List {
                #if os(iOS)
                BackgroundRefreshCard()
                AutomationOfferCard(firstFullBackupDone: firstFullBackupDone, showGuide: $showAutomationGuide)
                #endif
                if !howBackupWorksShown {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "book.pages")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                                .background(DS.ColorToken.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("How backup works")
                                    .font(.subheadline.weight(.semibold))
                                Text("Icons, freeing space and restoring your library.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button {
                                withAnimation(.snappy(duration: 0.25)) { howBackupWorksShown = true }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss guide card")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { showHowBackupWorks = true }
                    }
                }
                Section {
                    statusHeader
                    if !activity.isRunning && !activity.isStarting,
                       let cause = activity.lastSummary?.stopCause, let label = cause.actionLabel(for: StorageWords.current.kind) {
                        switch cause {
                        case .sessionEnded:
                            PrimaryActionButton(title: label, symbol: "person.crop.circle.badge.exclamationmark", style: .prominent) {
                                switch AppEnvironment.shared.library.location?.kind {
                                case .drive: GoogleReconnect.start()
                                case .dropbox: DropboxReconnect.start()
                                case .onedrive: OneDriveReconnect.start()
                                default: app.reset(keepingChoices: true)
                                }
                            }
                            .listRowSeparator(.hidden)
                        case .channelUnavailable:
                            NavigationLink {
                                LibrarySettingsView()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.badge.gearshape").font(.body.weight(.semibold))
                                    Text(label).font(.body.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 48)
                                .background(DS.ColorToken.brand, in: Capsule())
                            }
                            .listRowSeparator(.hidden)
                        case .deviceStorageFull, .storageFull:
                            EmptyView()
                        }
                    }
                    if activity.isRunning {
                        HStack(spacing: 10) {
                            PrimaryActionButton(title: "Pause backup", symbol: "pause.fill", style: .destructive) {
                                debugLog("UI tap: Pause backup")
                                AppEnvironment.shared.engine.pause()
                                if multiCopy.isRepairing {
                                    multiCopy.stopMirroring(userInitiated: true)
                                }
                                ToastCenter.shared.show(.info, "Pausing the backup")
                            }
                            #if os(iOS)
                            Button {
                                dimmedMode = true
                            } label: {
                                Image(systemName: "moon.zzz.fill")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .frame(width: 48, height: 48)
                                    .background(DS.ColorToken.surfaceSubtle, in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dim screen while backing up")
                            .help("Dim screen while backing up")
                            #endif
                        }
                        .listRowSeparator(.hidden)
                        if StorageWords.current.kind == .telegram {
                            Text("Telegram’s free tier uploads at about 1 MB/s, so large videos take a little longer.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .listRowSeparator(.hidden)
                        }
                    } else if activity.isStarting {
                        PrimaryActionButton(title: "Starting backup…", style: .prominent, busy: true) {}
                            .listRowSeparator(.hidden)
                    } else if isSecondCopyRunningHero {
                        HStack(spacing: 10) {
                            PrimaryActionButton(title: "Pause copying", symbol: "pause.fill", style: .destructive) {
                                debugLog("UI tap: Pause copying")
                                Haptics.selection()
                                multiCopy.stopMirroring(userInitiated: true)
                                ToastCenter.shared.show(.info, "Pausing second copy")
                            }
                            #if os(iOS)
                            Button {
                                dimmedMode = true
                            } label: {
                                Image(systemName: "moon.zzz.fill")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .frame(width: 48, height: 48)
                                    .background(DS.ColorToken.surfaceSubtle, in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dim screen while copying")
                            .help("Dim screen while copying")
                            #endif
                        }
                        .listRowSeparator(.hidden)
                        if multiCopy.secondaryDestination?.location.kind == .telegram {
                            Text("Telegram’s free tier uploads at about 1 MB/s, so large videos take a little longer.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .listRowSeparator(.hidden)
                        }
                    } else if isSecondCopyStartingHero {
                        PrimaryActionButton(title: "Starting copy…", style: .prominent, busy: true) {}
                            .listRowSeparator(.hidden)
                    } else if stats.pending > 0 || stats.notQueued > 0 {
                        let hasStopAction = activity.lastSummary?.stopCause?.actionLabel(for: StorageWords.current.kind) != nil
                        PrimaryActionButton(
                            title: paused ? "Resume backup" : "Back up now",
                            symbol: "icloud.and.arrow.up",
                            style: hasStopAction ? .secondary : .prominent
                        ) {
                            let everything = stats.pending == 0
                            debugLog("UI tap: \(paused ? "Resume backup" : "Back up now") (everything=\(everything))")
                            Haptics.start()
                            ContinuedBackup.start(everything: everything)
                        }
                        .listRowSeparator(.hidden)
                        if paused {
                            Label("Paused. Automatic backups won't run until you resume.", systemImage: "pause.circle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    } else if stats.retryable > 0 {
                        PrimaryActionButton(title: stats.failureWords.retryLabel, symbol: "arrow.clockwise", style: .secondary) {
                            Haptics.start()
                            ToastCenter.shared.show(.info, "Retrying \(stats.retryable) failed")
                            Task {
                                await Task.detached { AppEnvironment.shared.engine.retryFailed() }.value
                                ContinuedBackup.start()
                            }
                        }
                        .listRowSeparator(.hidden)
                    } else if isSecondCopyPendingHero {
                        PrimaryActionButton(
                            title: multiCopy.isPausedByUser ? "Resume copying" : "Copy to \(multiCopy.secondaryProviderName)",
                            symbol: "arrow.triangle.2.circlepath",
                            style: .prominent
                        ) {
                            Haptics.start()
                            Task { await multiCopy.startMirroringNow() }
                        }
                        .listRowSeparator(.hidden)
                        if multiCopy.isPausedByUser {
                            Label("Paused. Copying won't resume until you tap Resume copying.", systemImage: "pause.circle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }
                    if activity.isRunning && activity.total > 0 {
                        liveProgressBlock(
                            done: activity.done,
                            total: activity.total,
                            remaining: activity.remaining,
                            doneWord: "done",
                            shortEta: activity.shortOverallTimeLeft,
                            isLongRun: activity.isLongRun,
                            longRunLabel: activity.longRunLabel,
                            isEstimating: activity.isEstimatingTime,
                            videosWaitingForWiFi: activity.videosWaitingForWiFi,
                            notice: activity.notice,
                            failedCount: activity.failed,
                            lanes: activity.lanes,
                            secondsLeft: activity.secondsLeft,
                            moreVerb: "uploading"
                        )
                        if PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.hasActiveSecondCopy && multiCopy.isRepairing,
                           let secondary = multiCopy.secondaryDestination {
                            parallelSecondCopyStrip(secondary)
                        }
                    } else if isSecondCopyRunningHero {
                        let confirmed = min(multiCopy.verifiedSecondaryItemCount, stats.backedUp)
                        liveProgressBlock(
                            done: confirmed,
                            total: max(stats.backedUp, 1),
                            remaining: secondCopyRemaining,
                            doneWord: "copied",
                            shortEta: multiCopy.shortOverallTimeLeft,
                            isLongRun: multiCopy.isLongRun,
                            longRunLabel: multiCopy.longRunLabel,
                            isEstimating: multiCopy.isEstimatingTime,
                            videosWaitingForWiFi: multiCopy.videosWaitingForWiFi,
                            notice: multiCopy.notice,
                            failedCount: multiCopy.failedInRun,
                            lanes: multiCopy.lanes,
                            secondsLeft: multiCopy.secondsLeft,
                            moreVerb: "copying"
                        )
                    }
                    if headerState == .running || headerState == .pending || isSecondCopyRunningHero || isSecondCopyStartingHero || isSecondCopyPendingHero {
                        if isSecondCopyRunningHero || isSecondCopyStartingHero || isSecondCopyPendingHero {
                            if let msg = multiCopy.errorMessage ?? (isSecondCopyStartingHero ? "Checking copies…" : nil) {
                                Text(msg)
                                    .font(.footnote)
                                    .foregroundStyle(multiCopy.errorMessage != nil ? DS.ColorToken.destructive : .secondary)
                            }
                        } else if let message = activity.message, !(activity.isRunning && activity.total > 0), !(paused && !activity.isRunning) {
                            Text(message).font(.footnote).foregroundStyle(.secondary)
                        }
                        if wifiOnly || chargingOnly {
                            Label([wifiOnly ? (photosOnMobile ? "Videos on Wi-Fi only" : "Wi-Fi only") : nil, chargingOnly ? "charging only" : nil].compactMap { $0 }.joined(separator: ", "),
                                  systemImage: "slider.horizontal.3")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                #if os(iOS)
                // Gradual revelation: show while either primary backup or second-copy mirroring is actively running.
                if activity.isRunning || activity.isStarting || multiCopy.isRepairing || multiCopy.isStartingCopy {
                    Section {
                        Toggle("Keep \(Device.name) awake", isOn: $keepAwake)
                    } footer: {
                        Text(keepAwake ? "Only while Lelvo is open and transferring." : "Your \(Device.name) may lock and pause the transfer.")
                    }
                }
                #endif

                if PhotoLibraryService.authorizationStatus == .limited {
                    Section {
                        Label("Limited photo access: only photos you selected are backed up.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Button("Allow full access in Settings") {
                            PlatformActions.openPhotoSettings()
                        }
                    }
                }

                Section("Library") {
                    HStack(spacing: 0) {
                        summaryColumn(title: "On \(Device.name)", value: stats.onDevice)
                        Divider().frame(height: 30)
                        summaryColumn(title: "Backed up", value: stats.backedUp, tint: DS.ColorToken.verified)
                        Divider().frame(height: 30)
                        summaryColumn(title: "Cloud only", value: stats.cloudOnly)
                        if stats.pending > 0 {
                            Divider().frame(height: 30)
                            summaryColumn(title: "Waiting", value: stats.pending, tint: DS.ColorToken.attention)
                        }
                    }
                    .padding(.vertical, 6)
                    CloudSpaceRow()
                    NavigationLink { FailedItemsView() } label: {
                        statRow("Failed", stats.failed, "exclamationmark.icloud", stats.failed > 0 ? .red : Color.primary.opacity(0.72))
                    }
                    if stats.skipped > 0 {
                        NavigationLink { SkippedPhotosView() } label: {
                            statRow("Skipped photos", stats.skipped, "eye.slash", .secondary)
                        }
                    }
                    if stats.removedFromBackup > 0 {
                        NavigationLink { RemovedFromBackupView() } label: {
                            statRow("Removed from backup", stats.removedFromBackup, "icloud.slash", .secondary)
                        }
                    }
                }

                if PlusStore.offered && PlusReleaseFlags.multiCopy {
                    MultiCopySectionView(
                        backedUpCount: stats.backedUp,
                        showPaywall: $showMultiCopyPaywall,
                        showAddSecondCopy: $showMultiCopyAdd
                    )
                }

                Section("Tools") {
                    NavigationLink { FreeUpSpaceView() } label: {
                        HStack(spacing: DS.Spacing.xs) {
                            ToolLabel("Free up space", "Remove backed-up photos from this \(Device.name)", symbol: "internaldrive", tint: DS.ColorToken.brand)
                            if PlusStore.offered && PlusReleaseFlags.freeUpSpace && !plus.isPlus { PlusBadge() }
                        }
                    }
                    if PlusStore.offered && PlusReleaseFlags.smartCleanup {
                        NavigationLink { DuplicatesView() } label: {
                            HStack(spacing: DS.Spacing.xs) {
                                ToolLabel("Smart Cleanup", "Similar shots, screenshots, large videos and more", symbol: "wand.and.stars", tint: DS.ColorToken.brand)
                                if !plus.isPlus { PlusBadge() }
                            }
                        }
                    }
                    NavigationLink { SaveAllToPhotosView() } label: {
                        ToolLabel("Save all to Photos", "Download \(StorageWords.current.yourLibrary) here", symbol: "square.and.arrow.down.on.square", tint: .teal)
                    }
                    NavigationLink { ImportSourcesView() } label: {
                        ToolLabel("Import", "From a folder, drive or Google Photos", symbol: "photo.stack", tint: DS.ColorToken.attention)
                    }
                    #if os(iOS)
                    NavigationLink { AutomaticBackupExplainerView() } label: {
                        ToolLabel("Automatic backup", "Back up without opening Lelvo", symbol: "bolt.fill", tint: DS.ColorToken.verified)
                    }
                    #endif
                    Button {
                        Task {
                            await LibraryRescan.run()
                            stats.refresh()
                        }
                    } label: {
                        ToolLabel("Re-scan \(StorageWords.current.theLibrary)", "Rebuild this list from \(StorageWords.current.yourLibrary)", symbol: "arrow.triangle.2.circlepath", tint: .gray)
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle("Backup")
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button { showHowBackupWorks = true } label: {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("How backup works")
                }
            }
            #if os(iOS)
            .settingsButton()
            #endif
            .sheet(isPresented: $showHowBackupWorks, onDismiss: { howBackupWorksShown = true }) {
                HowBackupWorksSheet()
                    #if os(iOS)
                    .presentationDetents([.large])
                    #endif
            }
            .sheet(isPresented: $showMultiCopyPaywall) {
                PlusPaywallView(context: .multiCopy)
            }
            .sheet(isPresented: $showMultiCopyAdd) {
                AddSecondCopySheet()
            }
            .navigationDestination(isPresented: $app.showFreeUpSpace) { FreeUpSpaceView() }
            #if os(iOS)
            .navigationDestination(isPresented: $showAutomationGuide) { AutomaticBackupExplainerView() }
            .sheet(isPresented: $showNudge) { AutoBackupNudgeSheet(backedUp: stats.backedUp) }
            .fullScreenCover(isPresented: $dimmedMode) {
                DimmedBackupOverlay(activity: activity, multiCopy: multiCopy, totalBackedUp: stats.backedUp) { dimmedMode = false }
            }
            #endif
            .refreshable { stats.refresh() }
            .onAppear { stats.refresh() }
            .onChange(of: stats.pending) { _, _ in markFirstFullBackup() }
            .onChange(of: stats.notQueued) { _, _ in markFirstFullBackup() }
            .onChange(of: stats.backedUp) { _, _ in markFirstFullBackup() }
            .onChange(of: activity.isRunning) { _, _ in stats.refresh() }
            // One success haptic when a run ends with everything safe, not for each photo.
            // The counts refresh just after the run ends, so .running → .pending → .complete is still one finished run.
            .onChange(of: headerState) { old, new in
                if old == .running { runJustEnded = true }
                if new == .complete && runJustEnded {
                    Haptics.success()
                    #if os(iOS)
                    nudgeAutoBackupIfDue()
                    #endif
                }
                if new != .running && new != .pending { runJustEnded = false }
            }
        }
    }

    private enum HeaderState { case loading, running, stopped, complete, completeWithFailures, pending, notBackedUp }

    private var headerState: HeaderState {
        if activity.isRunning { return .running }
        if !stats.loaded { return .loading }
        // A paused backup is pending, not an error/stopped state.
        if Prefs.backupPaused && (stats.pending > 0 || stats.notQueued > 0) { return .pending }
        // A run that hit an error every file would hit (signed out, channel gone, disk full) says why, not "complete".
        if activity.lastSummary?.error != nil { return .stopped }
        if stats.pending > 0 { return .pending }
        if stats.notQueued > 0 { return .notBackedUp }
        return stats.failed > 0 ? .completeWithFailures : .complete
    }

    /// Shared with the Mac card: the photos deleted from the library that stay on this device.
    static func removedLine(_ n: Int, device: String) -> String {
        "\(n.formatted()) \(n == 1 ? "photo" : "photos") deleted from \(StorageWords.current.yourLibrary) \(n == 1 ? "stays" : "stay") on this \(device) and \(n == 1 ? "isn't" : "aren't") backed up again. See Removed from backup."
    }

    /// Mirrors Google Photos: "Backup complete" when nothing is left, failures called out separately.
    private var statusHeader: some View {
        // A run that is still listing its photos has no total yet: show the waiting queue, or all unbacked-up items when starting from scratch.
        let left = activity.isRunning
            ? (activity.total > 0 ? activity.remaining : (stats.pending > 0 ? stats.pending : stats.notQueued))
            : (stats.pending > 0 ? stats.pending : stats.notQueued)
        let state = headerState
        let hasTwoClouds = PlusStore.offered && PlusReleaseFlags.multiCopy && multiCopy.hasActiveSecondCopy
        let secondCopyActive = isSecondCopyHeroActive
        let secondCopyCopying = isSecondCopyRunningHero || isSecondCopyStartingHero
        let secondCopyPending = isSecondCopyPendingHero
        let bothSynced = state == .complete && secondCopyActive && secondCopyRemaining == 0

        let title: String
        if secondCopyCopying {
            let unit = multiCopy.videosWaitingForWiFi > 0
                ? (secondCopyRemaining == 1 ? "photo" : "photos")
                : (secondCopyRemaining == 1 ? "item" : "items")
            title = "\(secondCopyRemaining.formatted()) \(unit) left for \(multiCopy.secondaryProviderName)"
        } else if secondCopyPending {
            title = "\(secondCopyRemaining.formatted()) \(secondCopyRemaining == 1 ? "item" : "items") left for \(multiCopy.secondaryProviderName)"
        } else {
            switch state {
            case .loading:
                title = "Checking your photos…"
            case .complete where stats.loaded && stats.onDevice == 0:
                // Nothing in Photos at all: "complete" would claim photos are safe that don't exist.
                title = "No photos on this \(Device.name)"
            case .complete:
                title = "Backup complete"
            case .completeWithFailures:
                title = stats.failureWords.failedHeadline(storage: StorageWords.current)
            case .stopped:
                title = "Backup stopped"
            case .running, .pending:
                let unit = state == .running && activity.videosWaitingForWiFi > 0
                    ? (left == 1 ? "photo" : "photos")
                    : (left == 1 ? "item" : "items")
                title = "\(left) \(unit) left to back up"
            case .notBackedUp:
                title = "\(stats.notQueued) item\(stats.notQueued == 1 ? "" : "s") not in the cloud"
            }
        }
        let mark: CatchingMark.Status = if secondCopyCopying {
            .working
        } else if secondCopyPending {
            .idle
        } else {
            switch state {
            case .complete: .complete
            case .completeWithFailures, .stopped: .attention
            case .running: .working
            case .loading, .pending, .notBackedUp: .idle
            }
        }
        let subtitle: String = if secondCopyCopying {
            "\(StorageWords.current.name) is backed up · Copying remaining files to \(multiCopy.secondaryProviderName)"
        } else if secondCopyPending {
            "\(StorageWords.current.name) is backed up. Copy remaining items to \(multiCopy.secondaryProviderName)."
        } else if state == .complete && stats.loaded && stats.onDevice == 0 {
            "New photos and videos go to \(StorageWords.current.yourLibrary) as you add them."
        } else if bothSynced {
            "Verified on \(StorageWords.current.name) and \(multiCopy.secondaryProviderName)"
        } else if state == .complete {
            stats.removedFromBackup > 0
                ? "Everything else on this \(Device.name) is backed up. \(Self.removedLine(stats.removedFromBackup, device: Device.name))"
                : "Everything on this \(Device.name) is backed up"
        } else if state == .stopped {
            activity.lastSummary?.error ?? ""
        } else if state == .notBackedUp {
            hasTwoClouds
                ? "Uploads to \(StorageWords.current.name) and copies encrypted files to \(multiCopy.secondaryProviderName) in parallel."
                : "Back up now uploads them all, or select items in Photos."
        } else if state == .running && hasTwoClouds {
            multiCopy.isRepairing
                ? "Uploading to \(StorageWords.current.name) · Copying to \(multiCopy.secondaryProviderName) in parallel"
                : "Uploading to \(StorageWords.current.name) · \(multiCopy.secondaryProviderName) copies automatically"
        } else {
            hasTwoClouds
                ? "Uploads to \(StorageWords.current.name) and copies to \(multiCopy.secondaryProviderName)"
                : "To \(StorageWords.current.yourLibrary)"
        }
        return VStack(spacing: 8) {
            CatchingMark(status: mark)
                .padding(.top, 8)
                .padding(.bottom, 6)
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .contentTransition(.numericText())
                .motion(Motion.standard, value: title)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if state != .running && !secondCopyCopying,
               let last = UserDefaults.standard.object(forKey: Prefs.Key.lastBackupAt) as? Date {
                Text("Last upload \(Format.relative(last))").font(.caption).foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    /// Compact live second-copy bar shown inside the hero card while primary upload and second-copy mirroring run in parallel.
    @ViewBuilder
    private func parallelSecondCopyStrip(_ secondary: CopyDestination) -> some View {
        let confirmed = min(multiCopy.verifiedSecondaryItemCount, max(stats.backedUp, multiCopy.verifiedSecondaryItemCount))
        let targetTotal = max(stats.backedUp, confirmed, 1)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: MultiCopyCopy.icon(for: secondary.location))
                    .foregroundStyle(.secondary)
                Text("\(secondary.displayName) copy")
                    .fontWeight(.medium)
                Spacer()
                Text("\(confirmed.formatted()) of \(targetTotal.formatted()) copied")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .font(.footnote)
            ProgressView(value: Double(confirmed), total: Double(targetTotal))
                .tint(DS.ColorToken.brand)
            if let lead = Self.leadLane(from: multiCopy.lanes, preferred: nil) {
                let lane = lead.value
                let detail: String = if lane.total > 0 && lane.sent < lane.total {
                    "Copying \(lane.name) · \(Format.bytes(lane.sent)) of \(Format.bytes(lane.total))"
                } else {
                    "Copying \(lane.name)…"
                }
                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.top, 4)
    }

    /// Unified live progress + ETA + per-file lane UI shared identically by Step 1 (primary backup) and Step 2 (second copy).
    @ViewBuilder
    private func liveProgressBlock(
        done: Int,
        total: Int,
        remaining: Int,
        doneWord: String,
        shortEta: String?,
        isLongRun: Bool,
        longRunLabel: String,
        isEstimating: Bool,
        videosWaitingForWiFi: Int,
        notice: String?,
        failedCount: Int,
        lanes: [String: BackupActivity.LaneProgress],
        secondsLeft: [String: Int],
        moreVerb: String
    ) -> some View {
        ProgressView(value: Double(done), total: Double(max(total, 1))) {
            let doneLabel = Text("\(done.formatted()) of \(total.formatted()) \(doneWord)")
                .font(.subheadline.monospacedDigit())
                .contentTransition(.numericText())
                .motion(Motion.standard, value: done)
                .lineLimit(1)
            let statusLabel: Text = if let shortEta {
                Text(shortEta).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else if isLongRun {
                Text(longRunLabel).font(.caption).foregroundStyle(.secondary)
            } else if isEstimating {
                Text("Estimating…").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("\(remaining.formatted()) left").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    doneLabel
                    Spacer(minLength: 4)
                    statusLabel.lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    doneLabel
                    statusLabel
                }
            }
        }
        .tint(DS.ColorToken.brand)
        if videosWaitingForWiFi > 0 {
            Label("\(videosWaitingForWiFi) video\(videosWaitingForWiFi == 1 ? "" : "s") waiting for Wi-Fi", systemImage: "wifi")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let notice {
            Label(notice, systemImage: "hourglass").font(.caption).foregroundStyle(.orange)
        }
        if failedCount > 0 {
            Text(moreVerb == "uploading"
                 ? "\(failedCount) failed in this run (see Failed below)"
                 : "\(failedCount) \(failedCount == 1 ? "item" : "items") couldn't be copied yet and will retry")
                .font(.caption).foregroundStyle(.red)
        }
        if let lead = Self.leadLane(from: lanes, preferred: pinnedLaneKey) {
            let lane = lead.value
            let others = lanes.count - 1
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.circle").foregroundStyle(.tint)
                    Text(lane.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if lane.total > 0 {
                        if lane.sent >= lane.total {
                            Text("Finishing…").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("\(Format.bytes(lane.sent)) of \(Format.bytes(lane.total))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(lane.stage == "downloading" ? "Downloading…" : "Preparing…")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
                ProgressView(value: lane.total > 0 ? Double(min(lane.sent, lane.total)) : 0,
                             total: Double(max(lane.total, 1)))
                    .tint(DS.ColorToken.brand)
                    .animation(.linear(duration: 0.25), value: lane.sent)
                let leftText = secondsLeft[lead.key].flatMap { $0 >= 20 ? Format.timeLeft($0) : nil }
                let moreText = others > 0 ? "+\(others) more \(moreVerb)" : nil
                let subline = [moreText, leftText].compactMap { $0 }.joined(separator: " · ")
                if !subline.isEmpty {
                    Text(subline).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .onChange(of: lead.key) { _, newKey in pinnedLaneKey = newKey }
            .onAppear { pinnedLaneKey = lead.key }
        }
    }

    /// Picks the most actively progressing upload with sticky hysteresis: stays on the current lane while it is still
    /// actively advancing (updated within 3 s) so multiple parallel lanes never flicker, and switches smoothly whenever
    /// it finishes, prepares, converts a fast copy, or stalls for > 3 s while another lane is moving.
    private static func leadLane(from lanes: [String: BackupActivity.LaneProgress],
                                 preferred: String?) -> (key: String, value: BackupActivity.LaneProgress)? {
        guard !lanes.isEmpty else { return nil }
        let now = Date()
        if let preferred, let current = lanes[preferred],
           current.total > 0, current.sent > 0, current.sent < current.total,
           now.timeIntervalSince(current.updatedAt) <= 6 {
            return (preferred, current)
        }
        return lanes.sorted { a, b in
            let aActive = a.value.total > 0 && a.value.sent < a.value.total
            let bActive = b.value.total > 0 && b.value.sent < b.value.total
            if aActive != bActive { return aActive }
            let aMoving = a.value.sent > 0
            let bMoving = b.value.sent > 0
            if aMoving != bMoving { return aMoving }
            if a.value.updatedAt != b.value.updatedAt { return a.value.updatedAt > b.value.updatedAt }
            return a.key < b.key
        }.first
    }

    private func summaryColumn(title: String, value: Int, tint: Color = .primary) -> some View {
        VStack(spacing: 3) {
            Text(value.formatted())
                .font(.headline.monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func statRow(_ title: String, _ value: Int, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(color)
                .frame(width: 24, height: 24)
            Text(title)
            Spacer()
            Text(value.formatted()).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
        .accessibilityElement(children: .combine)
    }
}

/// Every failed item with its reason, and a Retry button. No silent failures (#22).
struct FailedItemsView: View {
    @State private var items: [MediaItem] = []
    @State private var retryableCount = 0
    @State private var confirmingStranded = false
    @State private var confirmingLocalDelete: MediaItem?
    @State private var busy = false
    @State private var alert: GalleryAlert?
    @State private var reloadTask: Task<Void, Never>?

    private var stranded: [MediaItem] { items.filter(\.isStrandedInCloud) }
    private var libraryName: String { StorageWords.current.yourLibrary }

    var body: some View {
        Form {
            if !items.isEmpty {
                if retryableCount > 0 {
                    Section {
                        Button {
                            guard !busy else { return }
                            busy = true
                            Task {
                                defer { busy = false }
                                await Task.detached { AppEnvironment.shared.engine.retryFailed() }.value
                                await load()
                                ContinuedBackup.start()
                            }
                        } label: {
                            HStack {
                                Label("Retry all failed", systemImage: "arrow.clockwise")
                                if busy { Spacer(); ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(busy)
                    }
                }
                if !stranded.isEmpty {
                    Section {
                        Button(role: .destructive) { confirmingStranded = true } label: {
                            HStack {
                                Label("Clean up \(stranded.count) incomplete cloud \(stranded.count == 1 ? "copy" : "copies")", systemImage: "trash")
                                if busy { Spacer(); ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(busy)
                    } footer: {
                        Text("Only removes unfinished copies from \(libraryName). Your photos in Apple Photos aren't touched and will back up again automatically.")
                    }
                }
                Section("\(items.count) \(items.count == 1 ? "item" : "items")") {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            FailedThumbnail(localIdentifier: item.localIdentifier, item: item)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.filename).lineLimit(1)
                                Text(item.isStrandedInCloud ? "Incomplete copy in \(libraryName)" : item.lastError ?? "Upload failed")
                                    .font(.caption)
                                    .foregroundStyle(item.isStrandedInCloud ? .orange : .red)
                                Text(itemMetadata(item))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if !item.isStrandedInCloud, item.lastError?.hasPrefix("Not enough free space") == true {
                                Spacer(minLength: 4)
                                Button {
                                    alert = GalleryAlert(
                                        title: "Why this needs temporary \(Device.name) space",
                                        message: "Your \(Device.name) is low on storage — not \(libraryName).\n\nBefore uploading, Lelvo makes a temporary encrypted copy on this \(Device.name) (and for videos, a smaller fast-streaming copy) so your unencrypted original never leaves your device. Lelvo has no servers and never keeps a copy: the temporary files are deleted automatically the moment the upload finishes.\n\nFree up space on this \(Device.name) (or use Free up space for items already backed up), then tap Retry."
                                    )
                                } label: {
                                    Image(systemName: "info.circle")
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Why backup needs temporary space")
                            }
                        }
                        .swipeActions {
                            if item.localIdentifier != nil {
                                Button(role: .destructive) {
                                    confirmingLocalDelete = item
                                } label: { Label("Delete from \(Device.name)", systemImage: "trash") }
                            }
                        }
                    }
                }
            }
        }
        .platformGroupedForm()
        .overlay {
            if items.isEmpty {
                EmptyStateView(systemImage: "checkmark.icloud", title: "Nothing Failed", message: "Every attempted upload went through.")
            }
        }
        .navigationTitle("Failed Uploads")
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: LibraryStore.didChange)) { _ in
            reloadTask?.cancel()
            reloadTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await load()
            }
        }
        .onDisappear { reloadTask?.cancel() }
        .confirmationDialog("Delete this unbacked-up photo from this \(Device.name)?",
                            isPresented: Binding(get: { confirmingLocalDelete != nil }, set: { if !$0 { confirmingLocalDelete = nil } }),
                            titleVisibility: .visible) {
            if let item = confirmingLocalDelete, let id = item.localIdentifier {
                Button("Delete from \(Device.name)", role: .destructive) {
                    Task {
                        do {
                            try await AppEnvironment.shared.photos.deleteAssets([id])
                            await Task.detached {
                                let store = AppEnvironment.shared.store
                                if item.hasCloudParts {
                                    var stranded = item
                                    stranded.localIdentifier = nil
                                    try? store.upsert(stranded)
                                } else {
                                    try? store.delete(id: item.id)
                                }
                            }.value
                            await load()
                        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
                        } catch {
                            alert = GalleryAlert(title: "Couldn't delete", message: "Photos couldn't delete this item. Try again from the Photos app.")
                        }
                    }
                }
            }
        } message: {
            Text("This item doesn't have a complete backup in \(libraryName). Deleting it moves it to Recently Deleted in Apple Photos for 30 days, after which it will be gone permanently.")
        }
        .confirmationDialog("Clean up \(stranded.count) incomplete \(stranded.count == 1 ? "copy" : "copies") in \(libraryName)?", isPresented: $confirmingStranded, titleVisibility: .visible) {
            Button("Clean up from \(libraryName)", role: .destructive) {
                guard !busy else { return }
                busy = true
                let targets = stranded
                Task {
                    defer { busy = false }
                    do { try await GalleryActions.deleteFromCloud(targets) } catch {
                        alert = GalleryAlert(title: "Couldn't clean up", message: error.localizedDescription)
                    }
                    await load()
                }
            }
        } message: {
            Text("Moves only the unfinished copies to Recently Deleted in \(libraryName) for 30 days. Nothing on your \(Device.name) is deleted.")
        }
        .alert(item: $alert) { Alert(title: Text($0.title), message: Text($0.message)) }
    }

    private func itemMetadata(_ item: MediaItem) -> String {
        let date = Format.date(item.creationDate, style: .medium, time: .none)
        if item.isStrandedInCloud {
            if item.fileSize > 0 { return "\(date) · \(Format.bytes(item.fileSize))" }
            return date
        }
        if item.attempts > 0 {
            return "\(date) · \(item.attempts == 1 ? "1 try" : "\(item.attempts) tries")"
        }
        return date
    }

    /// Off the main thread: the store can be busy with upload checkpoints.
    private func load() async {
        let (loaded, retryable): ([MediaItem], Int) = await Task.detached {
            let store = AppEnvironment.shared.store
            let all = (try? store.items(status: .failed)) ?? []
            let ignored = (try? store.ignoredAmong(all)) ?? []
            let count = all.filter { item in
                guard !item.isStrandedInCloud, let id = item.localIdentifier else { return false }
                return !ignored.contains(id)
            }.count
            return (all, count)
        }.value
        items = loaded
        retryableCount = retryable
    }
}

struct FailedThumbnail: View {
    let localIdentifier: String?
    var item: MediaItem? = nil
    @State private var image: PlatformImage?

    private var placeholderSymbol: String {
        switch item?.kind ?? .photo {
        case .video: return "video.fill"
        case .livePhoto: return "livephoto"
        case .photo: return "photo"
        }
    }

    var body: some View {
        Color.primary.opacity(0.06)
            .frame(width: 52, height: 52)
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            .task(id: item?.id ?? localIdentifier) {
                if let localId = localIdentifier {
                    // The PhotoKit lookup off the main actor: a long Failed list asks for one per row while scrolling.
                    image = await Task.detached(priority: .userInitiated) {
                        let photos = AppEnvironment.shared.photos
                        guard let asset = photos.asset(localIdentifier: localId) else { return nil }
                        return await photos.image(for: asset, targetSize: CGSize(width: 156, height: 156))
                    }.value
                }
                if image == nil, let item, item.hasCloudParts {
                    image = try? await AppEnvironment.shared.media.thumbnail(for: item)
                }
            }
    }
}

/// Smart cleanup: exact duplicates (free), plus similar / screenshots / large videos / blurry (Lelvo Plus).
/// Shows estimated space before pay. Free Up Space stays a separate free tool. Nothing deletes without a tap.
struct DuplicatesView: View {
    @ObservedObject private var plus = PlusStore.shared
    @State private var messageDuplicates: [Int64] = []
    @State private var cloudGroups: [BackupEngine.CloudDuplicateGroup] = []
    @State private var phoneGroups: [BackupEngine.PhoneDuplicateGroup] = []
    @State private var selectedCopies = Set<String>()
    @State private var loading = true
    @State private var busy: String?
    @State private var alert: GalleryAlert?
    @State private var confirmCloud = false
    @State private var similar: [SimilarPhotosService.Group] = []
    /// Bytes of the similar shots after the best one, worked out off the main actor when the groups arrive.
    @State private var similarExtraBytes: Int64 = 0
    @State private var similarProgress: (done: Int, total: Int)?
    @State private var selectedSimilar = Set<String>()
    @State private var confirmSimilar = false
    @State private var showPlusPaywall = false
    @State private var smart = SmartCleanupService.Report()
    @State private var selectedSmart = Set<String>()
    @State private var confirmSmart: SmartBucket?
    @State private var previewVideo: SmartCleanupService.Item?
    @State private var previewPhoto: SmartCleanupService.Item?
    @State private var bucketLimits: [SmartBucket: Int] = [:]
    private var env: AppEnvironment { AppEnvironment.shared }

    private enum SmartBucket: String, Identifiable {
        case screenshots, largeVideos, blurry
        var id: String { rawValue }
        func noun(count: Int) -> String {
            switch self {
            case .screenshots: return count == 1 ? "screenshot" : "screenshots"
            case .largeVideos: return count == 1 ? "large video" : "large videos"
            case .blurry: return count == 1 ? "low-quality photo" : "low-quality photos"
            }
        }
    }

    /// Rough space sitting in exact cloud extras (what we can count without opening every similar group).
    private var telegramExtraBytes: Int64 {
        cloudGroups.reduce(0) { $0 + $1.wastedBytes }
    }

    /// Plus teaser: screenshots + large videos + blurry + burst estimate (or real similar extras once scanned).
    private var plusEstimateBytes: Int64 {
        SmartCleanupPolicy.estimatedReclaimBytes(
            screenshotsBytes: smart.screenshotsBytes,
            largeVideosBytes: smart.largeVideosBytes,
            blurryBytes: smart.blurryBytes,
            burstBytes: smart.burstBytes,
            similarExtraBytes: similarExtraBytes,
            isPlus: plus.isPlus,
            hasSimilarScan: !similar.isEmpty
        )
    }

    /// Live bytes currently selected across Smart Cleanup categories.
    private var selectedSmartBytes: Int64 {
        let all = smart.screenshots + smart.largeVideos + smart.blurry
        return all.filter { selectedSmart.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    var body: some View {
        Form {
            if telegramExtraBytes > 0 || !phoneGroups.isEmpty || plusEstimateBytes > 0 || !smart.isEmpty {
                Section {
                    if telegramExtraBytes > 0 {
                        LabeledContent("Extra copies in \(StorageWords.current.name)") {
                            Text(Format.bytes(telegramExtraBytes)).monospacedDigit()
                        }
                    }
                    if !phoneGroups.isEmpty {
                        LabeledContent("Identical copies on this \(Device.name)") {
                            Text("\(phoneGroups.flatMap(\.copies).count.formatted())").monospacedDigit()
                        }
                    }
                    if plusEstimateBytes > 0 {
                        LabeledContent(plus.isPlus ? "Smart cleanup" : "About this much with Plus") {
                            Text(Format.bytes(plusEstimateBytes)).monospacedDigit()
                        }
                    }
                    if plus.isPlus && selectedSmartBytes > 0 {
                        LabeledContent("Selected to reclaim") {
                            Text(Format.bytes(selectedSmartBytes)).monospacedDigit().fontWeight(.semibold)
                        }
                        .foregroundStyle(DS.ColorToken.brand)
                    }
                    if !plus.isPlus, plusEstimateBytes > 0 {
                        Button { showPlusPaywall = true } label: {
                            Label("Unlock Smart Cleanup", systemImage: "sparkles")
                        }
                    }
                } header: { Text("Space you can free") } footer: {
                    Text(plus.isPlus
                         ? "Exact copies are free. Similar shots, screenshots, large videos and low-quality photos are included with Lelvo Plus."
                         : "Exact copies are free. The estimate above includes similar bursts, screenshots, large videos and low-quality photos. Unlock with Lelvo Plus to review and delete.")
                }
            }

            if !messageDuplicates.isEmpty || !cloudGroups.isEmpty {
                Section {
                    if !messageDuplicates.isEmpty {
                        Label("\(messageDuplicates.count) extra upload\(messageDuplicates.count == 1 ? "" : "s") of files that are already stored",
                              systemImage: "doc.on.doc")
                    }
                    ForEach(cloudGroups) { g in
                        HStack(spacing: 12) {
                            DuplicateThumb(item: g.keep, localIdentifier: g.keep.localIdentifier)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(g.keep.filename).lineLimit(1)
                                Text("Stored \(g.extras.count + 1) times · \(Format.bytes(g.wastedBytes)) extra")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button(role: .destructive) { confirmCloud = true } label: {
                        Label("Remove extra copies from \(StorageWords.current.name)", systemImage: "trash")
                    }
                } header: { Text("In \(StorageWords.current.yourLibrary)") } footer: {
                    Text("One copy of each always stays, and photos on this \(Device.name) stay linked to it.")
                }
            }

            if !phoneGroups.isEmpty {
                Section {
                    ForEach(phoneGroups) { g in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(g.item.filename).font(.subheadline.weight(.semibold)).lineLimit(1)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    if let original = g.original {
                                        DuplicateThumb(item: g.item, localIdentifier: original, size: 72)
                                            .overlay(alignment: .bottomLeading) {
                                                Text("Kept").font(.caption2.bold()).foregroundStyle(.white)
                                                    .padding(.horizontal, 6).padding(.vertical, 3)
                                                    .background(.black.opacity(0.65), in: Capsule()).padding(4)
                                            }
                                    }
                                    ForEach(g.copies, id: \.self) { copy in
                                        let selected = selectedCopies.contains(copy)
                                        DuplicateThumb(item: g.item, localIdentifier: copy, size: 72)
                                            .overlay(alignment: .topTrailing) {
                                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(selected ? Color.accentColor : .white).padding(4)
                                            }
                                            .onTapGesture {
                                                Haptics.selection()
                                                if selected { selectedCopies.remove(copy) } else { selectedCopies.insert(copy) }
                                            }
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    let allPhoneCopies = Set(phoneGroups.flatMap(\.copies))
                    let allPhoneSelected = !allPhoneCopies.isEmpty && allPhoneCopies.isSubset(of: selectedCopies)
                    HStack {
                        Button(allPhoneSelected ? "Deselect all" : "Select all copies") {
                            Haptics.selection()
                            selectedCopies = allPhoneSelected ? [] : allPhoneCopies
                        }
                        Spacer()
                        Button(role: .destructive) { deletePhoneCopies() } label: { Text("Delete \(selectedCopies.count) from \(Device.name)") }
                            .disabled(selectedCopies.isEmpty)
                    }
                    .buttonStyle(.borderless)
                } header: { Text("On this \(Device.name)") } footer: {
                    Text("Identical copies of photos that are already backed up. Deleting a copy moves it to Recently Deleted; the backup isn't affected.")
                }
            }

            similarSection
            smartBucketSection(.screenshots, items: smart.screenshots, symbol: "camera.viewfinder")
            smartBucketSection(.largeVideos, items: smart.largeVideos, symbol: "film")
            smartBucketSection(.blurry, items: smart.blurry, symbol: "eye.slash")
        }
        .platformGroupedForm()
        .overlay {
            if loading {
                ProgressView("Looking for cleanup…")
            } else if messageDuplicates.isEmpty && cloudGroups.isEmpty && phoneGroups.isEmpty
                        && similar.isEmpty && similarProgress == nil && smart.isEmpty {
                EmptyStateView(systemImage: "checkmark.circle", title: "Looking Good",
                               message: "No extra copies, screenshot clutter, large videos, or low-quality photos found.")
            }
        }
        .navigationTitle("Smart Cleanup")
        .disabled(busy != nil)
        .overlay {
            if let busy { ProgressView(busy).padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) }
        }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .smartCleanup) }
        .sheet(item: $previewVideo) { item in
            SmartVideoPreviewSheet(
                item: item,
                isSelected: Binding(
                    get: { selectedSmart.contains(item.id) },
                    set: { on in
                        if on { selectedSmart.insert(item.id) } else { selectedSmart.remove(item.id) }
                    }
                )
            )
        }
        .sheet(item: $previewPhoto) { item in
            SmartPhotoPreviewSheet(
                item: item,
                isSelected: Binding(
                    get: { selectedSmart.contains(item.id) },
                    set: { on in
                        if on { selectedSmart.insert(item.id) } else { selectedSmart.remove(item.id) }
                    }
                )
            )
        }
        .task { await load() }
        .task(id: plus.isPlus) { if plus.isPlus { await findSimilar() } else { similar = []; similarProgress = nil } }
        .refreshable {
            await load()
            if plus.isPlus { await findSimilar() }
        }
        .alert(item: $alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        .alert(
            selectedSimilar.count == 1 ? "Delete 1 similar photo?" : "Delete \(selectedSimilar.count.formatted()) similar photos?",
            isPresented: $confirmSimilar
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { deleteSimilar() }
        } message: {
            let chosen = similar.flatMap(\.entries).filter { selectedSimilar.contains($0.id) }
            let unsafe = chosen.filter { $0.asset != nil && $0.item?.status != .backedUp }.count
            Text(unsafe > 0
                 ? "\(unsafe) of these \(unsafe == 1 ? "is" : "are") not backed up yet and \(unsafe == 1 ? "is" : "are") lost once Recently Deleted in Photos is emptied."
                 : "Photos on this \(Device.name) go to Recently Deleted in Photos; photos only in \(StorageWords.current.yourLibrary) go to Recently Deleted in Lelvo.")
        }
        .alert(
            {
                let ids = selectedIds(in: confirmSmart)
                let noun = confirmSmart?.noun(count: ids.count) ?? (ids.count == 1 ? "item" : "items")
                return "Delete \(ids.count.formatted()) \(noun) from Photos?"
            }(),
            isPresented: Binding(
                get: { confirmSmart != nil },
                set: { if !$0 { confirmSmart = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { confirmSmart = nil }
            Button("Delete from Photos", role: .destructive) { deleteSmart() }
        } message: {
            Text("They move to Recently Deleted in Photos. \(StorageWords.current.YourLibrary) is not changed.")
        }
        .alert("Remove extra copies?", isPresented: $confirmCloud) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { removeCloud() }
        } message: {
            Text("Deletes only the duplicate messages. One copy of every photo and video stays in your library.")
        }
    }

    private func load() async {
        loading = true
        let env = self.env
        // Locked Folder photos never show in the cleanup lists: they'd be seen there without Face ID, and could be deleted.
        let pendingLocked = LockedFolderStore.shared.pendingLocalIds
        let (m, c, p, report) = await Task.detached {
            let locked = pendingLocked.union(((try? env.store.lockedItems()) ?? []).compactMap(\.localIdentifier))
            return (
                env.library.duplicateMessageIds,
                env.engine.cloudDuplicateGroups(excludingLocalIds: locked),
                env.engine.phoneDuplicateGroups(excludingLocalIds: locked),
                env.smartCleanup.scan(excluding: locked)
            )
        }.value
        messageDuplicates = m
        cloudGroups = c
        phoneGroups = p
        smart = report
        selectedCopies = selectedCopies.intersection(Set(p.flatMap(\.copies)))
        let smartIds = Set(report.screenshots.map(\.id) + report.largeVideos.map(\.id) + report.blurry.map(\.id))
        selectedSmart = selectedSmart.intersection(smartIds)
        loading = false
    }


    // MARK: - Similar photos (#15) — Lelvo Plus

    @ViewBuilder private var similarSection: some View {
        if !plus.isPlus {
            Section {
                if smart.burstExtras > 0 {
                    LabeledContent("Possible burst extras", value: "\(smart.burstExtras) · \(Format.bytes(smart.burstBytes))")
                }
                Button { showPlusPaywall = true } label: {
                    Label("Review similar photos with Plus", systemImage: "sparkles")
                }
            } header: {
                Text("Similar Photos")
            } footer: {
                Text("Bursts and near-duplicates, with a Best pick to keep. Exact copies above stay free.")
            }
        } else if let p = similarProgress {
            Section("Similar Photos") {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) {
                    Text("Comparing photos taken close together…")
                } currentValueLabel: {
                    Text("\(p.done) of \(p.total)")
                }
            }
        } else if !similar.isEmpty {
            Section {
                ForEach(similar) { g in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(g.entries, id: \.id) { entry in similarTile(entry, isBest: entry.id == g.best) }
                        }
                        .padding(.vertical, 4)
                    }
                }
                let safeExtras = Set(similar.flatMap { g in
                    g.entries.filter { $0.id != g.best && !(($0.asset != nil) && $0.item?.status != .backedUp) }.map(\.id)
                })
                let allExtrasSelected = !safeExtras.isEmpty && safeExtras.isSubset(of: selectedSimilar)
                HStack {
                    // Photos not backed up are never chosen for you: select them one by one if you mean it.
                    Button(allExtrasSelected ? "Deselect all" : "Select extras to delete") {
                        Haptics.selection()
                        selectedSimilar = allExtrasSelected ? [] : safeExtras
                    }
                    .disabled(safeExtras.isEmpty && selectedSimilar.isEmpty)
                    Spacer()
                    Button(role: .destructive) { confirmSimilar = true } label: { Text("Delete \(selectedSimilar.count)") }
                        .disabled(selectedSimilar.isEmpty)
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Similar Photos")
            } footer: {
                Text("Photos taken moments apart that look almost the same. The suggested one to keep is marked Best. Photos on this \(Device.name) go to Recently Deleted in Photos; photos only in \(StorageWords.current.yourLibrary) go to Recently Deleted in Lelvo.")
            }
        }
    }

    // MARK: - Screenshots / large videos / blurry — Lelvo Plus

    @ViewBuilder private func smartBucketSection(_ bucket: SmartBucket, items: [SmartCleanupService.Item],
                                                 symbol: String) -> some View {
        if items.isEmpty { EmptyView() }
        else if !plus.isPlus {
            Section {
                LabeledContent(items.count == 1 ? "1 item" : "\(items.count) items", value: Format.bytes(items.reduce(0) { $0 + $1.bytes }))
                Button { showPlusPaywall = true } label: {
                    Label("Review with Plus", systemImage: "sparkles")
                }
            } header: {
                HStack { Label(header(for: bucket), systemImage: symbol); PlusBadge() }
            }
        } else {
            let limit = bucketLimits[bucket] ?? SmartCleanupPolicy.pageSize
            let shown = items.prefix(limit)
            Section {
                ForEach(shown) { item in
                    let selected = selectedSmart.contains(item.id)
                    HStack(spacing: 12) {
                        if bucket == .largeVideos {
                            SmartVideoThumb(asset: item.asset)
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .onTapGesture { previewVideo = item }
                                .contextMenu {
                                    Button {
                                        previewVideo = item
                                    } label: {
                                        Label("Play Video", systemImage: "play.fill")
                                    }
                                    Button(role: selected ? nil : .destructive) {
                                        Haptics.selection()
                                        if selected { selectedSmart.remove(item.id) } else { selectedSmart.insert(item.id) }
                                    } label: {
                                        Label(selected ? "Deselect" : "Select to Delete",
                                              systemImage: selected ? "checkmark.circle" : "trash")
                                    }
                                } preview: {
                                    SmartVideoPeekView(item: item)
                                }
                                .accessibilityLabel("Preview video")
                                .accessibilityHint("Tap to play or hold for a quick preview")
                                .accessibilityAddTraits(.isButton)
                        } else {
                            SmartPhotoThumb(asset: item.asset)
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .onTapGesture { previewPhoto = item }
                                .accessibilityLabel("Preview photo")
                                .accessibilityHint("Tap to inspect full size")
                                .accessibilityAddTraits(.isButton)
                        }
                        Button {
                            Haptics.selection()
                            if selected { selectedSmart.remove(item.id) } else { selectedSmart.insert(item.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.asset.creationDate.map { Format.date($0) } ?? "Photo")
                                        .foregroundStyle(.primary)
                                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if items.count > shown.count {
                    Button("Show more (\(items.count - shown.count) left)") {
                        bucketLimits[bucket] = limit + SmartCleanupPolicy.pageSize
                    }
                    .font(.subheadline)
                }
                let shownIds = Set(shown.map(\.id))
                let bucketSelected = selectedIds(in: bucket)
                let allShownSelected = !shownIds.isEmpty && shownIds.isSubset(of: selectedSmart)
                HStack {
                    Button(allShownSelected
                           ? "Deselect all"
                           : (items.count > shown.count ? "Select \(shown.count) shown" : "Select all")) {
                        Haptics.selection()
                        if allShownSelected {
                            selectedSmart.subtract(items.map(\.id))
                        } else {
                            selectedSmart.formUnion(shownIds)
                        }
                    }
                    Spacer()
                    Button(role: .destructive) { confirmSmart = bucket } label: {
                        Text("Delete \(bucketSelected.count)")
                    }
                    .disabled(bucketSelected.isEmpty)
                }
                .buttonStyle(.borderless)
            } header: {
                Label(header(for: bucket), systemImage: symbol)
            } footer: {
                Text(footer(for: bucket))
            }
        }
    }

    private func header(for bucket: SmartBucket) -> String {
        switch bucket {
        case .screenshots: return "Screenshots"
        case .largeVideos: return "Large Videos"
        case .blurry: return "Low Quality"
        }
    }

    private func footer(for bucket: SmartBucket) -> String {
        switch bucket {
        case .screenshots:
            return "Screenshots on this \(Device.name). Deleting moves them to Recently Deleted in Photos."
        case .largeVideos:
            return "Videos over \(Int(SmartCleanupService.largeVideoSeconds / 60)) minutes or \(Format.bytes(SmartCleanupService.largeVideoBytes)). \(StorageWords.current.YourLibrary) is not changed."
        case .blurry:
            return "Blurry or low-quality photos on this \(Device.name), found on your device as Search scans your library."
        }
    }

    private func selectedIds(in bucket: SmartBucket?) -> [String] {
        guard let bucket else { return [] }
        let items: [SmartCleanupService.Item]
        switch bucket {
        case .screenshots: items = smart.screenshots
        case .largeVideos: items = smart.largeVideos
        case .blurry: items = smart.blurry
        }
        return items.map(\.id).filter { selectedSmart.contains($0) }
    }

    private func deleteSmart() {
        let ids = selectedIds(in: confirmSmart)
        confirmSmart = nil
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await env.photos.deleteAssets(ids)
                Haptics.success()
                selectedSmart.subtract(ids)
            } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
            } catch {
                AppLog.shared.error("Smart cleanup delete failed: \(error.localizedDescription)")
                alert = GalleryAlert(title: "Couldn't delete", message: error.localizedDescription)
            }
            await load()
        }
    }

    private func similarTile(_ entry: GalleryEntry, isBest: Bool) -> some View {
        let id = entry.id
        let selected = selectedSimilar.contains(id)
        let notBackedUp = entry.asset != nil && entry.item?.status != .backedUp
        return SimilarThumb(entry: entry)
            .overlay(alignment: .topTrailing) {
                // A selected photo here is one to delete, so it says so: a tick next to "Best" read as "keep these".
                Image(systemName: selected ? "trash.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.red : .white).padding(4)
            }
            .overlay(alignment: .bottomLeading) {
                if isBest {
                    Text("Best").font(.caption2.bold()).padding(4).background(.black.opacity(0.6), in: Capsule()).padding(4).foregroundStyle(.white)
                } else if notBackedUp {
                    Image(systemName: "icloud.slash").font(.caption2.bold()).padding(4).background(.black.opacity(0.6), in: Capsule())
                        .padding(4).foregroundStyle(.white)
                } else if entry.asset == nil {
                    Image(systemName: "icloud").font(.caption2.bold()).padding(4).background(.black.opacity(0.6), in: Capsule())
                        .padding(4).foregroundStyle(.white)
                }
            }
            .onTapGesture {
                Haptics.selection()
                if selected { selectedSimilar.remove(id) } else { selectedSimilar.insert(id) }
            }
            .accessibilityValue(selected ? "Will be deleted" : "")
            .accessibilityLabel("\(isBest ? "Best photo" : "Photo")\(notBackedUp ? ", not backed up" : "")\(entry.asset == nil ? ", only in the cloud" : "")\(selected ? ", selected" : "")")
            .accessibilityAddTraits(.isButton)
    }

    private func findSimilar() async {
        guard similarProgress == nil else { return }
        similarProgress = (0, 0)
        // Runs in the view's task, so leaving Duplicates stops the comparing.
        let found = await env.similar.find { done, total in Task { @MainActor in if similarProgress != nil { similarProgress = (done, total) } } }
        similarProgress = nil
        guard !Task.isCancelled else { return }
        similarExtraBytes = await Task.detached(priority: .utility) {
            found.reduce(Int64(0)) { sum, g in
                sum + g.entries.filter { $0.id != g.best }.compactMap(\.asset).reduce(0) { $0 + SmartCleanupService.bytes(of: $1) }
            }
        }.value
        similar = found
        selectedSimilar = selectedSimilar.intersection(Set(similar.flatMap { $0.entries.map(\.id) }))
    }

    private func deleteSimilar() {
        let chosen = similar.flatMap(\.entries).filter { selectedSimilar.contains($0.id) }
        let onDevice = chosen.compactMap(\.asset).map(\.localIdentifier)
        let cloudOnly = chosen.filter { $0.asset == nil }.compactMap(\.item)
        Task {
            do {
                // Photos asks to confirm too and keeps them in its Recently Deleted.
                if !onDevice.isEmpty { try await env.photos.deleteAssets(onDevice) }
                if !cloudOnly.isEmpty { try await GalleryActions.deleteFromCloud(cloudOnly) }
                Haptics.success()
                appLog("Deleted \(onDevice.count) similar photos from this \(Device.name) and moved \(cloudOnly.count) to Recently Deleted")
                selectedSimilar.removeAll()
            } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.userCancelled.rawValue {
                // The user said no to Photos' own confirmation.
            } catch {
                AppLog.shared.error("Deleting similar photos failed: \(error.localizedDescription)")
                alert = GalleryAlert(title: "Couldn't delete", message: error.localizedDescription)
            }
            await findSimilar()
        }
    }

    private func removeCloud() {
        Task {
            busy = "Removing extra copies…"
            defer { busy = nil }
            do {
                if !messageDuplicates.isEmpty { try await env.library.removeDuplicateMessages() }
                let n = try await env.engine.removeCloudDuplicates(cloudGroups)
                Haptics.success()
                alert = GalleryAlert(title: "Done", message: "Removed \(n + messageDuplicates.count) extra copies.")
            } catch {
                alert = GalleryAlert(title: "Couldn't remove", message: error.localizedDescription)
            }
            await load()
        }
    }

    private func deletePhoneCopies() {
        let ids = Array(selectedCopies)
        Task {
            busy = "Confirming copies…"
            defer { busy = nil }
            do {
                let n = try await env.engine.deletePhoneCopies(ids)
                if n > 0 { Haptics.success() }
                selectedCopies.removeAll()
            } catch {
                // The user cancelled iOS's confirmation.
            }
            await load()
        }
    }
}

private struct SimilarThumb: View {
    let entry: GalleryEntry
    @State private var image: PlatformImage?

    var body: some View {
        Color.tileBackground
            .frame(width: 88, height: 88)
            .overlay { if let image { Image(platformImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .task(id: entry.id) {
                for await img in ThumbnailPipeline.shared.images(for: entry, pixels: 264) { image = img }
            }
    }
}

private struct DuplicateThumb: View {
    let item: MediaItem
    let localIdentifier: String?
    var size: CGFloat = 52
    @State private var image: PlatformImage?

    var body: some View {
        Color.tileBackground
            .frame(width: size, height: size)
            .overlay { if let image { Image(platformImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .task(id: localIdentifier ?? item.id) {
                let env = AppEnvironment.shared
                let pixels = size * 3
                // The PhotoKit lookup off the main actor, as in FailedThumbnail.
                let local: PlatformImage? = await Task.detached(priority: .userInitiated) {
                    guard let id = localIdentifier, let asset = env.photos.asset(localIdentifier: id) else { return nil }
                    return await env.photos.image(for: asset, targetSize: CGSize(width: pixels, height: pixels))
                }.value
                if let local { image = local } else { image = try? await env.media.thumbnail(for: item) }
            }
    }
}

private struct SmartPhotoThumb: View {
    let asset: PHAsset
    @State private var image: PlatformImage?

    var body: some View {
        Color.tileBackground
            .frame(width: 48, height: 48)
            .overlay { if let image { Image(platformImage: image).resizable().scaledToFill() } }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .task(id: asset.localIdentifier) {
                let target = CGSize(width: 144, height: 144)
                image = await Task.detached(priority: .userInitiated) {
                    await AppEnvironment.shared.photos.image(for: asset, targetSize: target)
                }.value
            }
    }
}

private struct SmartPhotoPreviewSheet: View {
    let item: SmartCleanupService.Item
    @Binding var isSelected: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var image: PlatformImage?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle(item.asset.creationDate.map { Format.date($0) } ?? "Photo")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSelected ? "Keep" : "Select to delete") {
                        isSelected.toggle()
                        dismiss()
                    }
                }
            }
            .task(id: item.id) {
                image = await Task.detached(priority: .userInitiated) {
                    await AppEnvironment.shared.photos.image(for: item.asset, targetSize: CGSize(width: 1600, height: 1600))
                }.value
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
    }
}

private struct SmartVideoThumb: View {
    let asset: PHAsset
    @State private var image: PlatformImage?

    var body: some View {
        Color.tileBackground
            .frame(width: 64, height: 46)
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill()
                }
            }
            .overlay {
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .task(id: asset.localIdentifier) {
                let env = AppEnvironment.shared
                image = await Task.detached(priority: .userInitiated) {
                    await env.photos.image(for: asset, targetSize: CGSize(width: 192, height: 138))
                }.value
            }
    }
}

/// Quick live preview shown on iOS Haptic Touch long-press (and available to macOS context menus).
private struct SmartVideoPeekView: View {
    let item: SmartCleanupService.Item
    @State private var player: AVPlayer?
    @State private var poster: PlatformImage?

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
                    .disabled(true)
            } else if let poster {
                Image(platformImage: poster)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(width: 320, height: 220)
        .task(id: item.id) {
            let env = AppEnvironment.shared
            poster = await Task.detached(priority: .userInitiated) {
                await env.photos.image(for: item.asset, targetSize: CGSize(width: 640, height: 440))
            }.value
            guard !Task.isCancelled, let avItem = await SmartVideoLoader.playerItem(for: item.asset), !Task.isCancelled else { return }
            let p = AVPlayer(playerItem: avItem)
            p.isMuted = true
            player = p
            p.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

/// Full local video preview sheet for Large Videos cleanup so users can verify a clip before deleting it.
private struct SmartVideoPreviewSheet: View {
    let item: SmartCleanupService.Item
    @Binding var isSelected: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let player {
                        VideoPlayer(player: player)
                    } else if failed {
                        ContentUnavailableView("Couldn't load video", systemImage: "video.slash",
                                               description: Text("Try again when this video is available on this \(Device.name)."))
                            .foregroundStyle(.white)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.asset.creationDate.map { Format.date($0) } ?? "Video")
                            .font(.subheadline.weight(.medium))
                        Text(item.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: isSelected ? nil : .destructive) {
                        isSelected.toggle()
                    } label: {
                        Label(isSelected ? "Selected" : "Select to Delete",
                              systemImage: isSelected ? "checkmark.circle.fill" : "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isSelected ? Color.accentColor : DS.ColorToken.destructive)
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle("Video Preview")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 420)
        #endif
        .task(id: item.id) {
            guard let avItem = await SmartVideoLoader.playerItem(for: item.asset), !Task.isCancelled else {
                if !Task.isCancelled { failed = true }
                return
            }
            let p = AVPlayer(playerItem: avItem)
            player = p
            p.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

private enum SmartVideoLoader {
    static func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        let requestBox = PhotoRequestBox<PHImageRequestID> { PHImageManager.default().cancelImageRequest($0) }
        let resumeLock = NSLock()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                var resumed = false
                let id = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                    let shouldResume = resumeLock.withLock { () -> Bool in
                        guard !resumed else { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { cont.resume(returning: item) }
                }
                requestBox.set(id)
            }
        } onCancel: {
            requestBox.cancel()
        }
    }
}

/// A calm, studio-crafted Settings/Tools row: monochrome glyph (red only for destructive actions), title, and optional detail.
struct ToolLabel: View {
    let title: String
    let detail: String?
    let symbol: String
    let tint: Color

    init(_ title: String, _ detail: String? = nil, symbol: String, tint: Color) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(tint == DS.ColorToken.destructive ? DS.ColorToken.destructive : Color.primary.opacity(0.72))
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
        .accessibilityElement(children: .combine)
    }
}

#if os(iOS)
/// Ultra-dark OLED-safe screen for long first-time backups so the device stays awake without draining
/// battery or lighting up a dark room. Restores the exact previous screen brightness on exit.
private struct DimmedBackupOverlay: View {
    @ObservedObject var activity: BackupActivity
    @ObservedObject var multiCopy: MultiCopyService
    let totalBackedUp: Int
    let onWake: () -> Void
    @State private var savedBrightness: CGFloat?

    private var isActive: Bool {
        activity.isRunning || multiCopy.isRepairing
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: activity.isRunning ? "icloud.and.arrow.up" : "arrow.triangle.2.circlepath")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))

                if activity.isRunning {
                    if activity.total > 0 {
                        Text("\(activity.done.formatted()) of \(activity.total.formatted())")
                            .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                    } else {
                        Text("Backing up…")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    if let eta = activity.overallTimeLeft {
                        Text(eta)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                } else if multiCopy.isRepairing {
                    let confirmed = min(multiCopy.verifiedSecondaryItemCount, max(totalBackedUp, multiCopy.verifiedSecondaryItemCount))
                    let total = max(totalBackedUp, confirmed, 1)
                    Text("\(confirmed.formatted()) of \(total.formatted())")
                        .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Copying to \(multiCopy.secondaryProviderName)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                    if let eta = multiCopy.overallTimeLeft {
                        Text(eta)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                } else {
                    Text("Transfer complete")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.white.opacity(0.7))
                }

                Text("Tap anywhere to wake")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.32))
                    .padding(.top, 24)
            }
            .padding(32)
        }
        .statusBarHidden(true)
        .contentShape(Rectangle())
        .onTapGesture { wake() }
        .onAppear {
            if let screen = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first?.screen {
                savedBrightness = screen.brightness
                screen.brightness = min(screen.brightness, 0.06)
            }
        }
        .onDisappear { restoreBrightness() }
        .onChange(of: isActive) { _, active in
            if !active { wake() }
        }
    }

    private func restoreBrightness() {
        guard let prev = savedBrightness else { return }
        savedBrightness = nil
        if let screen = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first?.screen {
            screen.brightness = prev
        }
    }

    private func wake() {
        restoreBrightness()
        onWake()
    }
}
#endif
