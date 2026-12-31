package app.lelvo.android

import android.app.Application
import app.lelvo.android.background.AutoStart
import app.lelvo.android.background.BackupScheduler
import app.lelvo.android.background.BackupTileService
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import android.os.Build
import android.util.Log
import app.lelvo.core.support.AppLog
import app.lelvo.data.CoreCheck
import app.lelvo.data.DemoMode
import app.lelvo.data.LibraryScanner
import app.lelvo.data.Prefs
import app.lelvo.data.LibraryService
import app.lelvo.data.index.IndexDatabase
import app.lelvo.data.index.LibraryStore
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.imageDecoderEnabled
import coil3.video.VideoFrameDecoder
import app.lelvo.data.SecretStore
import app.lelvo.telegram.AuthStep
import app.lelvo.telegram.TdClient
import app.lelvo.telegram.TdFiles
import app.lelvo.telegram.TelegramConfig
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Creates the services once per process; screens and background work share them (like iOS AppEnvironment). */
class LelvoApp : Application(), SingletonImageLoader.Factory {
    private val io = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.IO)
    lateinit var secrets: SecretStore private set
    lateinit var telegram: TdClient private set
    lateinit var drive: app.lelvo.data.storage.DriveBridge private set
    lateinit var library: LibraryService private set
    lateinit var store: LibraryStore private set
    lateinit var demo: DemoMode private set
    lateinit var prefs: Prefs private set
    lateinit var plus: app.lelvo.data.PlusStore private set
    lateinit var multiCopy: app.lelvo.data.MultiCopyService private set
    lateinit var semanticSearch: app.lelvo.data.SemanticSearchService private set
    lateinit var shareLinks: app.lelvo.data.ShareLinkService private set
    lateinit var s3: app.lelvo.data.S3ConnectionService private set
    lateinit var webdav: app.lelvo.data.WebDAVConnectionService private set
    lateinit var lockedFolder: app.lelvo.data.LockedFolderStore private set
    lateinit var people: app.lelvo.data.PeopleStore private set
    lateinit var files: TdFiles private set
    lateinit var scanner: LibraryScanner private set
    lateinit var coreCheck: CoreCheck private set
    lateinit var model: AppModel private set
    lateinit var photos: app.lelvo.data.media.PhotoAccess private set
    lateinit var linker: app.lelvo.data.media.PhotoLinker private set
    lateinit var reader: app.lelvo.data.media.MediaReader private set
    lateinit var media: app.lelvo.data.media.CloudMedia private set
    lateinit var positions: app.lelvo.data.media.PlaybackPositions private set
    lateinit var saver: app.lelvo.data.media.PhoneSaver private set
    lateinit var details: app.lelvo.data.media.MediaDetailsReader private set
    lateinit var motion: app.lelvo.data.media.MotionVideos private set
    lateinit var search: app.lelvo.data.search.SearchService private set
    lateinit var uploads: app.lelvo.telegram.TdUploads private set
    lateinit var storage: app.lelvo.data.storage.ActiveStorage private set
    lateinit var backup: app.lelvo.data.backup.BackupEngine private set
    lateinit var freeUpSpace: app.lelvo.data.backup.FreeUpSpaceService private set
    lateinit var duplicates: app.lelvo.data.backup.Duplicates private set
    lateinit var similar: app.lelvo.data.backup.SimilarPhotosService private set
    lateinit var smartCleanup: app.lelvo.data.backup.SmartCleanupService private set
    lateinit var secondCopy: app.lelvo.data.backup.SecondCopyService private set
    lateinit var sync: app.lelvo.data.sync.NoteSync private set
    lateinit var linkedDevices: app.lelvo.data.LinkedDevicesService private set
    lateinit var choices: app.lelvo.data.sync.LibraryChoices private set
    /** Monotonic start time of `onCreate`, for cold-start timing logs across devices. */
    var processStartMs: Long = 0L
        private set
    /** The launch opening plays once per process (cold start only). */
    var openingPlayed = false
    private var startedActivities = 0
    /** An activity of Lelvo is on screen; background runs then leave the summary to the app. */
    val isOnScreen: Boolean get() = startedActivities > 0

    override fun onCreate() {
        val t0 = android.os.SystemClock.elapsedRealtime()
        processStartMs = t0
        super.onCreate()
        // Logs stay out of Android backup, like the secrets; only the user shares them (Settings → Logs).
        AppLog.debugEnabled = BuildConfig.DEBUG
        AppLog.install(
            dir = java.io.File(noBackupFilesDir, "logs"),
            secrets = { listOf(BuildConfig.TELEGRAM_API_HASH).filter { it.isNotBlank() } },
            // Debug builds echo to logcat, like iOS prints to the device console in Debug.
            echo = if (BuildConfig.DEBUG) { level, line ->
                when (level) {
                    AppLog.Level.INFO -> Log.i("Lelvo", line)
                    AppLog.Level.WARN -> Log.w("Lelvo", line)
                    AppLog.Level.ERROR -> Log.e("Lelvo", line)
                }
            } else null,
        )
        CrashReports.install(this)
        secrets = SecretStore(this)
        val tSecrets = android.os.SystemClock.elapsedRealtime()
        val config = BuildConfig.TELEGRAM_API_ID.takeIf { it != 0 && BuildConfig.TELEGRAM_API_HASH.isNotBlank() }?.let {
            TelegramConfig(
                apiId = it,
                apiHash = BuildConfig.TELEGRAM_API_HASH,
                useTestDc = BuildConfig.TELEGRAM_TEST_DC,
                dataDir = noBackupFilesDir,
                cacheDir = cacheDir,
                // Shown in Telegram → Settings → Devices. Keep a clean generic name across all devices.
                deviceModel = "Android",
                systemVersion = "Android ${android.os.Build.VERSION.RELEASE}",
                appVersion = BuildConfig.VERSION_NAME,
                languageCode = Locale.getDefault().language.ifBlank { "en" },
            )
        }
        telegram = TdClient(config, secrets.telegramDatabaseKeys())
        drive = app.lelvo.data.storage.DriveBridgeFactory.create(this, noBackupFilesDir, secrets)
        s3 = app.lelvo.data.S3ConnectionService(this)
        webdav = app.lelvo.data.WebDAVConnectionService(this)
        library = LibraryService(
            this,
            telegram,
            secrets,
            drive,
            s3Provider = { s3.provider() },
            webdavProvider = { webdav.provider() },
        )
        // Nothing talks to Telegram before a Telegram library is set up (D-008, bug #2).
        if (library.isConfigured && library.usesTelegram) telegram.start()
        val tStorage = android.os.SystemClock.elapsedRealtime()
        store = LibraryStore(IndexDatabase.open(this))
        val tStore = android.os.SystemClock.elapsedRealtime()
        demo = DemoMode(this, store)
        prefs = Prefs(this)
        // A run that never wrote its record was ended with the process (Android's kill, a force stop): count it.
        prefs.recordKilledRuns().takeIf { it > 0 }?.let { AppLog.info("Backup runs ended with the last process: $it") }
        plus = app.lelvo.data.PlusStore(this, isDebugBuild = BuildConfig.DEBUG)
        lockedFolder = app.lelvo.data.LockedFolderStore(this).also {
            it.reloadForLibrary(library.location?.key)
            it.initAppLock(prefs.appLockEnabled)
        }
        files = TdFiles(telegram)
        uploads = app.lelvo.telegram.TdUploads(telegram, files)
        val pacer = app.lelvo.data.storage.TelegramUploadPacer(
            beforeSend = { backup.waitForFlood() },
            isFreshSession = { library.usesTelegram && telegram.isFreshLoginSession },
        )
        storage = app.lelvo.data.storage.ActiveStorage(
            td = telegram,
            files = files,
            uploads = uploads,
            library = library,
            pacer = pacer,
            drive = drive,
            s3Provider = { s3.provider() },
            webdavProvider = { webdav.provider() },
            // Bug #9: one COUNT query; if the index can't say, assume it had items so an empty listing never wipes it.
            hadItems = { kotlinx.coroutines.runBlocking { runCatching { store.hasBackedUpOrTrashed() }.getOrDefault(true) } },
        )
        multiCopy = app.lelvo.data.MultiCopyService(
            this,
            library,
            store,
            plus,
            drive,
            s3Provider = { s3.provider() },
            webdavProvider = { webdav.provider() },
        ) { storage.current() }
        semanticSearch = app.lelvo.data.SemanticSearchService(this, store, plus)
        shareLinks = app.lelvo.data.ShareLinkService(this, plus, drive)
        linkedDevices = app.lelvo.data.LinkedDevicesService(
            context = this,
            library = library,
            storage = storage,
            appVersion = BuildConfig.VERSION_NAME,
            onRevokedCurrentDevice = {
                kotlinx.coroutines.MainScope().launch {
                    app.lelvo.android.shell.Messages.show(
                        app.lelvo.android.shell.Messages.Style.Failure,
                        "Signed out",
                        "This device was removed from your library.",
                    )
                    model.reset()
                }
            },
        )
        library.onLibraryUnlocked = { loc -> linkedDevices.recordLocalUnlock(loc) }
        scanner = LibraryScanner(files, library, store, telegram, storage).also { scanner ->
            scanner.onMetaApplied = {
                kotlinx.coroutines.MainScope().launch(Dispatchers.IO) {
                    lockedFolder.refreshSynced(store)
                }
            }
            scanner.onDeviceObjectsScanned = { objs, full, loc, key ->
                linkedDevices.ingest(objs, full, loc, key)
            }
            scanner.follow()
        }
        linkedDevices.reloadForCurrentLibrary()
        kotlinx.coroutines.MainScope().launch(Dispatchers.IO) {
            lockedFolder.refreshSynced(store)
        }
        coreCheck = CoreCheck(files, library, scanner, store)
        photos = app.lelvo.data.media.PhotoAccess(this)
        people = app.lelvo.data.PeopleStore(this, photos, store, plus, lockedFolder)
        linker = app.lelvo.data.media.PhotoLinker(store, photos)
        reader = app.lelvo.data.media.MediaReader(files, library, telegram, storage)
        media = app.lelvo.data.media.CloudMedia(this, reader, prefs)
        lockedFolder.onSessionLocked = {
            io.launch { media.clearLockedCache() }
            SingletonImageLoader.get(this).memoryCache?.clear()
        }
        lockedFolder.onItemsLocked = { ids ->
            io.launch { media.evictAll(ids) }
            SingletonImageLoader.get(this).memoryCache?.clear()
        }
        positions = app.lelvo.data.media.PlaybackPositions(this)
        saver = app.lelvo.data.media.PhoneSaver(this, reader, store) { photos.notifyChanged() }
        details = app.lelvo.data.media.MediaDetailsReader(this)
        motion = app.lelvo.data.media.MotionVideos(this)
        search = app.lelvo.data.search.SearchService(this, store, photos)
        backup = app.lelvo.data.backup.BackupEngine(this, store, library, scanner, uploads, storage, photos, linker, prefs, reader) {
            plus.isPlus.value
        }
        backup.onUploaded = { multiCopy.triggerAutoMirrorIfNeeded() }
        search.isBackupRunning = { backup.isRunning }
        search.pendingLockedIds = { lockedFolder.pendingLocalIds.value }
        freeUpSpace = app.lelvo.data.backup.FreeUpSpaceService(store, scanner, storage, backup.phone, multiCopy)
        duplicates = app.lelvo.data.backup.Duplicates(store, scanner, storage, backup.phone)
        similar = app.lelvo.data.backup.SimilarPhotosService(this, store, photos, media)
        smartCleanup = app.lelvo.data.backup.SmartCleanupService(this)
        secondCopy = app.lelvo.data.backup.SecondCopyService(this, store, reader)
        choices = app.lelvo.data.sync.LibraryChoices(java.io.File(noBackupFilesDir, "choices"))
        scanner.choices = choices
        sync = app.lelvo.data.sync.NoteSync(this, store, library, scanner, storage, backup, telegram, photos, isDemo = { demo.active.value })
        backup.onItemBackedUp = { item ->
            kotlinx.coroutines.MainScope().launch(Dispatchers.IO) {
                lockedFolder.promotePendingAfterBackup(item, sync, store)
            }
        }
        model = AppModel(this)
        // Shared cloud photos and any leftover locked-session temp files from the last run go immediately;
        // stale Copy / Saving / SecondCopy scratch files older than 24 h are pruned on launch.
        io.launch {
            java.io.File(cacheDir, "Share").deleteRecursively()
            java.io.File(cacheDir, "LockedSession").deleteRecursively()
            val cutoff = System.currentTimeMillis() - 24L * 60 * 60 * 1000
            listOf("Copy", "Saving", "SecondCopy").forEach { name ->
                java.io.File(cacheDir, name).listFiles()?.forEach { child ->
                    if (child.lastModified() < cutoff) child.deleteRecursively()
                }
            }
        }
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: android.app.Activity) {
                // Lelvo comes to the front (iOS scene `.active`): follow the other devices, send what's waiting.
                if (startedActivities++ == 0) {
                    lockedFolder.noteBecameActive(appLockEnabled = prefs.appLockEnabled)
                    if (library.setupFinished) {
                        sync.onOpen { linker.relink() }
                        sync.startForegroundPolling { linker.relink() }
                        AutoStart.onForeground(this@LelvoApp)
                    }
                }
            }
            override fun onActivityStopped(activity: android.app.Activity) {
                startedActivities = maxOf(0, startedActivities - 1)
                // To the background (iOS `.background`): Ente-style grace; changes go now, not after the pacing.
                // Rotating the device recreates the Activity without leaving the app — never re-lock mid-rotation.
                if (startedActivities == 0 && !activity.isChangingConfigurations) {
                    sync.stopForegroundPolling()
                    lockedFolder.noteEnteredBackground(appLockEnabled = prefs.appLockEnabled)
                    semanticSearch.stopIndexing()
                    people.stopScanning()
                    sync.onBackground()
                    // No handler on this scope: a throw from the index would end the process, so it is caught here.
                    if (library.setupFinished) io.launch {
                        runCatching { BackupScheduler.bookReminder(this@LelvoApp, prefs, backup.readyCount()) }
                            .onFailure { AppLog.warn("Backup reminder not booked (${it.javaClass.simpleName})") }
                    }
                }
            }
            override fun onActivityCreated(activity: android.app.Activity, savedInstanceState: android.os.Bundle?) {}
            override fun onActivityResumed(activity: android.app.Activity) {
                photos.refreshIfPermissionChanged()
            }
            override fun onActivityPaused(activity: android.app.Activity) {}
            override fun onActivitySaveInstanceState(activity: android.app.Activity, outState: android.os.Bundle) {}
            override fun onActivityDestroyed(activity: android.app.Activity) {}
        })
        // The Quick Settings tile follows the backup: started, an item done, finished.
        kotlinx.coroutines.MainScope().launch {
            backup.activity.map { Triple(it.isRunning, it.done, it.total) }.distinctUntilChanged().collect { BackupTileService.update(this@LelvoApp) }
        }
        if (library.isConfigured && library.setupFinished) BackupScheduler.schedule(this, prefs)
        // Every cache within its limit once storage is up (wait for TDLib only on Telegram libraries).
        kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.IO).launch {
            if (library.usesTelegram) {
                telegram.auth.first { it == AuthStep.Ready }
            }
            media.enforceLimits()
        }
        val tEnd = android.os.SystemClock.elapsedRealtime()
        val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown"
        AppLog.info(
            "Startup: LelvoApp.onCreate ${tEnd - t0} ms " +
                "(secrets=${tSecrets - t0} ms, storage=${tStorage - tSecrets} ms, store=${tStore - tStorage} ms, " +
                "services=${tEnd - tStore} ms, model=${Build.MODEL}, abi=$abi, debug=${BuildConfig.DEBUG})",
        )
    }

    /**
     * Back up now, Back up on chosen photos, Retry, the shortcut and the tile: a user run, which keeps going with Lelvo
     * in the background (its notification shows progress). [includeNew]: every photo not yet in the cloud.
     */
    fun startBackup(includeNew: Boolean) {
        prefs.backupPaused = false
        BackupScheduler.startNow(this, includeNew)
    }

    /** Pause backup (the Backup tab, the notification, the tile): stops the run and the user runs queued after it. */
    fun pauseBackup() {
        BackupScheduler.cancelUserRuns(this)
        backup.pause()
    }

    /**
     * Sign out and reset, like iOS `AppEnvironment.resetEverything`: Telegram signs out (TDLib removes its own data),
     * then the index, the library's keys, the cached images and every setting go. The channel isn't touched.
     * [keepingChoices]: the user didn't ask (the session ended elsewhere). This library's choices (deleted for good,
     * changes not sent yet) are kept for the next sign-in then (iOS `LibrarySnapshots.saveChoices`).
     */
    suspend fun resetEverything(keepingChoices: Boolean) {
        // Waiting changes get a moment (iOS `sendBeforeLeaving`); after a sign out the photos stay normal backups on
        // the other devices, which keeps data.
        if (!keepingChoices) sync.sendBeforeLeaving()
        linkedDevices.removeCurrentDeviceBeforeLeaving()
        sync.resetState()
        BackupScheduler.cancelAll(this)
        backup.stopForSwitch()
        AppLog.info("Reset this phone: signing out and removing Lelvo's local data${if (keepingChoices) " (session ended elsewhere)" else ""}")
        demo.exit()
        // Sign out of the active provider only: Drive forgets this device's token without revoking (Q13).
        if (!library.usesTelegram) {
            runCatching { drive.signOutDeviceOnly() }
        } else if (telegram.auth.value !in listOf(AuthStep.WaitPhone, AuthStep.NeedsCredentials, AuthStep.Closed)) {
            telegram.logOut()
        }
        withContext(Dispatchers.IO) {
            // Signing in again after the session ended elsewhere must not undo deletes or back up deleted photos again.
            val key = library.location?.key
            if (keepingChoices && key != null) choices.save(key, store) else if (!keepingChoices) choices.removeAll()
            store.deleteAll()
            library.forget()
            linkedDevices.reloadForCurrentLibrary()
            prefs.reset()
            SingletonImageLoader.get(this@LelvoApp).let { it.memoryCache?.clear(); it.diskCache?.clear() }
            media.clear()
            motion.clear()
            search.clear()
            semanticSearch.reset()
            people.reset()
            shareLinks.reset()
            s3.clear()
            webdav.clear()
            app.lelvo.android.search.forgetSearchIndex()
            app.lelvo.android.collections.forgetCollectionsCache()
            positions.clear()
            // Remove any leftover plaintext share/copy/staging files, Locked Folder prefs, MultiCopy ledgers, and Drive upload sessions.
            listOf(
                "Share", "SafeShare", "SafeShareSrc", "Copy", "backup", "Downloading",
                "Saving", "SecondCopy", "notes", "staging", "header-staging", "LockedSession",
            ).forEach { java.io.File(cacheDir, it).deleteRecursively() }
            java.io.File(noBackupFilesDir, "staging").deleteRecursively()
            getSharedPreferences("locked_folder", MODE_PRIVATE).edit().clear().apply()
            lockedFolder.reloadForLibrary(null as String?)
            lockedFolder.initAppLock(false)
            multiCopy.resetAllLocalData()
            secrets.delete("drive-upload-sessions")
            java.io.File(noBackupFilesDir, "drive-upload-sessions.json").delete()
        }
        AppLog.info("Reset finished")
    }

    // Video cells show their first frame.
    override fun newImageLoader(context: PlatformContext): ImageLoader =
        ImageLoader.Builder(context)
            .memoryCache {
                coil3.memory.MemoryCache.Builder()
                    .maxSizePercent(context, 0.20)
                    .build()
            }
            .components {
                add(VideoFrameDecoder.Factory())
                add(app.lelvo.android.media.CloudImageFetcher.ThumbnailFactory(media))
                add(app.lelvo.android.media.CloudImageFetcher.PhotoFactory(media))
                add(app.lelvo.android.media.CloudThumbnailKeyer())
                add(app.lelvo.android.media.CloudPhotoKeyer())
                add(app.lelvo.android.media.PhoneThumbnailFetcher.Factory(this@LelvoApp))
                add(app.lelvo.android.media.PhoneThumbnailKeyer())
            }
            // Android's ImageDecoder refuses many iPhone HEIC photos ("getPixels failed with error invalid input"), so
            // those never turned sharp in the viewer. BitmapFactory decodes the same files, as does the zoom's tiling.
            .imageDecoderEnabled(false)
            .build()

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= TRIM_MEMORY_UI_HIDDEN) {
            app.lelvo.android.timeline.ThumbHashPlaceholder.trim()
        }
        if (level >= TRIM_MEMORY_BACKGROUND) {
            SingletonImageLoader.get(this).memoryCache?.clear()
            semanticSearch.trimMemory()
        }
    }

    override fun onLowMemory() {
        super.onLowMemory()
        app.lelvo.android.timeline.ThumbHashPlaceholder.trim()
        SingletonImageLoader.get(this).memoryCache?.clear()
        semanticSearch.trimMemory()
    }

    /** Signed-in account name as Settings shows it (Google display name for Drive, Telegram name for Telegram). */
    suspend fun accountName(): String = runCatching {
        if (!library.usesTelegram) {
            return@runCatching storage.current()?.account()?.displayName.orEmpty()
        }
        val me = telegram.send(org.drinkless.tdlib.TdApi.GetMe())
        listOf(me.firstName, me.lastName).filter { it.isNotBlank() }.joinToString(" ")
    }.getOrDefault("")

    /** On a metered network (mobile data): nothing is fetched ahead, like iOS on an expensive network. */
    fun isMetered(): Boolean =
        runCatching { getSystemService(android.net.ConnectivityManager::class.java).isActiveNetworkMetered }.getOrDefault(true)

    /** True when Android's Data Saver is restricting background data (iOS Low Data Mode). */
    fun isDataSaver(): Boolean = runCatching {
        getSystemService(android.net.ConnectivityManager::class.java).restrictBackgroundStatus ==
            android.net.ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
    }.getOrDefault(false)

    /** The library's current name (Drive folder's current name, or Telegram channel title). */
    suspend fun libraryTitle(): String = runCatching {
        if (!library.usesTelegram) {
            return@runCatching storage.current()?.title().orEmpty()
        }
        val chatId = library.chatId ?: return ""
        // After a restart TDLib knows the channel only once it's loaded.
        files.ensureChat(chatId)
        telegram.send(org.drinkless.tdlib.TdApi.GetChat(chatId)).title
    }.getOrDefault("")
}
