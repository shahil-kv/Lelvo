import Foundation
import LelvoCore

/// Process-wide services, shared by the UI, BGTasks and App Intents.
final class AppEnvironment: @unchecked Sendable {
    static let shared = AppEnvironment()

    let store: LibraryStore
    let thumbnailCache: LRUDiskCache
    let originalsCache: LRUDiskCache
    /// The first ~1 MB of Drive videos that were opened or preloaded, still encrypted. Fast versions start from it at once
    /// next time; an original with its index at the end still waits for that.
    let videoStarts: LRUDiskCache
    let photos = PhotoLibraryService()
    let td = TDService.shared
    /// Videos waiting for their first frame; Drive uploads let them go first.
    let startingVideos = StartingVideos()
    let stagingDirectory: URL

    // Created at the end of init so access from any thread is safe.
    private(set) var library: LibraryService!
    /// The current library's storage behind the shared contract (Phase 2), nil without a library (or, for Drive, when
    /// this device isn't signed in to Google). A provider is pinned to one library: callers take it once at the start
    /// of a job, like they took `chatId`, and it refuses to act after a library switch.
    var storage: (any StorageProvider)? {
        guard let location = library.location else { return nil }
        return storageLock.withLock {
            if let current = currentStorage, current.location == location { return current.provider }
            let made: any StorageProvider
            switch location {
            case .telegram(let chatId):
                made = TelegramProvider(td: td, library: library, chatId: chatId, pacer: uploadPacer)
            case .drive(let folderId, _):
                guard let drive = makeDriveProvider(folderId: folderId) else { return nil }
                made = drive
            case .dropbox(let folderId, _):
                guard let dropbox = makeDropboxProvider(folderId: folderId) else { return nil }
                made = dropbox
            case .onedrive(let folderId, _):
                guard let onedrive = makeOneDriveProvider(folderId: folderId) else { return nil }
                made = onedrive
            case .s3:
                guard let s3 = s3Provider() else { return nil }
                made = s3
            case .webdav:
                guard let webdav = webdavProvider() else { return nil }
                made = webdav
            }
            currentStorage = (location, made)
            return made
        }
    }
    /// The provider for this channel, only while it is still the library: for jobs that took `chatId` earlier.
    func storage(for chatId: Int64) -> (any StorageProvider)? {
        storage(for: .telegram(chatId: chatId))
    }
    /// The provider for this library, only while it is still the current one: for jobs that took it earlier.
    func storage(for location: LibraryLocation) -> (any StorageProvider)? {
        guard library.location == location else { return nil }
        return storage
    }
    private let storageLock = NSLock()
    private var currentStorage: (location: LibraryLocation, provider: any StorageProvider)?
    private let driveSessions = DriveUploadSessionFile(directory: AppPaths.support)

    /// A Drive client for this device's Google sign-in; nil when not signed in or the build has no client id.
    func driveClient() -> DriveClient? {
        guard let tokens = GoogleSignIn.tokenSource() else { return nil }
        return DriveClient(transport: GoogleSignIn.transport, tokens: tokens,
                           beforeSending: { [startingVideos] in try await startingVideos.waitUntilSettled() })
    }

    /// A provider for a Drive library folder that may not be the current library (setup, verify). For the current
    /// library, use `storage`.
    func driveProvider(folderId: String) -> DriveProvider? { makeDriveProvider(folderId: folderId) }

    /// A Dropbox client for this device's Dropbox sign-in; nil when not signed in or the build has no App key.
    func dropboxClient() -> DropboxClient? {
        guard let tokens = DropboxSignIn.tokenSource() else { return nil }
        return DropboxClient(transport: DropboxSignIn.transport, tokens: tokens)
    }

    /// A provider for a Dropbox library folder.
    func dropboxProvider(folderId: String) -> DropboxProvider? { makeDropboxProvider(folderId: folderId) }

    /// A OneDrive client for this device's Microsoft sign-in; nil when not signed in or the build has no Client ID.
    func onedriveClient() -> OneDriveClient? {
        guard let tokens = OneDriveSignIn.tokenSource() else { return nil }
        return OneDriveClient(transport: OneDriveSignIn.transport, tokens: tokens)
    }

