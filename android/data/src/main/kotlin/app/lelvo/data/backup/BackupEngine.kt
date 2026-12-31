package app.lelvo.data.backup

import app.lelvo.core.video.VideoQualityPolicy
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.StatFs
import app.lelvo.core.backup.BackupCounts
import app.lelvo.core.backup.Dedupe
import app.lelvo.core.backup.JobEvent
import app.lelvo.core.backup.JobMachine
import app.lelvo.core.backup.PhotoChangeScan
import app.lelvo.core.backup.RunStopCause
import app.lelvo.core.backup.RunStopClassifier
import app.lelvo.core.backup.ScreenCopyPolicy
import app.lelvo.core.backup.SelectiveBackupRules
import app.lelvo.core.backup.SmartCleanupPolicy
import app.lelvo.core.backup.TelegramErrorClassifier
import app.lelvo.core.backup.TelegramErrorKind
import app.lelvo.core.format.ThumbHash
import app.lelvo.core.backup.TransferRate
import app.lelvo.core.backup.UploadNames
import app.lelvo.core.backup.UploadOrder
import app.lelvo.core.backup.UploadPacing
import app.lelvo.core.backup.job
import app.lelvo.core.backup.reduced
import app.lelvo.core.backup.withJob
import app.lelvo.core.crypto.CryptoException
import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.IndexSnapshot
import app.lelvo.core.index.LibraryIndexer
import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.format.Kind
import app.lelvo.core.format.Role
import app.lelvo.core.backup.BackgroundRuns
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.session.TelegramErrors
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageConfirmation
import app.lelvo.core.storage.StorageError
import app.lelvo.core.video.StreamingCopyPolicy
import app.lelvo.core.support.AppLog
import app.lelvo.data.LibraryException
import app.lelvo.data.LibraryScanner
import app.lelvo.data.LibraryService
import app.lelvo.data.Prefs
import app.lelvo.data.index.LibraryStore
import app.lelvo.data.media.PhotoAccess
import app.lelvo.data.media.PhotoLinker
import app.lelvo.data.storage.ActiveStorage
import app.lelvo.telegram.FaultInjection
import app.lelvo.telegram.TelegramException
import app.lelvo.telegram.TdUploads
import app.lelvo.telegram.UploadStalledException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.io.IOException
import java.util.TimeZone
import java.util.UUID
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.coroutineContext

/** Coroutine-local library location pinning every upload, stale-part delete, and snapshot in a backup run to its starting library. */
internal class BackupRunLocation(val location: LibraryLocation) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<BackupRunLocation>
}

/** Shared FLOOD_WAIT hold/wait gate used by [BackupEngine] and tested directly in unit tests. */
internal class FloodPauseGate(
    initialUntil: Long = 0L,
    private val onPersist: (Long) -> Unit = {},
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    private val sleep: suspend (Long) -> Unit = { delay(it) },
) {
    private val lock = Any()
    private var pausedUntil: Long = initialUntil

    fun untilMs(): Long = synchronized(lock) { pausedUntil }

    fun holdFor(seconds: Int): Long = synchronized(lock) {
        // The later deadline wins, and it is written down: a new process must not send during Telegram's wait.
        pausedUntil = BackgroundRuns.laterDeadline(pausedUntil, nowMs() + seconds * 1000L)
        onPersist(pausedUntil)
        pausedUntil
    }

    suspend fun waitIfPaused(onWaiting: (Long) -> Unit = {}, onResumed: () -> Unit = {}) {
        var paused = false
        while (true) {
            val wait = synchronized(lock) { pausedUntil } - nowMs()
            if (wait <= 0L) break
            paused = true
            onWaiting(wait)
            sleep(minOf(wait, 1_000L))
        }
        if (paused) onResumed()
    }
}

/** Live state for the Backup tab (iOS `BackupActivity`). */
data class BackupActivity(
    val isRunning: Boolean = false,
    val done: Int = 0,
    val total: Int = 0,
    /** Per upload lane: the file being uploaded and its byte progress. */
    val lanes: Map<String, Lane> = emptyMap(),
    /** Per lane: about how many seconds its file still needs at the recent speed. */
    val secondsLeft: Map<String, Int> = emptyMap(),
    val uploaded: Int = 0,
    val failed: Int = 0,
    val message: String? = null,
    /** Temporary notice (Telegram's pause, its speed limit); cleared when it ends. */
    val notice: String? = null,
    val lastSummary: BackupEngine.Summary? = null,
    /** Bumped each time an item is confirmed in full, with its phone id, for the Backup tab's animation. */
    val landed: Pair<String, Int>? = null,
) {
    data class Lane(val name: String, val sent: Long, val total: Long, val updatedAtMs: Long = System.currentTimeMillis())

    val remaining: Int get() = maxOf(0, total - done)
}

/**
 * Runs the persistent upload queue: queued → uploading → backedUp | failed (iOS `BackupEngine`). An item counts as
 * backed up only after Telegram confirmed every part and each stored size matched. At most two uploads at once, 1.5 s
 * apart, and every FLOOD_WAIT waited out exactly.
 */
