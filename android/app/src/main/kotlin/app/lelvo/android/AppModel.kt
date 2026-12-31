package app.lelvo.android

import app.lelvo.android.background.AutoStart
import app.lelvo.android.background.BackupScheduler
import androidx.compose.runtime.mutableStateOf
import app.lelvo.android.library.LibrarySetup
import app.lelvo.android.shell.Tab
import app.lelvo.core.crypto.RecoveryKey
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.shareIn
import app.lelvo.android.timeline.galleryEntries
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import app.lelvo.core.support.AppLog
import app.lelvo.telegram.AuthStep

/**
 * UI-wide state, like iOS `AppModel`: the selected tab (so shortcuts can open one later) and signing out. One per
 * process, held by [LelvoApp].
 */
class AppModel(private val app: LelvoApp) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    val tab = MutableStateFlow(Tab.Photos)

    /** Set by the Free up space shortcut; the Backup tab opens that page and clears it (iOS `openFreeUpSpace`). */
    val openFreeUpSpace = MutableStateFlow(false)

    /** A shortcut or the backup notification opened a tab: Settings and other pages over the tabs close. */
    val actionOpened = kotlinx.coroutines.flow.MutableSharedFlow<Unit>(extraBufferCapacity = 1)

    private val _sessionId = MutableStateFlow(0)
    /** Bumped by [reset] so the signed-in screens are rebuilt with nothing of the old account in memory. */
    val sessionId: StateFlow<Int> = _sessionId

    private val _resetting = MutableStateFlow(false)
    /** True while a reset wipes; sign-in shows at once instead of waiting for Telegram to answer. */
    val resetting: StateFlow<Boolean> = _resetting

    /** True once the user has completed the welcome intro and entered the app without sign-in. */
    val introFinished = MutableStateFlow(app.prefs.introFinished)

    /** True after the user chooses Telegram from "Turn on backup" until sign-in completes or is cancelled. */
    val telegramSignInRequested = MutableStateFlow(false)

    /** True after the user chooses Google Drive from "Turn on backup" until consent finishes or is cancelled. */
    val driveSignInRequested = MutableStateFlow(false)

    /** Set by Change storage and Delete library: the storage chooser opens once the reset has finished. */
    val storageChooserRequested = MutableStateFlow(false)

    /** True once Google Drive consent succeeded in this setup flow (before a Drive library is chosen/created). */
    val driveSignedIn = MutableStateFlow(false)

    /** Set once S3 or WebDAV connection verified in this setup flow (before library is chosen/created). */
    val customStorageKind = MutableStateFlow<app.lelvo.core.onboarding.StorageKind?>(null)

    fun finishIntro() {
        app.prefs.introFinished = true
        introFinished.value = true
    }

    private var resetJob: Job? = null

    /**
     * The library step's state. Kept here, not in a screen, so turning the phone neither loses the typed passphrase
     * nor cancels a library half-way through being created. A reset starts it afresh.
     */
    var librarySetup = newLibrarySetup()
        private set

    private fun newLibrarySetup() = LibrarySetup(
        library = app.library,
        scope = scope,
        scanner = app.scanner,
        relink = { app.linker.relink() },
        staging = java.io.File(app.noBackupFilesDir, "staging"),
        afterCreate = { previousKey ->
            // Bug #10: never inherit an earlier library's or demo's backed-up rows, and only clear once creation succeeds.
            withContext(Dispatchers.IO) {
                previousKey?.let { app.choices.save(it, app.store) }
                app.store.deleteAll()
            }
            app.reader.forgetCaches()
        },
        afterChoose = { previousKey ->
            withContext(Dispatchers.IO) {
                previousKey?.let { app.choices.save(it, app.store) }
                app.store.deleteAll()
            }
            app.reader.forgetCaches()
        },
    )

    /** A new library's recovery key until the user says it's saved. Memory only, never written anywhere. */
    val pendingRecoveryKey = mutableStateOf<RecoveryKey?>(null)

    init {
        // Bug #2: Telegram's session ending only resets Telegram libraries, NEVER a Drive library.
        scope.launch {
            app.telegram.sessionEndedElsewhere.collect {
                if (!app.demo.active.value && app.library.usesTelegram && app.library.chatId != null) {
                    reset(keepingChoices = true)
                }
            }
        }
        catchUpWhenReady()
        // Bug #2: TDLib reporting WaitPhone must NEVER reset a Drive library.
        scope.launch {
            app.telegram.auth.collect { step ->
                if (step == AuthStep.Ready) telegramSignInRequested.value = false
                if (step == AuthStep.WaitPhone && app.library.usesTelegram && app.library.chatId != null && !_resetting.value && !app.demo.active.value) {
                    AppLog.warn("Signed out of Telegram but a library was still set up; removing it from this phone")
                    reset(keepingChoices = true)
                }
            }
        }
    }

    /**
     * Brings the index up to date on launch / reconnect: for Telegram when TDLib is ready; for Drive directly
     * without waiting for TDLib (bug #2).
     */
    private fun catchUpWhenReady() {
        val library = app.library
        if (!library.usesTelegram && library.isConfigured && library.isUnlocked && library.setupFinished && !app.demo.active.value) {
            BackupScheduler.schedule(app, app.prefs)
            app.sync.onOpen(force = true) { app.linker.relink() }
        }
        scope.launch {
            app.telegram.auth.collect { step ->
                if (step != AuthStep.Ready || app.demo.active.value || !app.library.usesTelegram) return@collect
                if (!library.isConfigured || !library.isUnlocked || !library.setupFinished) return@collect
                BackupScheduler.schedule(app, app.prefs)
                app.sync.onOpen(force = true) { app.linker.relink() }
            }
        }
    }

    /** Called when library setup finishes: schedules background backups, runs initial sync, and starts auto-backup if enabled. */
    fun finishSetup() {
        app.library.setupFinished = true
        app.lockedFolder.reloadForLibrary(app.library.location?.key)
        if (app.demo.active.value) return
        BackupScheduler.schedule(app, app.prefs)
        scope.launch {
            app.sync.onOpen(force = true) { app.linker.relink() }
        }
        app.sync.startForegroundPolling { app.linker.relink() }
        AutoStart.onForeground(app)
    }

    /** Stops any running backup and flushes pending notes before switching or creating a library, without setting backupPaused (I12). */
    suspend fun prepareForLibraryChange() {
        BackupScheduler.cancelUserRuns(app)
        app.backup.stopForSwitch()
        app.sync.sendBeforeLeaving()
    }

    /**
     * Switches to another library (Settings → Library). The passphrase is checked before anything changes; then the
     * index is rebuilt from the new library and linked to this phone's photos. Nothing is deleted from either library.
     */
    suspend fun switchLibrary(chatId: Long, secret: String) {
        val opened = app.library.open(chatId, secret)
        switchToOpened(opened)
    }

    suspend fun switchDriveLibrary(lib: app.lelvo.data.storage.DriveLibraryChoice, secret: String) {
        val opened = app.library.openDrive(lib, secret)
        switchToOpened(opened)
    }

    private suspend fun switchToOpened(opened: app.lelvo.data.LibraryService.Opened) {
        // Waiting changes belong to the library being left: stop uploads and let notes go first.
        prepareForLibraryChange()
        app.sync.resetState()
        withContext(Dispatchers.IO) {
            app.library.location?.key?.let { app.choices.save(it, app.store) }
            app.store.deleteAll()
            // Clear every decrypted media, thumbnail, search, and staging cache from the old library.
            coil3.SingletonImageLoader.get(app).let { it.memoryCache?.clear(); it.diskCache?.clear() }
            app.media.clear()
            app.motion.clear()
            app.search.clear()
            app.semanticSearch.reset()
            app.people.reset()
            app.shareLinks.reset()
            app.secrets.delete("drive-upload-sessions")
            java.io.File(app.noBackupFilesDir, "drive-upload-sessions.json").delete()
            java.io.File(app.noBackupFilesDir, "staging").deleteRecursively()
        }
        app.reader.forgetCaches()
        app.library.switchTo(opened)
        app.linkedDevices.reloadForCurrentLibrary()
        app.backup.clearLastSummary()
        app.lockedFolder.reloadForLibrary(opened.location.key)
        app.lockedFolder.refreshSynced(app.store)
        app.multiCopy.reloadForCurrentLibrary()
        app.sync.startForegroundPolling { app.linker.relink() }
    }

    /** Reads the whole library again (Settings → Library → Re-scan), then links what it found to this phone's photos. */
    suspend fun rescan(): app.lelvo.data.LibraryScanner.Summary = app.scanner.fullScan().also {
        app.linker.relink()
        // The channel was just read: follow Recently Deleted, send and tidy notes, match favorites (iOS re-scan).
        app.sync.afterCatchUp()
    }

    /**
     * A library just created from Settings: it's in use and empty, so there's nothing to restore. The recovery key
     * shows next, over the app.
     */
    fun createdLibrary(key: RecoveryKey) {
        app.library.setupFinished = true
        app.sync.resetState()
        app.reader.forgetCaches()
        app.backup.clearLastSummary()
        app.lockedFolder.reloadForLibrary(app.library.location?.key)
        app.multiCopy.reloadForCurrentLibrary()
        app.sync.startForegroundPolling { app.linker.relink() }
        pendingRecoveryKey.value = key
        scope.launch { runCatching { app.scanner.fullScan() } }
    }

    /**
     * Forgets the chosen library on this phone (its keys and the index too) and goes back to choosing one. The
     * channel isn't touched. Debug builds reach it with `--ez lelvo.forgetLibrary true`; Settings gets it in Phase C.
     */
    fun forgetLibrary() {
        scope.launch {
            withContext(Dispatchers.IO) {
                app.sync.sendBeforeLeaving()
                app.library.location?.key?.let { app.choices.save(it, app.store) }
                app.store.deleteAll(); app.library.forget()
            }
            librarySetup = newLibrarySetup()
            app.multiCopy.reloadForCurrentLibrary()
            pendingRecoveryKey.value = null
            _sessionId.value++
        }
    }

    /**
     * Shows sign-in at once, then wipes in the background (iOS #70: waiting for the wipe first left Settings on screen
     * for seconds, because signing out waits for Telegram). Resets run one after another, never at the same time.
     */
    private val galleries = HashMap<Boolean, kotlinx.coroutines.flow.SharedFlow<List<app.lelvo.core.index.GalleryEntry>>>()

    /**
     * Phone photos and cloud items in one list, shared by every screen (Photos, Collections, Search, Backup): listed
     * and merged once, not once per screen, and kept a few minutes after the last screen closes, so going back to a
     * tab shows it at once instead of reading 30,000 photos again.
     */
    fun gallery(isDemo: Boolean): kotlinx.coroutines.flow.Flow<List<app.lelvo.core.index.GalleryEntry>> = synchronized(galleries) {
        galleries.getOrPut(isDemo) {
            galleryEntries(app.store, app.photos, isDemo)
                .shareIn(scope, kotlinx.coroutines.flow.SharingStarted.WhileSubscribed(stopTimeoutMillis = 5 * 60_000), replay = 1)
        }
    }

    fun reset(keepingChoices: Boolean = false) {
        app.sync.stopForegroundPolling()
        // Nothing of the old account stays in memory.
        synchronized(galleries) { galleries.clear() }
        tab.value = Tab.Photos
        // Someone who has seen the welcome pages lands on their photos after a sign out, not on the pages again (iOS).
        val introWasDone = introFinished.value
        telegramSignInRequested.value = false
        driveSignInRequested.value = false
        driveSignedIn.value = false
        customStorageKind.value = null
        librarySetup = newLibrarySetup()
        pendingRecoveryKey.value = null
        _sessionId.value++
        _resetting.value = true
        val previous = resetJob
        lateinit var job: Job
        job = scope.launch(start = CoroutineStart.LAZY) {
            previous?.join()
            // Only the last reset asked for clears the flag; an earlier one finishing mustn't.
            try {
                app.resetEverything(keepingChoices)
                if (introWasDone) app.prefs.introFinished = true
            } finally { if (resetJob === job) _resetting.value = false }
        }
        resetJob = job
        job.start()
    }

    /** Returns once a running reset has finished. Sign-in waits for this so it never sees the old session. */
    suspend fun waitForReset() { resetJob?.join() }
}