    /// A provider for a OneDrive library folder.
    func onedriveProvider(folderId: String) -> OneDriveProvider? { makeOneDriveProvider(folderId: folderId) }

    /// A provider for a secondary Telegram copy channel (Multi-Copy when a cloud provider is primary).
    func telegramProvider(chatId: Int64) -> TelegramProvider {
        TelegramProvider(td: td, library: library, chatId: chatId, pacer: uploadPacer, pinToCurrentLibrary: false)
    }

    /// A ready-to-use S3-compatible `StorageProvider` (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO)
    /// using `BackgroundS3Transport` so iOS uploads hand off to `nsurlsessiond`.
    func s3Provider() -> S3Provider? {
        guard let (config, credentials) = S3ConnectionService.loadSavedConfigAndCredentials() else { return nil }
        return S3Provider(config: config, credentials: credentials, transport: BackgroundS3Transport())
    }

    /// A ready-to-use WebDAV `StorageProvider` (Nextcloud, Synology NAS, Hetzner Storage Box, custom server)
    /// using `BackgroundDriveTransport` so iOS uploads hand off to `nsurlsessiond`.
    func webdavProvider() -> WebDAVProvider? {
        guard let (config, credentials) = WebDAVConnectionService.loadSavedConfigAndCredentials() else { return nil }
        return WebDAVProvider(config: config, credentials: credentials, transport: BackgroundDriveTransport())
    }

    private func makeDriveProvider(folderId: String) -> DriveProvider? {
        guard let client = driveClient() else { return nil }
        let store = self.store
        return DriveProvider(client: client, folderId: folderId, sessions: driveSessions,
                             // An empty listing of a library this device has items from is an error, never "all gone".
                             // One grouped count, not a read of the library; when the index can't say, assume it had items.
                             hadItems: {
                                 guard let c = try? store.counts() else { return true }
                                 return (c[.backedUp] ?? 0) + (c[.trashed] ?? 0) > 0
                             },
                             forgetSignIn: { GoogleSignIn.forget() })
    }

    private func makeDropboxProvider(folderId: String) -> DropboxProvider? {
        guard let client = dropboxClient() else { return nil }
        let store = self.store
        return DropboxProvider(client: client, folderId: folderId,
                               hadItems: {
                                   guard let c = try? store.counts() else { return true }
                                   return (c[.backedUp] ?? 0) + (c[.trashed] ?? 0) > 0
                               },
                               forgetSignIn: { DropboxSignIn.forget() })
    }

    private func makeOneDriveProvider(folderId: String) -> OneDriveProvider? {
        guard let client = onedriveClient() else { return nil }
        let store = self.store
        return OneDriveProvider(client: client, folderId: folderId,
                                hadItems: {
                                    guard let c = try? store.counts() else { return true }
                                    return (c[.backedUp] ?? 0) + (c[.trashed] ?? 0) > 0
                                },
                                forgetSignIn: { OneDriveSignIn.forget() })
    }
    private(set) var uploadPacer: TelegramUploadPacer!
    private(set) var reader: MediaReader!
    private(set) var uploader: CloudUploader!
    private(set) var engine: BackupEngine!
    private(set) var media: CloudMediaService!
    private(set) var freeUpSpace: FreeUpSpaceService!
    private(set) var similar: SimilarPhotosService!
    private(set) var smartCleanup: SmartCleanupService!
    private(set) var search: SearchService!
    private(set) var secondCopy: SecondCopyService!
    private(set) var importer: TakeoutImporter!