class BackupEngine(
    context: Context,
    private val store: LibraryStore,
    private val library: LibraryService,
    private val scanner: LibraryScanner,
    private val uploads: TdUploads,
    private val storage: ActiveStorage,
    private val photos: PhotoAccess,
    private val linker: PhotoLinker,
    private val prefs: Prefs,
    private val reader: app.lelvo.data.media.MediaReader,
    private val isPlus: () -> Boolean = { true },
) {
    private val app = context.applicationContext
    val phone = PhoneFiles(app)
    private val staging = File(app.cacheDir, "backup")
    private val uploader = CloudUploader(library, storage, staging).also { it.beforeSend = { waitForFloodPause() } }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    /** Locked Folder (#129): promote phone-only pending locks after a successful backup. */
    var onItemBackedUp: ((LibraryItem) -> Unit)? = null

    data class Summary(
        val uploaded: Int = 0,
        val alreadyBackedUp: Int = 0,
        val failed: Int = 0,
        val remaining: Int = 0,
        val error: String? = null,
        val stopCause: RunStopCause? = null,
        /** Videos among [uploaded], for the morning summary. */
        val uploadedVideos: Int = 0,
        /** Parts Telegram confirmed this run. A large video can make progress without finishing. */
        val partsSaved: Int = 0,
        /** The 9-minute budget ended the run. Phase 3 sets this; a user run never does. */
        val stoppedByTime: Boolean = false,
        /** Paused, no photo access, or waiting for Wi-Fi or power. The chain stops; the constraint brings it back. */
        val blockedByRule: Boolean = false,
    ) {
        val text: String
            get() = error ?: buildList {
                add("Backed up $uploaded item${if (uploaded == 1) "" else "s"}")
                if (alreadyBackedUp > 0) add("$alreadyBackedUp already in the cloud")
                if (failed > 0) add("$failed failed")
                if (remaining > 0) add("$remaining still waiting")
            }.joinToString(", ") + "."
    }

    /** Same sentences as iOS `StopReason`. */
    enum class StopReason(val text: String) {
        NotConfigured("Lelvo isn't set up yet. Open the app to connect your storage."),
        NoPhotoAccess("Lelvo has no access to your photos."),
        WaitingForWiFi("Waiting for Wi-Fi (Wi-Fi only is on)."),
        WaitingForPower("Waiting for the charger (Charging only is on)."),
        Offline("No internet connection."),
        AlreadyRunning("A backup is already running."),
    }

    private enum class Outcome { Uploaded, Duplicate, Failed, Skipped, RetryLater }

    private val _activity = MutableStateFlow(BackupActivity())
    val activity: StateFlow<BackupActivity> = _activity
    /** Optional hook invoked after a backup run uploads new items (triggers Plus Multi-Copy mirroring). */
    @Volatile var onUploaded: (() -> Unit)? = null
    private val rates = HashMap<String, Pair<String, TransferRate>>()

    private val gate = Any()
    private val floodGate = FloodPauseGate(initialUntil = prefs.floodUntil, onPersist = { prefs.floodUntil = it })
    /** Parts confirmed since this run started. Reset at the start of [run]. */
    private val partsThisRun = java.util.concurrent.atomic.AtomicInteger(0)
    /** Set when a lane stops because a rule (Wi-Fi, power, offline) held for two minutes. */
    private val blockedThisRun = java.util.concurrent.atomic.AtomicReference<StopReason?>(null)

    /** Set by the first file that hits an error every file would hit (signed out, channel gone, disk full); iOS `runStopCause`. */
    private val stopCause = java.util.concurrent.atomic.AtomicReference<RunStopCause?>(null)
    private var running = false
    private var waitingLanes = 0
    private var activeQueue: Pair<ArrayDeque<String>, Mutex>? = null
    private val healingScreenCopies = HashSet<String>()
    @Volatile private var pauseRequested = false
    private var runJob: Job? = null

    init {
        // Temporary export, encode and `up-*` encrypted-part folders a run left behind when the app was killed mid-way
        // (a finished or failed run removes its own). Two hours leaves any active upload alone while reclaiming GBs quickly.
        scope.launch {
            val limit = System.currentTimeMillis() - 2L * 60 * 60 * 1000
            staging.listFiles()?.forEach {
                if (it.lastModified() < limit && (it.isFile || it.name.startsWith("up-"))) it.deleteRecursively()
            }
        }
        scope.launch {
            uploads.speedLimited.collect {
                val a = _activity.value
                if (a.isRunning && a.notice == null) {
                    _activity.update { it.copy(notice = "Telegram limits upload speed for accounts without Premium. The backup continues, just slower.") }
                }
            }
        }
    }

    val isRunning: Boolean get() = synchronized(gate) { running }

    /**
     * Stops the running backup at once (uploads in flight go back to the queue; their half-sent message is deleted) and
     * keeps it paused for automatic runs until the user taps Back up now.
     */
    fun pause() {
        prefs.backupPaused = true
        pauseRequested = true
        synchronized(gate) { runJob }?.cancel()
        AppLog.info("Backup paused by the user")
    }

    /** Stops an in-flight backup before switching or creating a library, without marking automatic backup paused (I12). */
    suspend fun stopForSwitch() {
        val job = synchronized(gate) { runJob } ?: return
        AppLog.info("Stopping backup to switch library")
        job.cancel()
        runCatching { withTimeoutOrNull(10_000) { job.join() } }
    }

    /** Clears a previous library's last-run banner after switching to or creating another library. */
    fun clearLastSummary() {
        _activity.update { it.copy(lastSummary = null, message = null) }
    }

    /** Why the queue can't run right now; null when it can. */
    fun blocker(): StopReason? {
        if (!library.isConfigured || !library.isUnlocked) return StopReason.NotConfigured
        val access = photos.status()
        if (access != PhotoAccess.Status.Full && access != PhotoAccess.Status.Partial) return StopReason.NoPhotoAccess
        val net = network()
        if (net == null) return StopReason.Offline
        if (prefs.wifiOnly && !net) return StopReason.WaitingForWiFi
        if (prefs.chargingOnly && !charging()) return StopReason.WaitingForPower
        return null
    }

    /** Null offline, else true on an unmetered network (Wi-Fi, Ethernet). Metered and hotspots count as mobile data. */
    private fun network(): Boolean? = runCatching {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return null
        if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) return null
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }.getOrDefault(true)

    private fun charging() = app.getSystemService(BatteryManager::class.java)?.isCharging == true

    /** True when Android reports severe+ thermal pressure: scale back extra Drive lanes so the phone stays cool. */
    private fun thermalLaneCap(normal: Int): Int {
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.Q) return normal
        val pm = app.getSystemService(android.os.PowerManager::class.java) ?: return normal
        return when {
            pm.currentThermalStatus >= android.os.PowerManager.THERMAL_STATUS_CRITICAL -> 1
            pm.currentThermalStatus >= android.os.PowerManager.THERMAL_STATUS_SEVERE -> minOf(normal, 2)
            else -> normal
        }
    }

    private fun mayEncodeFastVersion(): Boolean {
        val pm = app.getSystemService(android.os.PowerManager::class.java) ?: return true
        if (pm.isPowerSaveMode) return false
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q &&
            pm.currentThermalStatus >= android.os.PowerManager.THERMAL_STATUS_SEVERE) return false
        return true
    }

    // MARK: Queue

    /** Whether this phone file is inside the backup selection (iOS `backupCandidates`). */
    private fun selected(isVideo: Boolean, createdAt: Long?, bucketId: String?, bucketName: String?, relativePath: String?): Boolean {
        val from = prefs.dateFrom
        val albums = prefs.albumIds
        val rules = prefs.selectiveBackupRules()
        val isScreenRec = isVideo && (
            SelectiveBackupRules.isScreenRecordingFolder(bucketName) ||
                SelectiveBackupRules.isScreenRecordingFolder(relativePath)
            )
        val folders = listOfNotNull(bucketName, relativePath)
        val skippedByPlusRules = rules.shouldSkip(
            isPlus = isPlus(),
            isScreenshot = false, // Screenshots are already controlled by the Free includeScreenshots toggle below.
            isScreenRecording = isScreenRec,
            albumOrFolderNames = folders,
        )
        return when (prefs.mediaFilter) {
            Prefs.MediaFilter.Photos -> !isVideo
            Prefs.MediaFilter.Videos -> isVideo
            Prefs.MediaFilter.All -> true
        } && (prefs.backupVideos || !isVideo) &&
            (prefs.includeScreenshots || !isScreenshot(bucketName, relativePath)) &&
            !skippedByPlusRules &&
            (from == null || (createdAt ?: Long.MAX_VALUE) >= from) &&
            when (prefs.albumMode) {
                Prefs.AlbumMode.All -> true
                Prefs.AlbumMode.Include -> bucketId in albums
                Prefs.AlbumMode.Exclude -> bucketId !in albums
            }
    }

    private fun isScreenshot(bucketName: String?, relativePath: String?) =
        SmartCleanupPolicy.isScreenshotBucket(bucketName) ||
            relativePath?.contains("Screenshots", ignoreCase = true) == true

    /** Queued items an automatic run would upload, including ones left "uploading" by a killed process. */
    suspend fun readyCount(): Int = withContext(Dispatchers.IO) {
        // SQL counts: loading every queued row here ran a 38k-photo phone out of memory on the way to the background.
        val totals = store.queueTotals()
        if (prefs.autoBackup) totals.uploadable else totals.chosenUploadable
    }

    /** Serializes enqueue operations so concurrent manual "Back up" taps and auto-scans can't insert duplicate queued rows. */
    private val enqueueMutex = Mutex()

    /** Adds phone photos the selection covers and the index doesn't know as queued items. */
    suspend fun enqueueNew(): Int = enqueueMutex.withLock {
        val known = store.knownLocalIds() + store.offBackupLocalIds()
        val freshIds = ArrayList<String>()
        phone.forEachLight { id, video, created, bucket, name, path ->
            if (id !in known && selected(video, created, bucket, name, path)) freshIds += id
        }
        val fresh = phone.files(freshIds).values.map(::makeItem)
        store.upsert(fresh)
        fresh.size
    }

    /** "Back up" on chosen photos: queued whatever the selection says, failed ones retried. */
    suspend fun enqueue(localIds: List<String>): Int {
        val uniqueIds = localIds.distinct()
        if (uniqueIds.isEmpty()) return 0
        val out = ArrayList<LibraryItem>()
        var already = 0
        enqueueMutex.withLock {
            val files = phone.files(uniqueIds)
            for (id in uniqueIds) {
                store.allowBackup(id)
                val existing = store.itemForPhone(id)
                if (existing != null) {
                    // Never overwrite an in-flight upload, backed-up, or trashed item with a stale snapshot.
                    if (existing.status == ItemStatus.BackedUp || existing.status == ItemStatus.Trashed || existing.status == ItemStatus.Uploading) {
                        already++
                        continue
                    }
                    out += (if (existing.status == ItemStatus.Failed) existing.reduced(JobEvent.Retry) else existing).copy(chosen = true)
                } else {
                    files[id]?.let { out += makeItem(it).copy(chosen = true) }
                }
            }
            store.upsert(out)
        }
        // If a backup is already running (e.g. automatic backup), move manually chosen items to the front of its queue.
        if (out.isNotEmpty()) {
            val active = synchronized(gate) { activeQueue }
            if (active != null) {
                val chosenIds = UploadOrder.sorted(out).map { it.id }
                val chosenSet = chosenIds.toHashSet()
                val added = active.second.withLock {
                    val before = active.first.size
                    active.first.removeAll { it in chosenSet }
                    val removed = before - active.first.size
                    for (id in chosenIds.asReversed()) active.first.addFirst(id)
                    (chosenIds.size - removed).coerceAtLeast(0)
                }
                if (added > 0) _activity.update { it.copy(total = it.total + added) }
            }
        }
        if (already > 0) AppLog.info("Backup enqueue: $already already in the library, ${out.size} queued")
        return out.size
    }

    /** Moves every failed item that a retry can help back to the queue (the Retry button). */
    suspend fun retryFailed(): Int {
        val all = store.items(ItemStatus.Failed).filter { !it.isStrandedInCloud && it.localId != null }
        // A photo with no original file fails the same way every time: it stays under Failed with its reason and is tried
        // again only when the photo changes.
        val setAside = store.ignoredAmong(all)
        val failed = all.filter { it.localId !in setAside }
        store.upsert(failed.map { it.reduced(JobEvent.Retry).copy(chosen = true) })
        return failed.size
    }

    /** What the Backup tab shows. Counts and id sets only: the queue itself stays in the database. */
    data class Snapshot(
        val counts: BackupCounts, val onPhone: Int, val backedUp: Int, val cloudOnly: Int,
        val removed: Int, val skipped: Int, val failedItems: List<LibraryItem>,
    )

    suspend fun snapshot(): Snapshot = withContext(Dispatchers.IO) {
        val totals = store.queueTotals()
        val known = store.knownLocalIds()
        val off = store.offBackupLocalIds()
        val phoneIds = HashSet<String>()
        var fresh = 0
        phone.forEachLight { id, video, created, bucket, name, path ->
            phoneIds += id
            if (id !in known && id !in off && selected(video, created, bucket, name, path)) fresh++
        }
        var backedOnPhone = 0
        var cloudOnly = 0
        for (row in store.backedUpRefs()) {
            val here = row.localId != null && row.localId in phoneIds
            if (here) backedOnPhone++ else if (!row.hidden) cloudOnly++
        }
        val trashed = store.trashedLocalIds().map {
            LibraryItem(id = it, localId = it, sha256 = "", filename = "", kind = ItemKind.Photo, createdAt = null, fileSize = 0, status = ItemStatus.Trashed)
        }
        val failedItems = store.items(ItemStatus.Failed).sortedByDescending { it.createdAt ?: 0 }
        val setAside = store.ignoredAmong(failedItems)
        Snapshot(
            counts = BackupCounts.fromParts(
                totals.uploadable, totals.chosenUploadable, totals.stranded, totals.failed,
                totals.retryableFailed - failedItems.count { it.localId in setAside && !it.isStrandedInCloud },
                newOnPhone = fresh, autoBackup = prefs.autoBackup,
            ),
            onPhone = phoneIds.size, backedUp = backedOnPhone, cloudOnly = cloudOnly,
            removed = BackupCounts.removedFromBackup(trashed, off, known, phoneIds).size,
            skipped = store.ignoredAssetCount(),
            failedItems = failedItems,
        )
    }

    /** What the Backup tab shows as left, failed and retryable. */
    suspend fun counts(): BackupCounts = snapshot().counts

    /** Queued items whose photo was deleted from the phone before it was uploaded go (iOS `dropDeletedQueuedItems`). */
    private suspend fun dropDeletedQueuedItems(): Int {
        store.queuedWithoutPhone().filter { it.isStrandedInCloud }.takeIf { it.isNotEmpty() }?.let { stuck ->
            store.upsert(stuck.map { it.photoLeftDevice() })
        }
        val queued = store.queuedOnPhone()
        if (queued.isEmpty()) return 0
        val present = phone.files(queued.map { it.second }).keys
        val libraryIsEmpty = phone.count() == 0
        // A MediaStore hiccup must not look like every photo was deleted.
        if (present.isEmpty() && !libraryIsEmpty) return 0
        var dropped = 0
        for ((id, localId) in queued) {
            if (localId in present) continue
            val item = store.item(id) ?: continue
            if (PhotoChangeScan.queuedButDeleted(listOf(item), present, libraryIsEmpty).isEmpty()) continue
            if (store.deleteIfQueued(id)) dropped++
        }
        if (dropped > 0) AppLog.info("Dropped $dropped queued items deleted from the phone")
        return dropped
    }

    private fun makeItem(f: PhoneFile) = LibraryItem(
        id = UUID.randomUUID().toString().lowercase(), localId = f.localId, sha256 = "", filename = f.filename, kind = f.kind,
        createdAt = f.createdAt, width = f.width, height = f.height, duration = f.duration, fileSize = 0,
        status = ItemStatus.Queued, favorite = f.isFavorite, encrypted = true,
    )

    // MARK: Run

    /**
     * Processes the queue with up to two uploads at once until it's empty or the run is paused. [includeNew]: also
     * queue every photo not yet in the cloud ("Back up now"); otherwise only queued items (chosen photos, retries) go,
     * unless automatic backup is on.
     * [deadlineMs] is the background budget (9 minutes). A user run passes null and keeps going.
     * Hitting the deadline returns; it does not pause the backup and it does not throw.
     */
    suspend fun run(userStarted: Boolean, includeNew: Boolean, deadlineMs: Long? = null): Summary = withContext(Dispatchers.IO) {
        if (userStarted) prefs.backupPaused = false
        else if (prefs.backupPaused) return@withContext Summary(error = "Backup is paused. Open Lelvo and tap Back up now to resume.", blockedByRule = true)
        else if (prefs.selectiveBackupRules().isQuietHour(
                hour = java.time.LocalTime.now().hour,
                isPlus = isPlus(),
            )
        ) {
            AppLog.info("Automatic backup paused for quiet hours")
            return@withContext Summary(error = "Paused for quiet hours.", blockedByRule = true)
        }
        blocker()?.let { reason ->
            // A tap must say why nothing happens, or the button looks broken.
            return@withContext finish(Summary(error = reason.text, blockedByRule = true), started = false, announce = userStarted)
        }
        val loc = library.location ?: return@withContext finish(Summary(error = StopReason.NotConfigured.text), started = false, announce = userStarted)
        synchronized(gate) {
            if (running) return@withContext Summary(error = StopReason.AlreadyRunning.text)
            running = true
            runJob = coroutineContext[Job]
        }
        pauseRequested = false
        partsThisRun.set(0)
        blockedThisRun.set(null)
        stopCause.set(null)
        withContext(BackupRunLocation(loc)) {
        try {
            _activity.update { it.copy(isRunning = true, message = "Checking ${library.words.yourLibrary}…", lanes = emptyMap(), notice = null) }
            // Anything sent before an interruption is found first, so it isn't uploaded twice.
            runCatching { scanner.scan(full = false) }.onFailure { if (it is CancellationException) throw it }
            _activity.update { it.copy(message = "Checking your photos…") }
            runCatching { linker.relink() }
            val deduped = store.deduplicateQueuedItems()
            if (deduped > 0) AppLog.info("Removed $deduped duplicate queued items")
            dropDeletedQueuedItems()
            if (includeNew || prefs.autoBackup) {
                val t = System.currentTimeMillis()
                val queued = enqueueNew()
                AppLog.info("Looked for new photos: $queued queued, in ${System.currentTimeMillis() - t} ms")
            }
            // Left "uploading" by a killed process: back to the queue.
            store.items(ItemStatus.Uploading).takeIf { it.isNotEmpty() }?.let { stale -> store.upsert(stale.map { it.reduced(JobEvent.Interrupted) }) }
            // Photos that failed only on passing errors (network, timeout) get one more go, at most once a day (D1).
            val now = System.currentTimeMillis()
            val retried = store.items(ItemStatus.Failed).mapNotNull { item ->
                if (item.localId == null || item.isStrandedInCloud) null
                else JobMachine.autoRetry(item.job, now)?.let { item.withJob(it) }
            }
            if (retried.isNotEmpty()) {
                store.upsert(retried)
                AppLog.info("Trying ${retried.size} photos again that failed on a network error")
            }

            val onlyChosen = !includeNew && !prefs.autoBackup
            // Ids only. Each upload loads its own row, so a run of tens of thousands never holds them all.
            val queue = ArrayDeque(store.queuedIdsInOrder(onlyChosen))
            val total = queue.size
            _activity.update {
                it.copy(done = 0, total = total, uploaded = 0, failed = 0, lanes = emptyMap(),
                    message = if (total == 0) "Everything is backed up." else "Backing up $total ${if (total == 1) "item" else "items"}…")
            }
            AppLog.info("Backup run: $total items queued")
            AppLog.debug {
                val freeMB = runCatching { android.os.StatFs(staging.path).availableBytes shr 20 }.getOrDefault(-1L)
                val kind = library.location?.kind?.name ?: "none"
                "Backup env: storage=$kind unlocked=${library.keys != null} wifiOnly=${prefs.wifiOnly} chargingOnly=${prefs.chargingOnly} freeMB=$freeMB userStarted=$userStarted includeNew=$includeNew hasDeadline=${deadlineMs != null}"
            }
            val counter = Counter()
            val queueLock = Mutex()
            synchronized(gate) { activeQueue = queue to queueLock }
            val requeues = HashMap<String, Int>()
            val stoppedByTime = java.util.concurrent.atomic.AtomicBoolean(false)
            coroutineScope {
                val job = launch {
                    coroutineScope {
                        val laneCount = if (library.usesTelegram) MAX_CONCURRENT_UPLOADS else MAX_DRIVE_UPLOADS
                        repeat(laneCount) { lane ->
                            launch { lane(lane, queue, queueLock, requeues, counter, onlyChosen, deadlineMs, stoppedByTime) }
                        }
                    }
                }
                if (deadlineMs == null) job.join()
                else {
                    // Lanes stop taking items at the deadline; a photo already sending gets a short grace to finish
                    // instead of being cut and sent again by the next run. Still well inside Android's 10 minutes.
                    val wait = (deadlineMs + IN_FLIGHT_GRACE_MS - System.currentTimeMillis()).coerceAtLeast(0)
                    if (withTimeoutOrNull(wait) { job.join() } == null && job.isActive) {
                        // Cancel what is still in flight. Confirmed parts stay; the half-sent one is dropped.
                        stoppedByTime.set(true)
                        job.cancel()
                        try {
                            job.join()
                        } catch (e: CancellationException) {
                            if (!coroutineContext.isActive || pauseRequested) throw e
                        }
                    }
                }
            }
            // Clear activeQueue before post-upload maintenance so manually chosen items aren't pushed into a finished queue.
            synchronized(gate) { activeQueue = null }
            val hasPostLoopBudget = deadlineMs == null || deadlineMs - System.currentTimeMillis() > 60_000L
            if (!stoppedByTime.get() && BackgroundRuns.mayTakeNextItem(deadlineMs, System.currentTimeMillis())) {
                if (hasPostLoopBudget) makeEarlierScreenCopies()
                if (hasPostLoopBudget) makeEarlierStreamingCopies()
                if (hasPostLoopBudget) waitForFloodPause()
                writeSnapshotIfDue()
            }
            val snap = counter.snapshot()
            val left = store.remainingQueued(onlyChosen)
            val blocked = blockedThisRun.get()
            val stopped = stopCause.get()
            val summary = Summary(
                uploaded = snap.first, alreadyBackedUp = snap.second, failed = snap.third, remaining = left,
                error = stopped?.message(library.location?.kind) ?: blocked?.text, stopCause = stopped,
                uploadedVideos = counter.videos, partsSaved = partsThisRun.get(),
                stoppedByTime = stoppedByTime.get(), blockedByRule = blocked != null || stopped != null,
            )
            if (summary.uploaded > 0) {
                prefs.lastBackupAt = System.currentTimeMillis()
                onUploaded?.invoke()
            }
            AppLog.info("Backup run finished: ${summary.text}")
            finish(summary, started = true, announce = userStarted)
        } catch (e: CancellationException) {
            val paused = pauseRequested
            val s = Summary(
                error = if (paused) "Backup paused. Tap Resume backup to continue where it stopped." else null,
                partsSaved = partsThisRun.get(), blockedByRule = paused,
            )
            AppLog.info("Backup stopped: ${if (paused) "paused" else "ended"}")
            finish(s, started = true, announce = userStarted)
            throw e
        } catch (e: Exception) {
            // One bad database row must not close the app. The queue is still there for the next tap.
            AppLog.error("Backup run failed: ${e.javaClass.simpleName}")
            finish(Summary(error = "Backup stopped. Tap Back up now to continue where it stopped."), started = true, announce = userStarted)
        } finally {
            synchronized(gate) { running = false; runJob = null; activeQueue = null }
        }
        }
    }

    /** One of the two upload lanes. Stops taking items once [deadlineMs] is reached; the caller cancels work already started. */
    private suspend fun lane(
        lane: Int,
        queue: ArrayDeque<String>,
        queueLock: Mutex,
        requeues: HashMap<String, Int>,
        counter: Counter,
        onlyChosen: Boolean,
        deadlineMs: Long?,
        stoppedByTime: java.util.concurrent.atomic.AtomicBoolean,
    ) {
        while (kotlinx.coroutines.currentCoroutineContext()[Job]?.isActive != false) {
            if (!BackgroundRuns.mayTakeNextItem(deadlineMs, System.currentTimeMillis())) {
                stoppedByTime.set(true)
                break
            }
            stopCause.get()?.let { cause ->
                if (queueLock.withLock { queue.isNotEmpty().also { queue.clear() } }) AppLog.info("Backup stopped: ${cause.message}")
                return
            }
            // Under severe/critical thermal pressure, upper Drive lanes wait before taking an item so they don't hold
            // queued photos while lower lanes finish and exit. Stop waiting once the queue empties.
            while (!library.usesTelegram && lane >= thermalLaneCap(MAX_DRIVE_UPLOADS) && !pauseRequested &&
                kotlinx.coroutines.currentCoroutineContext()[Job]?.isActive != false &&
                queueLock.withLock { queue.isNotEmpty() }
            ) {
                delay(1_000L)
            }
            val id = queueLock.withLock { queue.removeFirstOrNull() } ?: break
            val item = store.item(id) ?: continue
            // The id list is a moment's view. Skip a row that moved on, isn't due yet, or wasn't chosen.
            if (item.status != ItemStatus.Queued || item.localId == null) continue
            if (onlyChosen && !item.chosen) continue
            // A blip (Wi-Fi roaming) shouldn't end the run; wait it out, stop only if it lasts.
            waitForConditions()?.let { reason ->
                blockedThisRun.compareAndSet(null, reason)
                _activity.update { it.copy(message = reason.text) }
                if (queueLock.withLock { queue.isNotEmpty().also { queue.clear() } }) AppLog.info("Backup stopped: ${reason.text} (for over 2 minutes)")
                return
            }
            // Telegram's wait outlasts this background run: end now and let the next run start after it, instead of
            // spending the job's time (and Android's quota for it) asleep.
            if (deadlineMs != null && floodGate.untilMs() >= deadlineMs) {
                stoppedByTime.set(true)
                break
            }
            // Wait out any active FLOOD_WAIT before checking `notBefore`, so re-queued FLOOD_WAIT items aren't dropped.
            waitForFloodPause()
            val notBefore = item.notBefore
            if (notBefore != null) {
                val waitMs = notBefore - System.currentTimeMillis()
                if (waitMs > 10_000L) continue
                if (waitMs > 0L) delay(waitMs)
            }
            val outcome = if (library.usesTelegram) {
                storage.pacer.withLaneSlot { process(item, lane) }
            } else {
                process(item, lane)
            }
            if (outcome == Outcome.RetryLater) {
                // Slowed down or a network error: try again later in this run, at most 5 times.
                val requeued = queueLock.withLock {
                    val n = requeues.getOrDefault(item.id, 0)
                    if (n < 5) {
                        requeues[item.id] = n + 1
                        queue.addLast(item.id)
                        true
                    } else false
                }
                if (requeued) continue
            }
            val (done, snap) = counter.record(outcome, item.kind == ItemKind.Video)
            _activity.update { a ->
                a.copy(done = done, uploaded = snap.first + snap.second, failed = snap.third,
                    landed = if (outcome == Outcome.Uploaded) (item.localId ?: "") to done else a.landed)
            }
        }
    }

    /** [announce]: the user started the run, so the Backup tab says how it went (iOS `announce`); automatic runs stay quiet. */
    private fun finish(summary: Summary, started: Boolean, announce: Boolean): Summary {
        _activity.update {
            it.copy(isRunning = false, lastSummary = if (announce || summary.error != null) summary else it.lastSummary?.takeIf { s -> s.error == null }, message = summary.text, lanes = emptyMap(), secondsLeft = emptyMap(),
                notice = null, total = if (started) it.total else 0)
        }
        synchronized(rates) { rates.clear() }
        return summary
    }

    /** Holds a send until Telegram's FLOOD_WAIT is over; shared with [app.lelvo.data.storage.TelegramUploadPacer]. */
    suspend fun waitForFlood() = waitForFloodPause()

    /** Holds a send until Telegram's FLOOD_WAIT is over; both lanes wait for the same pause. */
    private suspend fun waitForFloodPause() {
        floodGate.waitIfPaused(
            onWaiting = { wait ->
                val waitSec = (wait + 999) / 1000
                val notice = if (waitSec >= DAILY_CAP_SECONDS && !library.usesTelegram) {
                    "Google Drive has reached its upload limit for today. Backup continues in 24 hours."
                } else {
                    "${library.words.name} asked to pause: resuming ${UploadPacing.formatWait(waitSec)}. Your photos are safe and backup continues on its own."
                }
                _activity.update { it.copy(notice = notice) }
            },
            onResumed = {
                _activity.update { it.copy(notice = null) }
            },
        )
    }

    /**
     * Runs a note send (Recently Deleted, favorites and albums) in one of the two upload slots, after the same pacing
     * and FLOOD_WAIT pause as uploads (iOS `withNoteSlot`). A waiting note goes before the lanes' next upload. A
     * FLOOD_WAIT from the send holds every lane and the note is tried again once it's over.
     */
    suspend fun withNoteSlot(send: suspend () -> Unit) {
        while (true) {
            val retry = storage.pacer.withNoteSlot {
                val wait = floodGate.untilMs() - System.currentTimeMillis()
                if (wait > 0) {
                    delay(wait)
                    true
                } else {
                    try {
                        send()
                        false
                    } catch (e: StorageError.RateLimited) {
                        holdFor(maxOf(1, e.retryAfterSeconds))
                        true
                    } catch (e: TelegramException) {
                        val flood = TelegramErrorClassifier.classify(e.code, e.message) as? TelegramErrorKind.FloodWait ?: throw e
                        holdFor(flood.seconds)
                        true
                    }
                }
            }
            if (!retry) return
        }
    }

    /** Shares a FLOOD_WAIT from another Telegram caller (trash/meta deletes) so upload lanes pause too. */
    fun holdForFlood(seconds: Int) = holdFor(seconds)

    private fun holdFor(seconds: Int) {
        val until = floodGate.holdFor(seconds)
        storage.pacer.recordFloodWait()
        // Scripts/check-log.py checks that no send starts before this time.
        AppLog.info("FLOOD_WAIT $seconds s: uploads paused until ${java.time.Instant.ofEpochMilli(until)}")
    }

    /** Null when the backup may go on; waits up to [patienceMs] for a condition to clear and says what it waits for. */
    private suspend fun waitForConditions(patienceMs: Long = 120_000): StopReason? {
        var reason = blocker() ?: return null
        val first = synchronized(gate) { waitingLanes++; waitingLanes == 1 }
        try {
            if (first) AppLog.info("Backup waiting: ${reason.text}")
            val started = System.currentTimeMillis()
            val until = started + patienceMs
            while (System.currentTimeMillis() < until) {
                // Avoid flashing "Waiting for Wi-Fi" during a 1-2 s Wi-Fi roam.
                if (System.currentTimeMillis() - started >= 4_000L) {
                    _activity.update { it.copy(message = reason.text) }
                }
                delay(2_000)
                val still = blocker()
                if (still == null) {
                    if (first) AppLog.info("Backup continuing")
                    _activity.update { it.copy(message = null) }
                    return null
                }
                reason = still
            }
            return reason
        } finally {
            synchronized(gate) { waitingLanes-- }
        }
    }

    private fun showLane(key: String, lane: BackupActivity.Lane?) {
        val now = System.currentTimeMillis()
        _activity.update { a ->
            val lanes = if (lane == null) a.lanes - key else a.lanes + (key to lane)
            val left = HashMap<String, Int>()
            synchronized(rates) {
                for ((k, l) in lanes) {
                    if (l.total <= 0) continue
                    val entry = rates[k]?.takeIf { it.first == l.name } ?: (l.name to TransferRate())
                    entry.second.record(l.sent, now)
                    rates[k] = entry
                    entry.second.secondsLeft(l.total)?.let { left[k] = it }
                }
                rates.keys.retainAll(lanes.keys)
            }
            a.copy(lanes = lanes, secondsLeft = left)
        }
    }

    // MARK: One item

    private suspend fun process(queued: LibraryItem, lane: Int): Outcome {
        var item = try {
            store.item(queued.id) ?: return Outcome.Skipped
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            AppLog.error("Backup: couldn't read one item: ${e.javaClass.simpleName}")
            return Outcome.Failed
        }
        if (item.status != ItemStatus.Queued && item.status != ItemStatus.Uploading) return Outcome.Skipped
        val localId = item.localId ?: return Outcome.Skipped
        val file = phone.file(localId)
        if (file == null) {
            // Without access to photos every photo looks deleted: leave it until access comes back.
            if (blocker() == StopReason.NoPhotoAccess) return Outcome.Skipped
            if (item.hasCloudParts) {
                // Part of it is in the channel: the item stays (as failed, so it can be deleted) rather than vanish.
                item = item.photoLeftDevice()
                store.upsert(listOf(item))
                return if (item.status == ItemStatus.Failed) Outcome.Failed else Outcome.Skipped
            }
            store.delete(item.id)
            return Outcome.Skipped
        }
        item = item.reduced(JobEvent.Start)
        store.upsert(listOf(item))
        val laneKey = "$lane"
        showLane(laneKey, BackupActivity.Lane(item.filename, 0, 0))
        val thumbFile = File(staging, "${item.id}-thumb.jpg")
        try {
            // Tried before and unchanged since: the duplicate check can use the stored hash without reading the file.
            if (!item.hasCloudParts && item.sha256.isNotEmpty() && item.assetModifiedAt != null && item.assetModifiedAt == file.modifiedAt) {
                store.items(item.sha256).firstOrNull { it.id != item.id && it.status == ItemStatus.BackedUp }?.let { twin ->
                    link(item, localId, twin)
                    AppLog.info("${item.kind.code} (${item.fileSize shr 10} KB) is already backed up (stored hash, not read again)")
                    // A photo locked while only on this phone gets its lock note on the copy already backed up.
                    onItemBackedUp?.invoke(twin.copy(localId = localId))
                    return Outcome.Duplicate
                }
            }
            val free = runCatching { StatFs(staging.apply { mkdirs() }.path).availableBytes }.getOrDefault(Long.MAX_VALUE)
            val partLimit = if (library.usesTelegram) uploads.uploadLimit() else DriveFormat.PART_LIMIT
            val needed = UploadNames.spaceNeeded(listOf(file.size), partLimit) + UploadNames.SPACE_MARGIN
            if (free < needed) {
                AppLog.info("Not enough space to back up ${item.kind.code} (${item.fileSize shr 10} KB): needs ${needed shr 20} MB, ${free shr 20} MB free")
                throw NotEnoughSpaceException(needed - free)
            }
            // A retry of an unchanged file reuses its hash: hashing a 3 GB video again took minutes of battery on iOS.
            val reuse = Dedupe.canReuseHashes(item, file.modifiedAt, file.size, null)
            if (reuse) AppLog.info("Reusing the stored hash of ${item.kind.code} (${item.fileSize shr 10} KB) (unchanged since the last try)")
            val (hash, size) = if (reuse) item.sha256 to item.fileSize else currentCoroutineContext().let { ctx -> phone.hash(file) { ctx.ensureActive() } }
            if (!item.hasCloudParts) {
                store.items(hash).firstOrNull { it.id != item.id && it.status == ItemStatus.BackedUp }?.let { twin ->
                    link(item, localId, twin)
                    onItemBackedUp?.invoke(twin.copy(localId = localId))
                    return Outcome.Duplicate
                }
                // Another copy of a photo deleted from the backup: stays on the phone unless the user asks.
                if (!item.chosen && (store.isOffBackup(hash, null) || store.items(hash).any { it.id != item.id && it.status == ItemStatus.Trashed })) {
                    store.delete(item.id)
                    store.keepOffBackup(localId)
                    AppLog.info("${item.kind.code} (${item.fileSize shr 10} KB) was deleted from your backup, so it wasn't uploaded again")
                    return Outcome.Skipped
                }
            }
            val place = phone.location(file)
            item = item.copy(
                sha256 = hash, filename = file.filename, kind = file.kind, fileSize = size, width = file.width, height = file.height,
                duration = file.duration, createdAt = file.createdAt ?: item.createdAt, favorite = file.isFavorite,
                latitude = place?.first, longitude = place?.second, encrypted = true, mimeType = file.mimeType,
                codec = if (file.isVideo) phone.videoCodec(file) else null,
                // The photo's own zone, so a photo from abroad lands on its own day on every device (I14).
                tzOffsetMinutes = phone.exifOffsetMinutes(file)
                    ?: (TimeZone.getDefault().getOffset(file.createdAt ?: System.currentTimeMillis()) / 60_000),
                assetModifiedAt = file.modifiedAt, roleHashes = item.roleHashes + ("o" to hash),
            )
            store.upsert(listOf(item))

            // E2E: the thumbnail is its own encrypted message (role `t`); Telegram never sees a picture.
            // If Android can't decode a thumbnail (e.g. .avi or an unsupported codec), still back up the original
            // cleanly instead of failing and re-queuing the file forever (#153).
            val thumb = phone.thumbnail(file)
            var thumbHash: String? = null
            var placeholder: String? = null
            val resources = mutableListOf<Resource>()
            if (thumb != null) {
                thumbFile.parentFile?.mkdirs()
                thumbFile.writeBytes(thumb.first)
                thumbHash = PhoneFiles.hex(java.security.MessageDigest.getInstance("SHA-256").digest(thumb.first))
                // The placeholder other devices show before this thumbnail downloads; nothing happens while the switch is off.
                placeholder = if (ThumbHash.WRITES_TO_CAPTIONS) ThumbHashMaker.fromJpeg(thumb.first) else null
            } else {
                AppLog.warn("No thumbnail for ${item.kind.code} (unsupported codec); backing up original only")
            }
            resources += Resource("o", size, captionMeta(item, Role.ORIGINAL, hash, item.filename, size).copy(th = placeholder)) { phone.openOriginal(file) }
            if (thumb != null && thumbHash != null) {
                resources += Resource("t", thumb.first.size.toLong(), captionMeta(item, Role.THUMBNAIL, thumbHash, "thumb.jpg", thumb.first.size.toLong())
                    .copy(wh = listOf(thumb.second, thumb.third), m = "image/jpeg")) { thumbFile.inputStream() }
            }
            val streamTotal = resources.sumOf { it.size }
            var before = 0L
            val itemId = item.id
            for (r in resources) {
                coroutineContext.ensureActive()
                val base = before
                val parts = uploader.upload(
                    itemId, r, item.parts[r.role].orEmpty(), item.uploadResume[r.role],
                    checkpoint = { parts, expected, point ->
                        partsThisRun.incrementAndGet()
                        store.update(itemId) { it.withParts(r.role, parts, expected, point) }
                    },
                    progress = { sent, _ -> showLane(laneKey, BackupActivity.Lane(file.filename, minOf(base + sent, streamTotal), streamTotal)) },
                )
                item = (store.item(itemId) ?: item).withParts(r.role, parts, parts.size)
                before += r.size
            }
            val updatedHashes = if (thumbHash != null) item.roleHashes + mapOf("o" to hash, "t" to thumbHash) else item.roleHashes + ("o" to hash)
            item = item.copy(roleHashes = updatedHashes, thumbHash = placeholder ?: item.thumbHash)
                .reduced(JobEvent.Sent(sizeMatches = item.isCompleteInCloud)).copy(uploadedAt = System.currentTimeMillis())
            store.upsert(listOf(item))
            if (item.status != ItemStatus.BackedUp) return Outcome.Failed
            // Locked Folder pending → MetaLog lock once we have a cloud id (#129).
            onItemBackedUp?.invoke(item)
            AppLog.info("Backed up ${item.kind.code} (${item.fileSize shr 10} KB)")
            // The fast version, from the file that's here: the video then plays at once from the cloud. Optional:
            // skip under Battery Saver or severe thermal throttling so older/budget phones stay cool.
            if (prefs.streamingCopies && StreamingCopyPolicy.shouldMake(item) && mayEncodeFastVersion()) {
                try { uploadFastVersion(item, laneKey) { out -> FastVersionEncoder.encode(app, file.uri, out) } }
                catch (e: Exception) { if (e is CancellationException) throw e; noteFastVersionFailure(e, item) }
            }
            // A big photo's screen copy, from the file that's here. Optional: a failure never undoes the backup, and
            // skipped under Battery Saver or severe thermal throttling so phones stay cool (fills in later).
            if (ScreenCopyPolicy.shouldMake(item) && mayEncodeFastVersion()) {
                try { uploadScreenCopy(item, file, laneKey) } catch (e: Exception) { if (e is CancellationException) throw e; noteScreenCopyFailure(e, item) }
            }
            return Outcome.Uploaded
        } catch (e: Exception) {
            return fail(item, e)
        } finally {
            thumbFile.delete()
            showLane(laneKey, null)
        }
    }

    private suspend fun link(item: LibraryItem, localId: String, twin: LibraryItem) {
        val missing = twin.localId?.let { phone.file(it) == null } ?: true
        store.delete(item.id)
        if (missing) store.upsert(listOf(twin.copy(localId = localId))) else store.addAlias(localId, twin.id)
    }

    private fun captionMeta(item: LibraryItem, role: Role, hash: String, name: String, size: Long): CaptionMeta {
        val kind = when (item.kind) { ItemKind.Video -> Kind.VIDEO; ItemKind.LivePhoto -> Kind.LIVE; ItemKind.Photo -> Kind.PHOTO }
        return CaptionMeta(
            id = item.id, r = role, k = kind, h = hash, n = name, s = size,
            m = item.mimeType?.takeIf { role == Role.ORIGINAL } ?: if (role == Role.THUMBNAIL) "image/jpeg" else null,
            t = item.createdAt?.let { it / 1000 }, tz = item.tzOffsetMinutes,
            g = item.latitude?.let { lat -> item.longitude?.let { lon -> CaptionMeta.roundedGps(lat, lon) } },
            wh = if (item.width > 0) listOf(item.width, item.height) else null,
            d = if (role == Role.THUMBNAIL) null else item.duration, c = item.codec, hdr = item.hdr,
            fav = if (item.favorite) 1 else null, l = item.localId, hid = if (item.hidden) 1 else null,
        )
    }

    /**
     * Uploads an index snapshot (docs/CLOUD_FORMAT.md §7.1) once 500 messages are newer than the last one, so a new
     * phone reads one document instead of the whole channel (iOS `writeSnapshotIfDue`). The older snapshot goes only
     * after the new one is confirmed with its size. Optional: a failure is logged and tried after the next run.
     */
    private suspend fun writeSnapshotIfDue() {
        // Index snapshots (§7.1) are Telegram-only; Drive uses one files.list pass (§10.2).
        val loc = coroutineContext[BackupRunLocation]?.location ?: library.location ?: return
        val chatId = loc.telegramChatId ?: return
        val keys = library.keys ?: return
        // Reading the whole index costs a large library seconds and tens of megabytes: only after a run that sent parts.
        if (partsThisRun.get() == 0) return
        val items = store.allItems()
        val messages = items.filter { it.hasCloudParts }.flatMap { LibraryIndexer.knownMessages(it, emptySet()) }
        val upto = messages.maxOfOrNull { it.messageId } ?: return
        val lastUpto = store.meta(SNAPSHOT_UPTO)?.toLongOrNull() ?: 0
        if (messages.count { it.messageId > lastUpto } < SNAPSHOT_EVERY) return
        val started = System.currentTimeMillis()
        val file = File(staging.apply { mkdirs() }, "library-index.cge")
        try {
            val body = IndexSnapshot.body(messages, upto)
            val plain = IndexSnapshot.encode(body)
            val caption = IndexSnapshot.caption(IndexSnapshot.captionFor(plain, body), keys.captionKey)
            file.writeBytes(FileCrypto.encrypt(plain, keys.master))
            val size = file.length()
            val provider = storage.provider(chatId) ?: return
            val outgoing = OutgoingObject(name = file.name, file = file, size = size, meta = ObjectMeta.Caption(caption))
            val stored = provider.put(outgoing) {}
            val messageId = stored.ref.telegramMessageId
            if (messageId == null || !StorageConfirmation.confirms(stored, outgoing)) {
                runCatching { provider.delete(listOf(stored.ref)) }
                    .onFailure { if (it is CancellationException) throw it }
                return
            }
            val previous = store.meta(SNAPSHOT_MESSAGE)?.toLongOrNull()
            store.setMeta(SNAPSHOT_MESSAGE, messageId.toString())
            store.setMeta(SNAPSHOT_UPTO, upto.toString())
            previous?.let {
                runCatching { provider.delete(listOf(ObjectRef.telegram(it))) }
                    .onFailure { err -> if (err is CancellationException) throw err }
            }
            AppLog.info("Uploaded the index snapshot: ${body.messages.size} messages, ${size shr 10} KB, in ${(System.currentTimeMillis() - started) / 1000.0} s")
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            floodWaitSeconds(e)?.let { holdFor(it) }
            AppLog.warn("Index snapshot not uploaded: ${e::class.simpleName}")
        } finally {
            file.delete()
        }
    }

    /** Photos backed up before (or whose copy failed) get one a few at a time at the end of a run, from the phone file. */
    private suspend fun makeEarlierScreenCopies(limit: Int = 20) {
        // Paged and capped: this runs after every backup, and a whole large library loaded here ran a phone out of memory.
        val candidates = ArrayList<LibraryItem>()
        store.forEachBackedUpOnPhone { page ->
            page.filterTo(candidates) { it.hasCloudParts && ScreenCopyPolicy.shouldMake(it) }
            candidates.size < limit * 5
        }
        if (candidates.isEmpty()) return
        val files = phone.files(candidates.mapNotNull { it.localId })
        var made = 0
        for (item in candidates) {
            if (made >= limit || blocker() != null) break
            val file = files[item.localId] ?: continue
            waitForFloodPause()
            val hitFlood = storage.pacer.withLaneSlot {
                try {
                    if (uploadScreenCopy(item, file, "copy")) made++
                    false
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    noteScreenCopyFailure(e, item)
                    floodWaitSeconds(e) != null
                }
            }
            if (hitFlood) break
        }
        if (made > 0) AppLog.info("Made screen copies for $made earlier photo${if (made == 1) "" else "s"}")
    }

    /** Videos whose fast version (`sp`) was skipped during an earlier run (thermal, battery saver, pause, or Wi-Fi drop)
     * catch up automatically a few at a time at the end of a Wi-Fi backup run, from the file already on this phone. */
    private suspend fun makeEarlierStreamingCopies(limit: Int = 5) {
        if (!prefs.streamingCopies || network() != true || !mayEncodeFastVersion()) return
        val candidates = ArrayList<LibraryItem>()
        store.forEachBackedUpOnPhone { page ->
            page.filterTo(candidates) { it.hasCloudParts && StreamingCopyPolicy.shouldMake(it) }
            candidates.size < limit * 5
        }
        if (candidates.isEmpty()) return
        val files = phone.files(candidates.mapNotNull { it.localId })
        var made = 0
        for (item in candidates) {
            if (made >= limit || blocker() != null || network() != true || !mayEncodeFastVersion()) break
            val file = files[item.localId] ?: continue
            waitForFloodPause()
            val hitFlood = storage.pacer.withLaneSlot {
                try {
                    if (uploadFastVersion(item, "copy") { out -> FastVersionEncoder.encode(app, file.uri, out) }) made++
                    false
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    noteFastVersionFailure(e, item)
                    floodWaitSeconds(e) != null
                }
            }
            if (hitFlood) break
        }
        if (made > 0) AppLog.info("Made fast versions for $made earlier video${if (made == 1) "" else "s"}")
    }

    /** Self-heals an older cloud-only big photo missing `d`: once downloaded on Wi-Fi, uploads its ~800 KB screen copy. */
    suspend fun healScreenCopyIfNeeded(item: LibraryItem, source: File) = withContext(Dispatchers.IO) {
        val loc = library.location ?: return@withContext
        if (!ScreenCopyPolicy.shouldMake(item) || network() != true || !source.exists()) return@withContext
        val claimed = synchronized(gate) { healingScreenCopies.add(item.id) }
        if (!claimed) return@withContext
        try {
            val latest = store.item(item.id) ?: return@withContext
            if (!ScreenCopyPolicy.shouldMake(latest) || network() != true) return@withContext
            waitForFloodPause()
            storage.pacer.withLaneSlot {
                withContext(BackupRunLocation(loc)) {
                    try {
                        uploadScreenCopyFrom(latest, laneKey = "heal-${item.id}") { out -> phone.screenCopy(source, out) }
                    } catch (e: Exception) {
                        if (e is CancellationException) throw e
                        noteScreenCopyFailure(e, latest)
                    }
                }
            }
        } finally {
            synchronized(gate) { healingScreenCopies.remove(item.id) }
        }
    }

    /** Uploads the screen copy as role `d`; false (and never tried again) when it wouldn't be much smaller. */
    private suspend fun uploadScreenCopy(item: LibraryItem, file: PhoneFile, laneKey: String): Boolean =
        uploadScreenCopyFrom(item, laneKey) { out -> phone.screenCopy(file, out) }

    private suspend fun uploadScreenCopyFrom(
        item: LibraryItem, laneKey: String, encode: (File) -> Triple<File, Int, Int>,
    ): Boolean {
        val loc = coroutineContext[BackupRunLocation]?.location ?: library.location ?: throw LibraryException.notALibrary
        val provider = storage.provider(loc) ?: throw StorageError.NoLibrary
        val label = "${item.filename} (screen copy)"
        showLane(laneKey, BackupActivity.Lane(label, 0, 0))
        val out = File(staging.apply { mkdirs() }, "${item.id}-screen.jpg")
        try {
            // Parts of an earlier, interrupted copy: a new encode isn't byte-identical, so start over.
            item.parts["d"]?.takeIf { it.isNotEmpty() }?.let { stale ->
                provider.delete(stale.map { it.ref })
                store.update(item.id) { it.copy(parts = it.parts - "d", expectedParts = it.expectedParts - "d", uploadResume = it.uploadResume - "d") }
            }
            val (copy, w, h) = encode(out)
            val size = copy.length()
            if (!ScreenCopyPolicy.isWorthKeeping(size, item.fileSize)) {
                store.update(item.id) { it.copy(screenCopySkipped = true) }
                AppLog.info("No screen copy for ${item.kind.code} (${item.fileSize shr 10} KB): ${size shr 10} KB isn't much smaller than ${item.fileSize shr 10} KB")
                return false
            }
            val hash = PhoneFiles.hex(java.security.MessageDigest.getInstance("SHA-256").digest(copy.readBytes()))
            val name = item.filename.substringBeforeLast('.') + "-screen.jpg"
            val meta = captionMeta(item, Role.SCREEN_COPY, hash, name, size).copy(wh = listOf(w, h), m = "image/jpeg")
            val parts = uploader.upload(
                item.id, Resource("d", size, meta) { copy.inputStream() }, emptyList(), null,
                checkpoint = { p, expected, _ ->
                    partsThisRun.incrementAndGet()
                    store.update(item.id) { it.withParts("d", p, expected) }
                },
                progress = { sent, total -> showLane(laneKey, BackupActivity.Lane(label, sent, total)) },
            )
            store.update(item.id) { it.withParts("d", parts, parts.size).copy(screenCopySkipped = false, roleHashes = it.roleHashes + ("d" to hash)) }
            AppLog.info("Uploaded a screen copy: ${size shr 10} KB for a ${item.fileSize shr 10} KB photo")
            return true
        } finally {
            out.delete()
            showLane(laneKey, null)
        }
    }

    /**
     * "Make fast version" in the viewer: the fast version of one video, now, from the phone's file or, for a video
     * that's only in the cloud, from its original downloaded first (the user asked for it).
     */
    suspend fun makeFastVersion(itemId: String, remake: Boolean = false) = withContext(Dispatchers.IO) {
        val item = store.item(itemId) ?: throw FastVersionUnsupported("gone")
        if (item.status != ItemStatus.BackedUp || item.kind != ItemKind.Video) throw FastVersionUnsupported("not a backed-up video")
        if (!remake && StreamingCopyPolicy.hasCopy(item)) return@withContext
        val file = item.localId?.let(phone::file)
        if (file != null) {
            uploadFastVersion(item, "copy", force = true) { out -> FastVersionEncoder.encode(app, file.uri, out) }
            return@withContext
        }
        val source = File(staging.apply { mkdirs() }, "${item.id}-source.${item.filename.substringAfterLast('.', "mp4")}")
        try {
            reader.download(item, "o", source)
            uploadFastVersion(item, "copy", force = true) { out -> FastVersionEncoder.encode(app, android.net.Uri.fromFile(source), out) }
        } finally {
            source.delete()
        }
    }

    /** Encodes with [encode] and uploads as role `sp`; false (never tried again) when it wouldn't be much smaller. */
    private suspend fun uploadFastVersion(item: LibraryItem, laneKey: String, force: Boolean = false, encode: suspend (File) -> FastVersionEncoder.Result): Boolean {
        val loc = coroutineContext[BackupRunLocation]?.location ?: library.location ?: throw LibraryException.notALibrary
        val provider = storage.provider(loc) ?: throw StorageError.NoLibrary
        val label = "${item.filename} (fast version)"
        showLane(laneKey, BackupActivity.Lane(label, 0, 0))
        val out = File(staging.apply { mkdirs() }, "${item.id}-fast.mp4")
        try {
            // Parts of an earlier, interrupted copy: a new encode isn't byte-identical, so start over.
            item.parts["sp"]?.takeIf { it.isNotEmpty() }?.let { stale ->
                provider.delete(stale.map { it.ref })
                store.update(item.id) { it.copy(parts = it.parts - "sp", expectedParts = it.expectedParts - "sp", uploadResume = it.uploadResume - "sp") }
            }
            val started = System.currentTimeMillis()
            val copy = encode(out)
            // Never upload a copy that doesn't show what the original shows (edited videos: the original's size isn't the edit's).
            if (!item.hasEdit && !VideoQualityPolicy.fastVersionMatches(item.width, item.height, copy.width, copy.height, allowTurned = true)) {
                AppLog.warn("No fast version for ${item.kind.code} (${item.fileSize shr 10} KB): it came out ${copy.width}×${copy.height} for a ${item.width}×${item.height} video")
                throw FastVersionUnsupported("wrong shape")
            }
            val size = copy.file.length()
            if (!force && !StreamingCopyPolicy.isWorthKeeping(size, item.fileSize)) {
                store.update(item.id) { it.copy(streamingCopySkipped = true) }
                AppLog.info("No fast version for ${item.kind.code} (${item.fileSize shr 10} KB): ${size shr 10} KB isn't much smaller than ${item.fileSize shr 10} KB")
                return false
            }
            AppLog.info("Made a fast version (${copy.codec}, ${copy.width}×${copy.height}) in ${(System.currentTimeMillis() - started) / 1000} s")
            val hash = PhoneFiles.hex(java.security.MessageDigest.getInstance("SHA-256").let { d ->
                copy.file.inputStream().use { s -> val b = ByteArray(1 shl 20); while (true) { val n = s.read(b); if (n < 0) break; d.update(b, 0, n) } }
                d.digest()
            })
            val name = item.filename.substringBeforeLast('.') + "-fast.mp4"
            val meta = captionMeta(item, Role.SMOOTH_PREVIEW, hash, name, size)
                .copy(wh = listOf(copy.width, copy.height), c = copy.codec, hdr = null, m = "video/mp4")
            val parts = withContext(BackupRunLocation(loc)) {
                uploader.upload(
                    item.id, Resource("sp", size, meta) { copy.file.inputStream() }, emptyList(), null,
                    checkpoint = { p, expected, _ ->
                        if (library.location != loc) throw StorageError.NoLibrary
                        partsThisRun.incrementAndGet()
                        store.update(item.id) { it.withParts("sp", p, expected) }
                    },
                    progress = { sent, total -> showLane(laneKey, BackupActivity.Lane(label, sent, total)) },
                )
            }
            if (library.location != loc) throw StorageError.NoLibrary
            store.update(item.id) { it.withParts("sp", parts, parts.size).copy(streamingCopySkipped = false, roleHashes = it.roleHashes + ("sp" to hash)) }
            reader.forget(item.id, "sp")
            AppLog.info("Uploaded a fast version: ${size shr 10} KB for a ${item.fileSize shr 10} KB original")
            return true
        } finally {
            out.delete()
            showLane(laneKey, null)
        }
    }

    /** A fast version is optional: only a video that can't be converted at all is left alone from then on. */
    private suspend fun noteFastVersionFailure(e: Exception, item: LibraryItem) {
        floodWaitSeconds(e)?.let { holdFor(it) }
        if (e is StorageError || e is TelegramException) {
            AppLog.warn("Fast version of ${item.kind.code} (${item.fileSize shr 10} KB) will be retried: ${e::class.simpleName}")
            return
        }
        if (e is FastVersionUnsupported) store.update(item.id) { it.copy(streamingCopySkipped = true) }
        AppLog.warn("No fast version for ${item.kind.code} (${item.fileSize shr 10} KB)${if (e is FastVersionUnsupported) "" else " yet"}: ${e::class.simpleName} ${e.message ?: ""}")
    }

    /** A screen copy is optional: only a photo that can't be decoded is left alone from then on. */
    private suspend fun noteScreenCopyFailure(e: Exception, item: LibraryItem) {
        floodWaitSeconds(e)?.let { holdFor(it) }
        if (e is StorageError || e is TelegramException) {
            AppLog.warn("Screen copy of ${item.kind.code} (${item.fileSize shr 10} KB) will be retried: ${e::class.simpleName}")
            return
        }
        if (e is ScreenCopyUnreadable) store.update(item.id) { it.copy(screenCopySkipped = true) }
        AppLog.warn("No screen copy for ${item.kind.code} (${item.fileSize shr 10} KB)${if (e is ScreenCopyUnreadable) "" else " yet"}: ${e::class.simpleName}")
    }

    private fun deviceIsNearlyFull(): Boolean = FaultInjection.fakesDeviceFull || RunStopClassifier.diskFullStopsRun(
        runCatching { StatFs(staging.apply { mkdirs() }.path).availableBytes }.getOrNull(), UploadNames.SPACE_MARGIN,
    )

    /** Telegram says the session or channel is unusable, or the OS says the disk is full (also as a cause). */
    private fun runStopCause(e: Throwable): RunStopCause? {
        if (e is StorageError) e.runStopCause?.let { return it }
        if (e is TelegramException) RunStopClassifier.cause(e.code, e.message)?.let { return it }
        var t: Throwable? = e
        var depth = 0
        while (t != null && depth < 4) {
            val errno = (t as? android.system.ErrnoException)?.errno
            if (RunStopClassifier.isDiskFull(errno, t.message)) return RunStopCause.DeviceStorageFull
            t = t.cause
            depth++
        }
        return null
    }

    private suspend fun fail(start: LibraryItem, e: Exception): Outcome {
        val runLoc = coroutineContext[BackupRunLocation]?.location
        val stillSameLibrary = runLoc == null || library.location == runLoc
        var item = store.item(start.id) ?: start
        if (e is CancellationException) {
            if (stillSameLibrary) {
                withContext(kotlinx.coroutines.NonCancellable) {
                    if (runLoc == null || library.location == runLoc) {
                        store.upsert(listOf(item.reduced(JobEvent.Interrupted)))
                    }
                }
            }
            throw e
        }
        if (!stillSameLibrary) return Outcome.Skipped
        // An error every file would hit: stop the run and keep this file waiting, with no attempt used.
        // Disk full stops the run only when the device is nearly out of room. One huge file that doesn't fit would
        // otherwise block every photo behind it, run after run.
        val cause = runStopCause(e)
        cause?.takeIf { it != RunStopCause.DeviceStorageFull || deviceIsNearlyFull() }?.let {
            stopCause.compareAndSet(null, it)
            store.upsert(listOf(item.reduced(JobEvent.Interrupted)))
            AppLog.warn("Backup run will stop: ${it.message(library.location?.kind)}")
            return Outcome.Skipped
        }
        // Out of space with room left on the phone: this file alone doesn't fit. Retrying fails the same way.
        val doesNotFit = cause == RunStopCause.DeviceStorageFull
        val kind: TelegramErrorKind = if (doesNotFit) TelegramErrorKind.Permanent else when (e) {
            is StorageError -> e.telegramKind
            is TelegramException -> TelegramErrorClassifier.classify(e.code, e.message)
            is UploadStalledException -> TelegramErrorKind.Transient
            // A retry in this run would read the file again and fail the same way.
            is NotEnoughSpaceException, is OriginalUnavailableException, is LibraryException, is CryptoException, is SizeMismatchException -> TelegramErrorKind.Permanent
            else -> TelegramErrorKind.Transient
        }
        val reason = failureReason(e, doesNotFit)
        // Changed while it was read: hash it again next time.
        if (e is FileChangedException) item = item.copy(sha256 = "", assetModifiedAt = null)
        item = when (kind) {
            is TelegramErrorKind.FloodWait -> {
                // Compute notBefore first so floodGate.untilMs() is never earlier than item.notBefore.
                val updated = item.reduced(JobEvent.FloodWait(kind.seconds))
                holdFor(kind.seconds)
                updated
            }
            TelegramErrorKind.Transient -> item.reduced(JobEvent.Error(reason, transient = true))
            TelegramErrorKind.Auth, TelegramErrorKind.Permanent -> item.reduced(JobEvent.Error(reason, transient = false))
        }
        store.upsert(listOf(item))
        val detail = when (e) {
            is TelegramException -> "Telegram(${e.code}): ${e.message}"
            else -> listOfNotNull(e::class.simpleName, e.message).joinToString(": ")
        }
        return if (item.status == ItemStatus.Failed) {
            if (e is OriginalUnavailableException && item.localId != null) store.ignoreAsset(item.localId!!, reason, item.assetModifiedAt)
            AppLog.error("Upload failed (${item.kind}, ${item.fileSize shr 10} KB, attempt ${item.attempts}): $detail")
            Outcome.Failed
        } else {
            AppLog.info("Upload will retry (${item.kind}, ${item.fileSize shr 10} KB, attempt ${item.attempts}): $detail")
            Outcome.RetryLater
        }
    }

    private class Counter {
        private var uploaded = 0; private var duplicate = 0; private var failed = 0; private var done = 0
        var videos = 0
            private set

        @Synchronized fun record(o: Outcome, video: Boolean): Pair<Int, Triple<Int, Int, Int>> {
            when (o) {
                Outcome.Uploaded -> { uploaded++; if (video) videos++ }
                Outcome.Duplicate -> duplicate++
                Outcome.Failed -> failed++
                Outcome.Skipped, Outcome.RetryLater -> Unit
            }
            done++
            return done to Triple(uploaded, duplicate, failed)
        }

        @Synchronized fun snapshot() = Triple(uploaded, duplicate, failed)
    }

    companion object {
        const val MAX_CONCURRENT_UPLOADS = 2
        const val MAX_DRIVE_UPLOADS = 4
        /** Background uploads stop themselves here, before Android's 10-minute kill, so the next run can be booked. */
        const val BACKGROUND_BUDGET_MS = 9 * 60 * 1000L
        /** How long an upload already sending at the deadline may take to finish before it is cancelled. */
        const val IN_FLIGHT_GRACE_MS = 30_000L
        const val UPLOAD_SPACING_MS = 1_500L
        const val SNAPSHOT_EVERY = 500
        const val SNAPSHOT_UPTO = "snapshotUpto"
        const val SNAPSHOT_MESSAGE = "snapshotMessageId"
        const val DAILY_CAP_SECONDS = 24 * 60 * 60L

        /** Seconds to hold uploads when [e] is a FLOOD_WAIT / rate-limit error, or null otherwise. */
        internal fun floodWaitSeconds(e: Throwable): Int? = when (e) {
            is StorageError -> (e.telegramKind as? TelegramErrorKind.FloodWait)?.seconds?.let { maxOf(1, it) }
            is TelegramException -> (TelegramErrorClassifier.classify(e.code, e.message) as? TelegramErrorKind.FloodWait)?.seconds
            else -> null
        }

        /** Plain user-facing failure sentence for a failed backup item (never developer exception text). */
        internal fun failureReason(e: Throwable, doesNotFit: Boolean): String = when {
            doesNotFit -> RunStopClassifier.FILE_DOES_NOT_FIT
            e is StorageError.RateLimited && e.retryAfterSeconds >= DAILY_CAP_SECONDS ->
                "Google Drive has reached its upload limit for today. Backup continues in 24 hours."
            e is StorageError -> e.userMessage
            e is TelegramException -> TelegramErrors.friendly(e.code, e.message)
            else -> e.message ?: "The upload failed."
        }
    }
}