    private init() {
        Prefs.registerDefaults()
        let fm = FileManager.default
        let support = AppPaths.support
        let caches = AppPaths.caches
        stagingDirectory = support.appendingPathComponent("Staging", isDirectory: true)
        try? fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var stagingURL = stagingDirectory
        try? stagingURL.setResourceValues(excluded)

        store = LibraryStore.openOrFallback(url: support.appendingPathComponent("Library.sqlite"))
        // The index is rebuilt from Telegram after a restore; keep its file names and locations out of device backups.
        for name in ["Library.sqlite", "Library.sqlite-wal", "Library.sqlite-shm"] {
            var url = support.appendingPathComponent(name)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        thumbnailCache = LRUDiskCache(directory: caches.appendingPathComponent("Thumbnails"), capacity: Prefs.thumbnailCacheBytes)
        originalsCache = LRUDiskCache(directory: caches.appendingPathComponent("Originals"), capacity: Prefs.mediaCacheBytes)
        videoStarts = LRUDiskCache(directory: caches.appendingPathComponent("VideoStarts"), capacity: 150 << 20)

        library = LibraryService(td: td, store: store)
        reader = MediaReader(td: td, library: library, videoStarts: videoStarts)
        uploader = CloudUploader(td: td, library: library, staging: stagingDirectory)
        engine = BackupEngine(environment: self)
        uploadPacer = TelegramUploadPacer(acquire: { [engine = engine!] in try await engine.acquireProviderSlot() },
                                          release: { [engine = engine!] in engine.releaseProviderSlot() },
                                          beforeSend: { [engine = engine!] in try await engine.waitBeforeSending() },
                                          onSuccess: { [engine = engine!] in engine.recordSendSuccess() })
        media = CloudMediaService(environment: self)
        freeUpSpace = FreeUpSpaceService(environment: self)
        similar = SimilarPhotosService(photos: photos, store: store, media: { [unowned self] in self.media })
        smartCleanup = SmartCleanupService(photos: photos, store: store)
        search = SearchService(store: store, photos: photos, media: { [unowned self] in self.media })
        secondCopy = SecondCopyService(environment: self)
        importer = TakeoutImporter(environment: self)
        uploader.storage = { [unowned self] in self.storage(for: $0) }
        SemanticModelManager.activateInstalledMobileCLIPIfReady()
    }

    /// True only for a Telegram library (or when no cloud folder location is set yet): cloud providers (Drive,
    /// Dropbox, OneDrive) never start TDLib or depend on Telegram's sign-in state (D-008).
    var usesTelegram: Bool {
        guard !library.hasUnreadableLocation else { return false }
        guard let kind = library.location?.kind else { return true }
        return kind == .telegram
    }

    /// Forgets the provider made for the current library, so the next call makes a new one (after a Google sign-in or
    /// sign-out: a cached Drive provider would keep the old account's token until it expired).
    func dropStorageCache() { storageLock.withLock { currentStorage = nil } }

    /// Waits until the library's storage can answer: TDLib's session for a Telegram library. A Drive library needs no
    /// wait (its provider gets a token on its first call), and must never start TDLib (D-008: nothing talks to Telegram
    /// without a reason).
    func waitForStorage(timeout: TimeInterval) async throws {
        guard usesTelegram else { return }
        try await td.waitUntilReady(timeout: timeout)
    }

    /// Signed in to the library's storage (Telegram keys for a channel), library chosen and (if encrypted) unlocked.
    var isConfigured: Bool { (!usesTelegram || TDCredentials.load() != nil) && library.isConfigured && library.isUnlocked }

    /// Trims every cache to its cap, including TDLib's own file cache.
    func enforceCacheLimits() async {
        thumbnailCache.setCapacity(Prefs.thumbnailCacheBytes)
        originalsCache.setCapacity(Prefs.mediaCacheBytes)
        if td.isReady { await td.optimizeStorage(maxBytes: Prefs.mediaCacheBytes) }
        await Task.detached(priority: .utility) {
            Self.removeOldShareCopies()
            Self.removeStaleStagingFiles()
        }.value
    }

    /// Temporary export, encode and encrypted-part folders a run left behind when the app was closed or killed mid-way
    /// (a finished or failed run removes its own). When no backup is running, orphaned `raw` and `up-*` folders are
    /// reclaimed right away instead of sitting for hours on low-storage phones; while a backup is active, a 2-hour
    /// guard leaves active uploads alone.
    private static func removeStaleStagingFiles(olderThan age: TimeInterval = 2 * 60 * 60) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let env = AppEnvironment.shared
        let staging = env.stagingDirectory
        let idleAge: TimeInterval = env.engine.hasActiveUploadWork ? age : 0
        let raw = staging.appendingPathComponent("raw", isDirectory: true)
        for url in (try? fm.contentsOfDirectory(at: raw, includingPropertiesForKeys: keys)) ?? [] {
            let date = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
            if idleAge == 0 || (date.map { Date().timeIntervalSince($0) > idleAge } ?? true) {
                try? fm.removeItem(at: url)
            }
        }
        // Also reap orphaned `Staging/up-<UUID>/` part directories leaked when iOS kills the process mid-upload.
        for url in (try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: keys)) ?? [] where url.lastPathComponent.hasPrefix("up-") {
            let date = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
            if idleAge == 0 || (date.map { Date().timeIntervalSince($0) > idleAge } ?? true) {
                try? fm.removeItem(at: url)
            }
        }
        // Reap abandoned Takeout/folder import extraction folders.
        for url in (try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: keys)) ?? [] where url.lastPathComponent.hasPrefix("import-") {
            let date = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
            if let date, Date().timeIntervalSince(date) > age { try? fm.removeItem(at: url) }
        }
        // Reap orphaned multi-copy transfer files left behind if the app was killed mid-mirror.
        // Keep `mc-handoff` intact during an active pipelined backup/copy; stale entries age out after `age`.
        let mcActive = MultiCopyService.isMirroringSnapshot || MultiCopyService.isSecondCopyPipelineEnabledSnapshot
        let mcIdleAge: TimeInterval = mcActive ? age : 0
        for url in (try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: keys)) ?? [] where url.lastPathComponent.hasPrefix("mc-") {
            let date = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
            if mcIdleAge == 0 || (date.map { Date().timeIntervalSince($0) > mcIdleAge } ?? true) {
                try? fm.removeItem(at: url)
            }
        }
        KeptPart.prune(in: staging)
    }

    /// Bytes currently used by temporary upload staging (`raw`, `up-*`, `kept`, `import-*`).
    func stagingUsage() -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: stagingDirectory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e { total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// Reclaims temporary upload staging when no backup or import is running (called from Settings → Storage → Clear).
    func clearStagingIfIdle() {
        Self.removeOldShareCopies(olderThan: 0)
        let active = engine.hasActiveUploadWork
        Self.removeStaleStagingFiles(olderThan: active ? 2 * 60 * 60 : 0)
        guard !active else { return }
        let kept = stagingDirectory.appendingPathComponent("kept", isDirectory: true)
        try? FileManager.default.removeItem(at: kept)
    }

    /// Sharing copies the whole file so it carries its real name, and the system can't say when the share ended. A
    /// few big videos would otherwise sit in temporary storage. A day leaves any share in progress alone.
    static func removeOldShareCopies(olderThan age: TimeInterval = 24 * 60 * 60) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let found = (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: keys)) ?? []
        for url in found where url.lastPathComponent.hasPrefix("Share-") {
            let date = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
            if age == 0 || (date.map { Date().timeIntervalSince($0) > age } ?? true) { try? fm.removeItem(at: url) }
        }
    }

    /// Moves to another library channel: stops the backup, swaps the local index for the chosen library's, and
    /// re-links this device's photos to it. A library opened before on this device switches instantly from its
    /// saved index while Telegram is re-scanned in the background; a new one is scanned first (a few seconds).
    func switchLibrary(to chatId: Int64, passphrase: String?) async throws {
        let t0 = Date()
        func lap(_ step: String) { appLog(String(format: "Switch timing: %@ at %.2f s", step, Date().timeIntervalSince(t0))) }
        // Before anything is stopped or forgotten: a wrong passphrase must leave the open library unlocked.
        let verified = try await library.verify(chatId: chatId, secret: passphrase)
        lap("header read")
        engine.stopForLibrarySwitch()
        for _ in 0..<40 where engine.isRunning { try? await Task.sleep(nanoseconds: 250_000_000) }
        if let current = library.chatId { LibrarySnapshots.save(chatId: current, items: (try? store.allItems()) ?? []) }
        lap("backup stopped, current index saved")
        await TrashSync.shared.sendBeforeLeaving()
        await MetaSync.shared.sendBeforeLeaving()
        await LinkedDevicesService.shared.removeCurrentDeviceBeforeLeaving()
        TrashSync.shared.resetState()
        let previousChat = library.chatId
        if let previousChat { LibrarySnapshots.saveChoices(chatId: previousChat, store: store) }
        reader.forgetCaches()
        dropStorageCache()
        clearCachesForLibrarySwitch()
        if let verified {
            library.use(verified)
        } else {
            // A channel without a header; nothing to unlock. On failure the previous library is chosen again
            // (re-reading its header clears its key, so this path stays for headerless channels only).
            library.forget()
            do {
                _ = try await library.useExisting(chatId: chatId)
            } catch {
                if let previousChat { _ = try? await library.useExisting(chatId: previousChat) }
                throw error
            }
        }
        try store.deleteAll()
        if LibrarySnapshots.restoreChoices(chatId: chatId, store: store) {
            TrashSync.shared.schedule()
            MetaSync.shared.schedule()
        }
        if let saved = LibrarySnapshots.load(chatId: chatId), !saved.isEmpty {
            try store.upsert(saved)
            await MainActor.run {
                LockedFolderStore.shared.reloadForLibrary()
                MultiCopyService.shared.reloadForCurrentLibrary()
                LinkedDevicesService.shared.reloadForCurrentLibrary()
                SecondCopyActivity.shared.reset()
                BackupActivity.shared.lastSummary = nil
                BackupActivity.shared.message = nil
                TrashSync.shared.startForegroundPolling()
            }
            lap("saved index restored (\(saved.count) items)")
            Task.detached(priority: .utility) { [self] in
                let summary = try? await library.scan(full: true)
                let linked = engine.relinkRestoredItems()
                _ = await TrashSync.shared.afterCatchUp()
                appLog("Switched library (background re-scan): \(summary?.items ?? -1) items, \(linked) linked to this \(Device.name)")
            }
            return
        }
        let summary = try await library.scan(full: true)
        _ = await TrashSync.shared.afterCatchUp()
        await MainActor.run {
            LockedFolderStore.shared.reloadForLibrary()
            MultiCopyService.shared.reloadForCurrentLibrary()
            BackupActivity.shared.lastSummary = nil
            BackupActivity.shared.message = nil
            TrashSync.shared.startForegroundPolling()
        }
        lap("scanned")
        appLog("Switched library: \(summary.items) items")
        Task.detached(priority: .utility) { [self] in
            let linked = engine.relinkRestoredItems()
            if linked > 0 { appLog("Linked \(linked) restored items to this \(Device.name)") }
        }
    }

    /// Creates a new, empty library and makes it the current one (the local index of the old one is cleared;
    /// both libraries stay in the cloud).
    /// Returns the new library's recovery key (encrypted libraries), to show once.
    func createLibraryAndSwitch(title: String, passphrase: String?) async throws -> RecoveryKey? {
        if case .s3? = library.location {
            throw LibraryError.noLibrary
        }
        if case .webdav? = library.location {
            throw LibraryError.noLibrary
        }
        engine.stopForLibrarySwitch()
        for _ in 0..<40 where engine.isRunning { try? await Task.sleep(nanoseconds: 250_000_000) }
        // Preserve the outgoing Telegram library's index snapshot so switching back later is instant.
        if let currentChat = library.chatId {
            LibrarySnapshots.save(chatId: currentChat, items: (try? store.allItems()) ?? [])
        }
        await TrashSync.shared.sendBeforeLeaving()
        await MetaSync.shared.sendBeforeLeaving()
        await LinkedDevicesService.shared.removeCurrentDeviceBeforeLeaving()
        TrashSync.shared.resetState()
        if let current = library.location?.key { LibrarySnapshots.saveChoices(libraryKey: current, store: store) }
        // Made first: if that fails, the current library and its index stay exactly as they were.
        let recovery: RecoveryKey?
        if usesTelegram {
            recovery = try await library.createLibrary(title: title, passphrase: passphrase).recoveryKey
        } else if let kind = library.location?.kind, kind == .dropbox || kind == .onedrive {
            guard let passphrase else { throw LibraryError.locked }
            recovery = try await library.createCloudLibrary(kind: kind, title: title, passphrase: passphrase).1
        } else {
            // A Drive library's new library goes in the same Google Drive; Drive libraries are always encrypted.
            guard let passphrase else { throw LibraryError.locked }
            recovery = try await library.createDriveLibrary(title: title, passphrase: passphrase).1
        }
        dropStorageCache()
        try store.deleteAll()
        reader.forgetCaches()
        videoStarts.clear()
        await MainActor.run {
            LockedFolderStore.shared.reloadForLibrary()
            MultiCopyService.shared.reloadForCurrentLibrary()
            BackupActivity.shared.lastSummary = nil
            BackupActivity.shared.message = nil
            TrashSync.shared.startForegroundPolling()
        }
        appLog("Created and switched to a new library")
        return recovery
    }

    /// Switches to another Drive library in the same Google account, checked first (header, passphrase) so a wrong
    /// passphrase leaves the open library as it is. Then the index is rebuilt from the new library.
    func switchLibrary(toDrive target: DriveProvider.Library, passphrase: String?) async throws {
        guard let verified = try await library.verify(drive: target, secret: passphrase) else { throw LibraryError.noLibrary }
        engine.stopForLibrarySwitch()
        for _ in 0..<40 where engine.isRunning { try? await Task.sleep(nanoseconds: 250_000_000) }
        await TrashSync.shared.sendBeforeLeaving()
        await MetaSync.shared.sendBeforeLeaving()
        await LinkedDevicesService.shared.removeCurrentDeviceBeforeLeaving()
        TrashSync.shared.resetState()
        if let current = library.location?.key { LibrarySnapshots.saveChoices(libraryKey: current, store: store) }
        reader.forgetCaches()
        dropStorageCache()
        clearCachesForLibrarySwitch()
        library.use(verified)
        try store.deleteAll()
        let restoredWaiting = LibrarySnapshots.restoreChoices(libraryKey: verified.location.key, store: store)
        let summary = try await library.scan(full: true)
        _ = await TrashSync.shared.afterCatchUp()
        if restoredWaiting { TrashSync.shared.schedule(); MetaSync.shared.schedule() }
        await MainActor.run {
            LockedFolderStore.shared.reloadForLibrary()
            MultiCopyService.shared.reloadForCurrentLibrary()
            BackupActivity.shared.lastSummary = nil
            BackupActivity.shared.message = nil
            TrashSync.shared.startForegroundPolling()
        }
        appLog("Switched Drive library: \(summary.items) items")
        Task.detached(priority: .utility) { [self] in
            let linked = engine.relinkRestoredItems()
            if linked > 0 { appLog("Linked \(linked) restored items to this \(Device.name)") }
        }
    }

    /// Switches to another Dropbox or OneDrive library in the same account.
    func switchLibrary(toCloud target: CloudFolderCatalog.Library, passphrase: String?) async throws {
        guard let verified = try await library.verify(cloud: target, secret: passphrase) else { throw LibraryError.noLibrary }
        engine.stopForLibrarySwitch()
        for _ in 0..<40 where engine.isRunning { try? await Task.sleep(nanoseconds: 250_000_000) }
        await TrashSync.shared.sendBeforeLeaving()
        await MetaSync.shared.sendBeforeLeaving()
        await LinkedDevicesService.shared.removeCurrentDeviceBeforeLeaving()
        TrashSync.shared.resetState()
        if let current = library.location?.key { LibrarySnapshots.saveChoices(libraryKey: current, store: store) }
        reader.forgetCaches()
        dropStorageCache()
        clearCachesForLibrarySwitch()
        library.use(verified)
        try store.deleteAll()
        let restoredWaiting = LibrarySnapshots.restoreChoices(libraryKey: verified.location.key, store: store)
        let summary = try await library.scan(full: true)
        _ = await TrashSync.shared.afterCatchUp()
        if restoredWaiting { TrashSync.shared.schedule(); MetaSync.shared.schedule() }
        await MainActor.run {
            LockedFolderStore.shared.reloadForLibrary()
            MultiCopyService.shared.reloadForCurrentLibrary()
            BackupActivity.shared.lastSummary = nil
            BackupActivity.shared.message = nil
            TrashSync.shared.startForegroundPolling()
        }
        appLog("Switched \(StorageWords(kind: target.kind).name) library: \(summary.items) items")
        Task.detached(priority: .utility) { [self] in
            let linked = engine.relinkRestoredItems()
            if linked > 0 { appLog("Linked \(linked) restored items to this \(Device.name)") }
        }
    }

    /// Clears all in-memory and on-disk decrypted media caches and in-flight handoff/upload sessions when switching
    /// libraries so nothing from the previous library can linger or appear in the new one.
    private func clearCachesForLibrarySwitch() {
        ThumbnailPipeline.shared.clearMemory()
        ThumbHashImages.shared.clearMemory()
        thumbnailCache.clear()
        originalsCache.clear()
        videoStarts.clear()
        driveSessions.clearAll()
        LocalMirrorHandoff.clearAll(in: stagingDirectory)
    }

    /// Wipes local state (sign out / reset). The cloud library is not touched.
    /// `keepingChoices`: the user didn't ask for this (the session ended elsewhere), so signing in to the same library
    /// again must not undo their deletes.
    /// `onLocalWipeComplete`: invoked on the main actor the moment SQLite, caches, Keychain, and defaults are clean
    /// (before waiting on slower TDLib network teardown) so the UI performs one clean, glitch-free transition.
    func resetEverything(
        keepingChoices: Bool = false,
        preserveIntroDone: Bool = false,
        onLocalWipeComplete: (@MainActor @Sendable () -> Void)? = nil
    ) async {
        appLog("Reset this \(Device.name): signing out and removing Lelvo's local data")
        DemoMode.exit()
        // Stop uploads before the session goes; the paused flag is wiped with the other settings below.
        engine.pause()
        for _ in 0..<8 where engine.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        // The second copy's folder isn't touched; only the setting goes, with the others below.
        secondCopy.cancelRun()
        await MainActor.run { MultiCopyService.shared.resetAllLocalData() }
        search.reset()
        SemanticSearchService.shared.reset()
        await MainActor.run { ShareLinkService.shared.reset() }
        await MainActor.run { SharedAlbumService.shared.reset() }
        await MainActor.run { S3ConnectionService.shared.clear() }
        await MainActor.run { WebDAVConnectionService.shared.clear() }
        await MainActor.run { PeopleStore.shared.reset() }
        await TrashSync.shared.sendBeforeLeaving()
        await MetaSync.shared.sendBeforeLeaving()
        await LinkedDevicesService.shared.removeCurrentDeviceBeforeLeaving()
        TrashSync.shared.resetState()
        dropStorageCache()
        if keepingChoices, let current = library.location?.key { LibrarySnapshots.saveChoices(libraryKey: current, store: store) }
        // Clear library location, local SQLite index, in-memory thumbnail caches, disk caches, Keychain, and defaults
        // BEFORE transitioning the UI so the signed-out Photos grid never flashes old cloud items or stale settings.
        library.forget()
        try? store.deleteAll()
        ThumbnailPipeline.shared.clearMemory()
        ThumbHashImages.shared.clearMemory()
        thumbnailCache.clear()
        originalsCache.clear()
        videoStarts.clear()
        reader.forgetCaches()
        driveSessions.clearAll()
        LocalMirrorHandoff.clearAll(in: stagingDirectory)
        try? FileManager.default.removeItem(at: stagingDirectory)
        try? FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let kept = KeychainStore.wipe()
        LibrarySnapshots.removeAll(keepingChoices: keepingChoices)
        // Every setting, not a list of them: anything left made the next start skip sign-in steps.
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        // Immediately restore default preferences (`wifiOnly`, `streamingCopies`, `keepAwakeDuringBackup`, etc.)
        // so the app never runs with all-false defaults until next launch.
        Prefs.registerDefaults()
        if preserveIntroDone {
            UserDefaults.standard.set(true, forKey: Prefs.Key.introDone)
        }
        await MainActor.run {
            LockedFolderStore.shared.reloadForLibrary()
            BackupActivity.shared.reset()
            SecondCopyActivity.shared.reset()
            onLocalWipeComplete?()
        }
        // Finish slower TDLib local data teardown in the background after the UI has already transitioned cleanly.
        await td.destroyLocalData()
        if kept.isEmpty {
            appLog("Reset finished")
        } else {
            // Stored by another build of the app; they're no longer used (see LibraryService.keys).
            AppLog.shared.warn("Reset finished; the Keychain didn't let go of: \(kept.map(\.rawValue).joined(separator: ", "))")
        }
    }
}

/// Each library's local index, saved when switching away, so switching back shows everything at once.
/// Contains the same metadata as Library.sqlite (names, dates, Telegram ids), never photo contents.
enum LibrarySnapshots {
    private static var directory: URL {
        let dir = AppPaths.support.appendingPathComponent("Libraries", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var url = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        return dir
    }

    private static func url(_ chatId: Int64) -> URL { directory.appendingPathComponent("\(chatId).json") }

    static func save(chatId: Int64, items: [MediaItem]) {
        // Only what's in the cloud belongs to the library (Recently Deleted included); queued uploads stay with the
        // device's backup queue.
        let cloud = items.filter { $0.status == .backedUp || $0.status == .trashed }
        guard !cloud.isEmpty, let data = try? JSONEncoder().encode(cloud) else { return }
        try? data.write(to: url(chatId), options: .atomic)
    }

    static func load(chatId: Int64) -> [MediaItem]? {
        guard let data = try? Data(contentsOf: url(chatId)) else { return nil }
        return try? JSONDecoder().decode([MediaItem].self, from: data)
    }

    /// What only this device knows about a library and the index can't rebuild from the channel: photos deleted from the
    /// backup on purpose, and changes not sent yet. A lost recover would let an older delete note put the photo back.
    private struct Choices: Codable {
        var offBackup: [String]
        var waiting: [String: [String]]
        /// Favorites and albums not sent yet: item → key (`fav`, `a:` and a name) → value. Absent in older files.
        var meta: [String: [String: Bool]]?
    }

    private static let choicesPrefix = "choices-"
    private static func choicesURL(_ libraryKey: String) -> URL {
        // Telegram keys are numeric chat IDs (unchanged filename); Drive keys replace ":" so the filename stays portable.
        let safe = libraryKey.replacingOccurrences(of: ":", with: "-")
        return directory.appendingPathComponent("\(choicesPrefix)\(safe).json")
    }

    static func saveChoices(chatId: Int64, store: LibraryStore) {
        saveChoices(libraryKey: String(chatId), store: store)
    }

    static func saveChoices(libraryKey: String, store: LibraryStore) {
        guard let offBackup = try? store.offBackupKeys(), let waiting = try? store.queuedTrashChanges(libraryKey: libraryKey),
              let meta = try? store.queuedMetaChanges(libraryKey: libraryKey) else { return }
        guard !offBackup.isEmpty || !waiting.isEmpty || !meta.isEmpty else {
            try? FileManager.default.removeItem(at: choicesURL(libraryKey))
            return
        }
        let choices = Choices(offBackup: offBackup, waiting: Dictionary(uniqueKeysWithValues: waiting.map { ($0.key.rawValue, $0.value) }),
                              meta: meta.mapValues { keys in Dictionary(uniqueKeysWithValues: keys.map { ($0.key.stored, $0.value) }) })
        guard let data = try? JSONEncoder().encode(choices) else { return }
        try? data.write(to: choicesURL(libraryKey), options: .atomic)
    }

    /// Returns whether changes are waiting to be sent.
    @discardableResult
    static func restoreChoices(chatId: Int64, store: LibraryStore) -> Bool {
        restoreChoices(libraryKey: String(chatId), store: store)
    }

    /// Returns whether changes are waiting to be sent.
    @discardableResult
    static func restoreChoices(libraryKey: String, store: LibraryStore) -> Bool {
        guard let data = try? Data(contentsOf: choicesURL(libraryKey)), let choices = try? JSONDecoder().decode(Choices.self, from: data) else { return false }
        try? store.restoreOffBackupKeys(choices.offBackup)
        var waiting = false
        for (op, ids) in choices.waiting {
            guard let op = TrashLog.Op(rawValue: op), !ids.isEmpty, (try? store.queueTrashChange(op, itemIds: ids, libraryKey: libraryKey)) != nil else { continue }
            waiting = true
        }
        let meta = (choices.meta ?? [:]).mapValues { keys in
            Dictionary(uniqueKeysWithValues: keys.compactMap { k, v in MetaLog.Key(stored: k).map { ($0, v) } })
        }.filter { !$0.value.isEmpty }
        if !meta.isEmpty, (try? store.queueMetaChanges(meta, libraryKey: libraryKey)) != nil { waiting = true }
        return waiting
    }

    static func removeAll(keepingChoices: Bool = false) {
        guard keepingChoices else { try? FileManager.default.removeItem(at: directory); return }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !file.lastPathComponent.hasPrefix(choicesPrefix) { try? FileManager.default.removeItem(at: file) }
    }
}
