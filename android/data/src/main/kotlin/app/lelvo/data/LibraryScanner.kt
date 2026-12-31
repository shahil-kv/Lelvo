package app.lelvo.data

import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.format.CaptionCodec
import app.lelvo.core.format.CloudMessage
import app.lelvo.core.format.DeviceLog
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.IndexSnapshot
import app.lelvo.core.format.MetaLog
import app.lelvo.core.format.TrashLog
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryIndexer
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.ScanPaging
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.core.storage.ListCursor
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.storage.StorageRetry
import app.lelvo.core.storage.StoredObject
import app.lelvo.core.support.AppLog
import app.lelvo.data.index.LibraryStore
import app.lelvo.data.storage.ActiveStorage
import app.lelvo.telegram.TdClient
import app.lelvo.telegram.TdFiles
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.drinkless.tdlib.TdApi
import java.io.File
import kotlin.coroutines.cancellation.CancellationException

/**
 * Reads the library into the index (docs/CLOUD_FORMAT.md §7; iOS `LibraryService.scanChannel`): a full scan
 * of every object, or a recent one of objects since the last scan; Recently Deleted and favorites and albums
 * notes; the index snapshot on a phone with an empty index; and live changes from the user's other devices while the
 * app runs. Read-only on storage.
 */
class LibraryScanner(
    private val files: TdFiles,
    private val library: LibraryService,
    private val store: LibraryStore,
    private val td: TdClient,
    private val storage: ActiveStorage,
) {
    data class Summary(
        val messages: Int = 0,
        val items: Int = 0,
        val incomplete: Int = 0,
        val orphans: Int = 0,
        val unreadable: Int = 0,
        val trashNotes: Int = 0,
        val metaNotes: Int = 0,
        val snapshots: Int = 0,
        val fromSnapshot: Boolean = false,
    ) {
        override fun toString() =
            "$messages messages: $items items ($incomplete incomplete), $orphans duplicates; notes: $trashNotes Recently Deleted, " +
                "$metaNotes favorites and albums; $snapshots index snapshots"
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    // One scan at a time, and live deletes in between, never during: two at once wrote into the index together on iOS.
    private val gate = Mutex()
    @Volatile private var lastFull: Triple<String, Long, Summary>? = null
    @Volatile private var lastRecent: Triple<String, Long, Summary>? = null

    data class InitialScanResult(
        val summary: Summary,
        val continuingInBackground: Boolean,
    )

    /** Reads every message/object of the library and rebuilds the index from it. */
    suspend fun fullScan(progress: (Int) -> Unit = {}): Summary = scan(full = true, progress)

    /**
     * Reads the newest batch of the library (1 page of 200 on Drive, 2 pages of 100 on Telegram) so onboarding can
     * open the timeline within seconds, then continues restoring remaining pages in the background.
     */
    suspend fun scanInitial(
        onBackgroundBatch: (suspend () -> Unit)? = null,
        progress: (Int) -> Unit = {},
    ): InitialScanResult = withContext(Dispatchers.IO) {
        gate.withLock {
            val (loc, provider) = storage.currentPinnedLocation() ?: throw LibraryException.notALibrary
            val keys = library.keys ?: throw LibraryException.wrongPassphrase
            if (library.location != loc) throw StorageError.NoLibrary
            if (store.meta(LIBRARY) != loc.key) {
                store.meta(LIBRARY)?.let { choices?.save(it, store) }
                store.deleteAll()
                store.setMeta(LIBRARY, loc.key)
                if (choices?.restore(loc.key, store) == true) {
                    onChoicesRestored?.invoke()
                }
            }
            if (loc is LibraryLocation.Drive) {
                library.repairDriveHeaderOnce()
                val scanned = scanDriveProvider(provider, keys.captionKey, progress, pageSize = 200, maxPages = 1)
                if (library.location != loc) throw StorageError.NoLibrary
                if (scanned.devices.isNotEmpty()) {
                    onDeviceObjectsScanned?.invoke(scanned.devices, scanned.reachedEnd, loc, keys.captionKey)
                }
                var s = applyDriveBatch(loc, provider, keys.master, keys.captionKey, scanned, covered = scanned.reachedEnd)
                if (scanned.reachedEnd || scanned.lastCursor == null) {
                    AppLog.info("Initial Drive restore finished in 1 page: ${s.messages} objects, ${s.items} items")
                    followDriveChanges()
                    return@withLock InitialScanResult(s, continuingInBackground = false)
                }
                val nextCursor = scanned.lastCursor
                AppLog.info("Initial Drive restore batch ready (${s.messages} files found); continuing in background")
                scope.launch { continueDriveRestore(loc, provider, keys.master, keys.captionKey, nextCursor, onBackgroundBatch) }
                return@withLock InitialScanResult(s, continuingInBackground = true)
            }
            val chatId = (loc as LibraryLocation.Telegram).chatId
            val allowSnapshot = !store.hasCloudParts()
            val scanned = scanProvider(
                provider = provider,
                captionKey = keys.captionKey,
                stopAtMessageId = 0L,
                allowSnapshot = allowSnapshot,
                pagePaceMs = if (td.isFreshLoginSession) 600L else 250L,
                readSnapshot = { caption, ref -> readSnapshot(provider, caption, ref, keys.master, keys.captionKey) },
                progress = progress,
                maxPages = 2,
            )
            if (library.chatId != chatId) throw StorageError.NoLibrary
            var s = Summary(
                messages = scanned.messages,
                unreadable = scanned.unreadable,
                trashNotes = scanned.trash.size,
                metaNotes = scanned.meta.size,
                snapshots = scanned.snapshots,
            )
            readTrashNotes(provider, scanned.trash, keys.master, keys.captionKey)
            val newMetaIds = readMetaNotes(provider, scanned.meta, keys.master, keys.captionKey)
            if (scanned.devices.isNotEmpty()) {
                onDeviceObjectsScanned?.invoke(scanned.devices, scanned.reachedEnd, loc, keys.captionKey)
            }
            scanned.fromSnapshot?.let { snapshot ->
                val cloud = ArrayList(scanned.cloud)
                val read = cloud.map { it.messageId }.toHashSet()
                cloud += snapshot.messages.filter { it.messageId !in read }
                s = merge(cloud, full = false, s)
                applyTrashNotes(messagesSeen = false)
                applyMetaNotes(only = null)
                if (scanned.newest > 0) store.setMeta(LAST_SCAN, scanned.newest.toString())
                val delayFresh = td.isFreshLoginSession
                scope.launch {
                    if (delayFresh) delay(60_000L)
                    runCatching { scan(full = true) }
                }
                return@withLock InitialScanResult(s.copy(fromSnapshot = true), continuingInBackground = false)
            }
            val covered = scanned.reachedEnd
            s = merge(scanned.cloud, full = covered, s)
            applyTrashNotes(messagesSeen = covered)
            applyMetaNotes(only = if (covered) null else newMetaIds + scanned.cloud.map { it.meta.id })
            if (scanned.newest > 0) store.setMeta(LAST_SCAN, scanned.newest.toString())
            if (covered) {
                store.setMeta(LAST_FULL_SCAN_AT, System.currentTimeMillis().toString())
                store.setMeta(REPAIRED, "1")
                lastFull = Triple(loc.key, System.currentTimeMillis(), s)
                return@withLock InitialScanResult(s, continuingInBackground = false)
            }
            val nextCursor = scanned.lastCursor ?: return@withLock InitialScanResult(s, continuingInBackground = false)
            AppLog.info("Initial Telegram restore batch ready (${s.messages} files found); continuing in background")
            scope.launch { continueTelegramRestore(loc, provider, keys.master, keys.captionKey, nextCursor, onBackgroundBatch) }
            InitialScanResult(s, continuingInBackground = true)
        }
    }

    private suspend fun applyDriveBatch(
        loc: LibraryLocation.Drive,
        provider: StorageProvider,
        master: ByteArray,
        captionKey: ByteArray,
        scanned: DriveScanResult,
        covered: Boolean,
    ): Summary {
        var s = Summary(
            messages = scanned.objects,
            unreadable = scanned.unreadable,
            trashNotes = scanned.trash.size,
            metaNotes = scanned.meta.size,
        )
        if (scanned.trash.isNotEmpty()) readTrashNotes(provider, scanned.trash, master, captionKey)
        val newMetaIds = if (scanned.meta.isEmpty()) emptySet() else readMetaNotes(provider, scanned.meta, master, captionKey)
        s = merge(scanned.cloud, full = covered, summary = s).copy(orphans = 0)
        applyTrashNotes(messagesSeen = covered)
        applyMetaNotes(only = if (covered) null else newMetaIds + scanned.cloud.map { it.meta.id })
        val newestMs = scanned.newestEpochMs
        val seenUpToMs = store.meta(DRIVE_SEEN_UP_TO)?.toLongOrNull()
        if (newestMs != null && newestMs > (seenUpToMs ?: Long.MIN_VALUE)) {
            store.setMeta(DRIVE_SEEN_UP_TO, newestMs.toString())
        }
        if (covered) {
            store.setMeta(LAST_FULL_SCAN_AT, System.currentTimeMillis().toString())
            store.setMeta(REPAIRED, "1")
            lastFull = Triple(loc.key, System.currentTimeMillis(), s)
        }
        return s
    }

    private suspend fun continueDriveRestore(
        loc: LibraryLocation.Drive,
        provider: StorageProvider,
        master: ByteArray,
        captionKey: ByteArray,
        startCursor: ListCursor,
        onBatch: (suspend () -> Unit)?,
    ) {
        runCatching {
            var cursor: ListCursor? = startCursor
            while (cursor != null) {
                gate.withLock {
                    if (library.location != loc) return
                    val scanned = scanDriveProvider(provider, captionKey, pageSize = 1000, startAfter = cursor, maxPages = 1)
                    if (library.location != loc) return
                    applyDriveBatch(loc, provider, master, captionKey, scanned, covered = false)
                    cursor = if (scanned.reachedEnd) null else scanned.lastCursor
                    if (cursor == null) {
                        store.setMeta(LAST_FULL_SCAN_AT, System.currentTimeMillis().toString())
                        store.setMeta(REPAIRED, "1")
                        applyTrashNotes(messagesSeen = false)
                        applyMetaNotes(only = null)
                        followDriveChanges()
                        AppLog.info("Background Drive restore finished")
                    }
                }
                onBatch?.invoke()
            }
        }.onFailure {
            if (it is CancellationException) throw it
            AppLog.warn("Background Drive restore stopped: ${it.message}")
        }
    }

    private suspend fun continueTelegramRestore(
        loc: LibraryLocation.Telegram,
        provider: StorageProvider,
        master: ByteArray,
        captionKey: ByteArray,
        startCursor: ListCursor,
        onBatch: (suspend () -> Unit)?,
    ) {
        runCatching {
            var cursor: ListCursor? = startCursor
            while (cursor != null) {
                gate.withLock {
                    if (library.chatId != loc.chatId) return
                    val scanned = scanProvider(
                        provider = provider,
                        captionKey = captionKey,
                        startAfter = cursor,
                        pagePaceMs = if (td.isFreshLoginSession) 600L else 250L,
                        maxPages = 2,
                    )
                    if (library.chatId != loc.chatId) return
                    val s = Summary(messages = scanned.messages, unreadable = scanned.unreadable)
                    readTrashNotes(provider, scanned.trash, master, captionKey)
                    val newMetaIds = readMetaNotes(provider, scanned.meta, master, captionKey)
                    merge(scanned.cloud, full = false, s)
                    applyTrashNotes(messagesSeen = false)
                    applyMetaNotes(only = newMetaIds + scanned.cloud.map { it.meta.id })
                    cursor = if (scanned.reachedEnd) null else scanned.lastCursor
                    if (cursor == null) {
                        store.setMeta(LAST_FULL_SCAN_AT, System.currentTimeMillis().toString())
                        store.setMeta(REPAIRED, "1")
                        applyTrashNotes(messagesSeen = false)
                        applyMetaNotes(only = null)
                        AppLog.info("Background Telegram restore finished")
                    }
                }
                onBatch?.invoke()
            }
        }.onFailure {
            if (it is CancellationException) throw it
            AppLog.warn("Background Telegram restore stopped: ${it.message}")
        }
    }

    /**
     * `full == false` only reads messages newer than the last scan (on Drive, always lists the whole folder).
     * A full scan of this library that finished while this one waited has already done the work.
     */
    suspend fun scan(full: Boolean, progress: (Int) -> Unit = {}): Summary = withContext(Dispatchers.IO) {
        val asked = System.currentTimeMillis()
        gate.withLock {
            val currentKey = library.location?.key
            lastFull?.let { (locKey, finished, summary) -> if (currentKey != null && locKey == currentKey && finished > asked) return@withLock summary }
            // Avoid an immediate re-scan right after login or foreground open when the user taps Back up now.
            if (!full && currentKey != null) {
                lastRecent?.let { (locKey, finished, summary) ->
                    if (locKey == currentKey && System.currentTimeMillis() - finished < 15_000L) return@withLock summary
                }
            }
            val result = scanChannel(full, progress)
            if (currentKey != null && library.location?.key == currentKey) {
                lastRecent = Triple(currentKey, System.currentTimeMillis(), result)
            }
            result
        }
    }

    /**
     * Brings the index up to date after launch, foreground, or sign-in: a full scan once a week, otherwise a quick
     * delta scan (Telegram: messages newer than `lastScan`; Drive: objects created since `driveSeenUpTo - 6 h`).
     */
    suspend fun catchUp(): Summary {
        val loc = library.location ?: throw LibraryException.notALibrary
        if (loc is LibraryLocation.Telegram) {
            files.ensureChat(loc.chatId)
            // Opening the chat makes TDLib ask Telegram what changed while it wasn't listening, and sends live updates.
            runCatching { td.send(TdApi.OpenChat(loc.chatId)) }
                .onFailure { if (it is CancellationException) throw it }
        }
        val lastFullAt = store.meta(LAST_FULL_SCAN_AT)?.toLongOrNull()
        return scan(full = TrashLog.needsFullScan(lastFullAt, System.currentTimeMillis()))
    }

    /** Extra copies of already-stored parts found by the last full scan; safe to delete, the first copy stays. */
    suspend fun duplicateMessageIds(): List<Long> = store.meta(DUPLICATES)?.split(',')?.mapNotNull { it.toLongOrNull() } ?: emptyList()

    suspend fun forgetDuplicateMessages() = store.setMeta(DUPLICATES, null)

    internal class FoundNote(
        val messageId: Long,
        val date: Long,
        val caption: String,
        val ref: ObjectRef,
        val objectId: String? = null,
        val dateMs: Long = date * 1000L,
    ) {
        val storageKey: String get() = objectId ?: messageId.toString()
    }

    internal data class ProviderScanResult(
        val cloud: List<CloudMessage>,
        val trash: List<FoundNote>,
        val meta: List<FoundNote>,
        val devices: List<StoredObject> = emptyList(),
        val fromSnapshot: IndexSnapshot.Body?,
        val messages: Int,
        val snapshots: Int,
        val unreadable: Int,
        val newest: Long,
        val reachedEnd: Boolean,
        val lastCursor: ListCursor?,
    )

    private suspend fun scanChannel(requestedFull: Boolean, progress: (Int) -> Unit): Summary {
        val (loc, provider) = storage.currentPinnedLocation() ?: throw LibraryException.notALibrary
        val keys = library.keys ?: throw LibraryException.wrongPassphrase
        if (library.location != loc) throw StorageError.NoLibrary
        // Bug #10: the index is a cache of one library (`loc.key`). Another library chosen or created since
        // starts from empty so none of an earlier library's rows ever show as backed up here.
        if (store.meta(LIBRARY) != loc.key) {
            store.meta(LIBRARY)?.let { choices?.save(it, store) }
            store.deleteAll()
            store.setMeta(LIBRARY, loc.key)
            if (choices?.restore(loc.key, store) == true) {
                onChoicesRestored?.invoke()
            }
        }
        if (loc is LibraryLocation.Drive) {
            library.repairDriveHeaderOnce()
            return scanDrive(loc, provider, keys.captionKey, requestedFull, progress)
        }
        val chatId = (loc as LibraryLocation.Telegram).chatId
        // The first scan of this index is always full, so every item is built from its own captions.
        val full = requestedFull || store.meta(REPAIRED) == null
        val stopAt = if (full) 0L else store.meta(LAST_SCAN)?.toLongOrNull() ?: 0L
        // A phone with an empty index (new phone, reinstall) can take everything older than the newest snapshot from it.
        val allowSnapshot = full && !store.hasCloudParts()
        val scanned = scanProvider(
            provider = provider,
            captionKey = keys.captionKey,
            stopAtMessageId = stopAt,
            allowSnapshot = allowSnapshot,
            pagePaceMs = if (td.isFreshLoginSession) 600L else 250L,
            readSnapshot = { caption, ref -> readSnapshot(provider, caption, ref, keys.master, keys.captionKey) },
            progress = progress,
        )
        val cloud = ArrayList(scanned.cloud)
        val trash = scanned.trash
        val meta = scanned.meta
        val fromSnapshot = scanned.fromSnapshot
        val newest = scanned.newest
        val reachedEnd = scanned.reachedEnd
        var s = Summary(
            messages = scanned.messages,
            unreadable = scanned.unreadable,
            trashNotes = trash.size,
            metaNotes = meta.size,
            snapshots = scanned.snapshots,
        )
        // Abort if the active library switched during the scan: never mark another library covered or items missing.
        if (library.chatId != chatId) throw StorageError.NoLibrary
        // Only a scan that reached the end may decide that something is gone from the library. One that stopped
        // early treats itself as a recent scan, and the next one starts again from the top.
        val covered = full && reachedEnd
        if (full && !reachedEnd && fromSnapshot == null) AppLog.info("Library scan stopped before the end of the channel; nothing was marked missing")

        // Before the scan position moves: a note that couldn't be downloaded is read again by the next scan.
        readTrashNotes(provider, trash, keys.master, keys.captionKey)
        val skippedBefore = skippedMetaNotes
        skippedMetaNotes = false
        val newMetaIds = readMetaNotes(provider, meta, keys.master, keys.captionKey)
        onDeviceObjectsScanned?.invoke(scanned.devices, covered, loc, keys.captionKey)
        val readSkippedMeta = skippedMetaNotes
        // A recent scan reads only new notes: one skipped earlier is still there, unread.
        if (!full) skippedMetaNotes = skippedBefore || readSkippedMeta

        fromSnapshot?.let { snapshot ->
            // Newer messages read above win over the snapshot's copy of the same message.
            val read = cloud.map { it.messageId }.toHashSet()
            cloud += snapshot.messages.filter { it.messageId !in read }
            s = merge(cloud, full = false, s)
            applyTrashNotes(messagesSeen = false)
            applyMetaNotes(only = null)
            if (newest > 0) store.setMeta(LAST_SCAN, newest.toString())
            AppLog.info("Library restored from the index snapshot up to message ${snapshot.upto}: ${s.items} items, ${s.messages} newer messages read; checking the whole channel next")
            // The channel is the truth: a full scan in the background catches anything deleted since the snapshot.
            // On a freshly logged-in session, wait a minute first so Telegram only sees 1–2 requests right after login.
            val delayFresh = td.isFreshLoginSession
            scope.launch {
                if (delayFresh) delay(60_000L)
                runCatching { scan(full = true) }
            }
            return s.copy(fromSnapshot = true)
        }

        s = merge(cloud, covered, s)
        if (covered) {
            store.setMeta(LAST_FULL_SCAN_AT, System.currentTimeMillis().toString())
            // Notes no longer in the channel: removed by a device whose 30 days were over, or in the Telegram app. Only
            // up to where this scan read: a note sent during the scan is newer, and dropping it would undo that delete.
            val trashIn = trash.map { it.messageId }.toHashSet()
            store.removeTrashNotes(store.trashNotes().map { it.messageId }.filter { it !in trashIn && it <= newest })
            val metaIn = meta.map { it.messageId }.toHashSet()
            store.removeMetaNotes(store.metaNotes().map { it.messageId }.filter { it !in metaIn && it <= newest })
        }
        applyTrashNotes(messagesSeen = covered)
        // After the merge, which takes favorites and albums from the captions: notes go on top. A recent scan only
        // touches the items it read and the items in new notes; a full scan checks every one.
        applyMetaNotes(only = if (full) null else newMetaIds + cloud.map { it.meta.id })
        if (newest > 0) store.setMeta(LAST_SCAN, newest.toString())
        if (covered) {
            store.setMeta(REPAIRED, "1")
            lastFull = Triple(loc.key, System.currentTimeMillis(), s)
        }
        AppLog.info("Library scan (${if (full) "full" else "recent"}): ${s.messages} messages, ${s.items} items, ${s.incomplete} incomplete, ${s.orphans} duplicates, ${s.unreadable} unreadable")
        return s
    }

    /**
     * Restore and delta scan for Google Drive (CLOUD_FORMAT §10.4–§10.5):
     * - `full`: lists the whole folder (1,000 a page); only when `reachedEnd` (`next == null`) may missing items be marked gone.
     * - `!full`: lists only objects created after `driveSeenUpTo - 6 h` (tiny delta query, never drops rows).
     */
    private suspend fun scanDrive(
        loc: LibraryLocation.Drive,
        provider: StorageProvider,
        captionKey: ByteArray,
        requestedFull: Boolean,
        progress: (Int) -> Unit,
    ): Summary {
        val seenUpToMs = store.meta(DRIVE_SEEN_UP_TO)?.toLongOrNull()
        val full = requestedFull || seenUpToMs == null || store.meta(REPAIRED) == null
        val createdAfter = if (full) null else java.time.Instant.ofEpochMilli((seenUpToMs - DRIVE_QUICK_OVERLAP_MS).coerceAtLeast(0L))
        val scanned = scanDriveProvider(provider, captionKey, progress, createdAfter = createdAfter)
        if (library.location != loc) throw StorageError.NoLibrary
        val covered = full && scanned.reachedEnd
        var s = Summary(
            messages = scanned.objects,
            unreadable = scanned.unreadable,
            trashNotes = scanned.trash.size,
            metaNotes = scanned.meta.size,
        )
        val master = library.keys?.master
        val newMetaIds = if (master != null) {
            if (scanned.trash.isNotEmpty()) readTrashNotes(provider, scanned.trash, master, captionKey)
            if (full) skippedMetaNotes = false
            if (scanned.meta.isEmpty()) emptySet() else readMetaNotes(provider, scanned.meta, master, captionKey)
        } else emptySet()
        if (library.location != loc) throw StorageError.NoLibrary
        onDeviceObjectsScanned?.invoke(scanned.devices, covered, loc, captionKey)
        if (covered) {
            // Notes no longer in Drive (removed after 30 days, compacted, or deleted while changes token was missing).
            // Only prune notes older than the newest object seen so a note sent during this scan is never dropped.
            val cutoffMs = scanned.newestEpochMs ?: Long.MIN_VALUE
            val trashInDrive = scanned.trash.mapTo(HashSet()) { it.ref.id }
            val staleTrash = store.trashNotes()
                .filter { it.storageKey.isNotEmpty() && it.storageKey !in trashInDrive && it.dateMs <= cutoffMs }
                .map { it.storageKey }
            if (staleTrash.isNotEmpty()) store.removeTrashNoteKeys(staleTrash)
            val metaInDrive = scanned.meta.mapTo(HashSet()) { it.ref.id }
            val staleMeta = store.metaNotes()
                .filter { it.storageKey.isNotEmpty() && it.storageKey !in metaInDrive && it.dateMs <= cutoffMs }
                .map { it.storageKey }
            if (staleMeta.isNotEmpty()) store.removeMetaNoteKeys(staleMeta)
        }
        s = merge(scanned.cloud, full = covered, summary = s).copy(orphans = 0)
        if (master != null) {
            applyTrashNotes(messagesSeen = covered)
            applyMetaNotes(only = if (full) null else newMetaIds + scanned.cloud.map { it.meta.id })
        }
        val newestMs = scanned.newestEpochMs
        if (newestMs != null && newestMs > (seenUpToMs ?: Long.MIN_VALUE)) {
            store.setMeta(DRIVE_SEEN_UP_TO, newestMs.toString())
        }
        if (covered) {
            store.setMeta(LAST_FULL_SCAN_AT, System.currentTimeMillis().toString())
            store.setMeta(REPAIRED, "1")
            lastFull = Triple(loc.key, System.currentTimeMillis(), s)
        }
        AppLog.info("Drive library read (${if (full) "full" else "recent"}): ${s.messages} objects, ${s.items} items, ${s.incomplete} incomplete, ${s.unreadable} unreadable")
        followDriveChanges()
        return s
    }

    /**
     * Files deleted or trashed in Drive since the last look (the Drive website, another device: EDGE_CASES F9). A quick
     * listing only finds new files, so without this an item deleted on the website stayed "backed up" until the weekly
     * full scan. Offline or Drive busy: the next scan tries again.
     */
    private suspend fun followDriveChanges() {
        try {
            val found = library.driveGoneSince(store.meta(DRIVE_CHANGES))
            if (found == null) {
                // Drive no longer knows where this phone was: the next scan reads the whole library, which finds it.
                store.setMeta(DRIVE_CHANGES, null)
                store.setMeta(REPAIRED, null)
                return
            }
            val (gone, next) = found
            if (gone.isNotEmpty()) {
                store.removeTrashNoteKeys(gone)
                store.removeMetaNoteKeys(gone)
                applyDriveDeletes(gone)
            }
            store.setMeta(DRIVE_CHANGES, next)
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            AppLog.warn("Couldn't check Google Drive for changes: ${e::class.simpleName}")
        }
    }

    /** [applyDeletes] for a Drive library: the same rules as a full scan for the items that owned these files. */
    private suspend fun applyDriveDeletes(objects: Set<String>) {
        val changed = ArrayList<LibraryItem>()
        var removed = 0
        for (item in store.allItems()) {
            when (val outcome = LibraryIndexer.afterDeletingObjects(objects, item)) {
                LibraryIndexer.DeleteOutcome.Unchanged -> Unit
                is LibraryIndexer.DeleteOutcome.Update -> changed += outcome.item
                LibraryIndexer.DeleteOutcome.Remove -> {
                    if (item.status == ItemStatus.Trashed) store.forgetDeletedItem(item) else store.delete(item.id)
                    removed++
                }
            }
        }
        store.upsert(changed)
        if (changed.isNotEmpty() || removed > 0) AppLog.info("Deleted in Google Drive outside this phone: $removed items removed, ${changed.size} updated")
    }

    /** Merges scanned items into the index, keeping what only this phone knows (iOS `merge`). */
    private suspend fun merge(cloud: List<CloudMessage>, full: Boolean, summary: Summary): Summary {
        // Only a full scan needs every item (to find the ones gone from the channel). A recent scan runs on every backup
        // and sync, so it reads just the items its messages belong to: not 40k rows each time.
        val existing = (if (full) store.allItems() else store.items(cloud.map { it.meta.id }.toHashSet())).associateBy { it.id }
        // A recent scan only sees new messages; combine them with the parts already known.
        // Telegram excludes by messageId; Drive excludes by objectRef (ranks are ephemeral per listing).
        val messages = if (full) cloud else {
            val scannedIds = cloud.filter { it.objectRef == null }.map { it.messageId }.toHashSet()
            val scannedRefs = cloud.mapNotNull { it.objectRef }.toHashSet()
            cloud + existing.values.flatMap { LibraryIndexer.knownMessages(it, scannedIds) }
                .filter { msg -> msg.objectRef == null || msg.objectRef !in scannedRefs }
        }
        val result = LibraryIndexer.build(messages)
        val merged = ArrayList<LibraryItem>(result.items.size)
        // Favorites and albums notes go on in the same write as the captions: written one after the other, the
        // timeline briefly showed favorites as the captions had them.
        val metaLatest = MetaLog.latest(store.metaNotes())
        val metaWaiting = library.location?.let { store.queuedMetaChanges(it.key) } ?: emptyMap()
        for (built in result.items) {
            val local = existing[built.id]
            var item = built
            if (metaLatest.containsKey(item.id) || metaWaiting.containsKey(item.id)) {
                val applied = MetaLog.apply(
                    MetaLog.values(item.id, metaLatest, metaWaiting[item.id]),
                    item.favorite, item.locked, item.albums,
                )
                if (applied.changed) {
                    item = item.copy(
                        favorite = applied.favorite ?: false,
                        locked = applied.locked ?: false,
                        albums = applied.albums ?: emptyList(),
                    )
                }
            }
            if (local != null) {
                item = item.keepingLocalState(local)
                // Incomplete ones too: Recently Deleted can hold an item missing a part.
                if (local.status == ItemStatus.Trashed) item = item.copy(status = ItemStatus.Trashed, trashedAt = local.trashedAt)
                if (item.status != ItemStatus.BackedUp && (local.status == ItemStatus.Uploading || local.status == ItemStatus.Queued) && !item.isStrandedInCloud) {
                    // Still being uploaded by this phone: keep the queue state, update known parts.
                    item = item.copy(status = local.status, lastError = local.lastError, attempts = local.attempts, notBefore = local.notBefore,
                        transientFailure = local.transientFailure, autoRetriedAt = local.autoRetriedAt)
                }
                if (item == local) continue
            }
            merged += item
        }
        if (full) {
            val seen = result.items.map { it.id }.toHashSet()
            for (item in existing.values) {
                if (item.id in seen) continue
                when {
                    // Deleted elsewhere while in Recently Deleted here: nothing left to recover.
                    item.status == ItemStatus.Trashed -> store.forgetDeletedItem(item)
                    // Vanished from the channel: a photo still on this phone uploads again; anything else goes.
                    item.hasCloudParts && item.status == ItemStatus.BackedUp ->
                        if (item.localId != null) merged += item.copy(status = ItemStatus.Failed, parts = emptyMap(), lastError = LibraryIndexer.NOT_FOUND)
                        else store.delete(item.id)
                }
            }
        }
        if (merged.isNotEmpty()) store.upsert(merged)
        // Extra copies of stored parts, for Backup → Extra copies (Telegram only; Drive ranks are ephemeral).
        if (full) {
            store.setMeta(
                DUPLICATES,
                if (library.usesTelegram) result.orphanMessageIds.takeIf { it.isNotEmpty() }?.joinToString(",") else null,
            )
        }
        return summary.copy(
            items = result.items.size, incomplete = result.items.count { it.status != ItemStatus.BackedUp },
            orphans = result.orphanMessageIds.size,
        )
    }

    // Recently Deleted across devices (docs/CLOUD_FORMAT.md §7.2)

    /** Downloads notes this phone hasn't read. A network failure throws; a damaged note changes nothing. */
    private suspend fun readTrashNotes(provider: StorageProvider, found: List<FoundNote>, master: ByteArray, captionKey: ByteArray) {
        val known = store.trashNotes().map { it.storageKey }.toHashSet()
        for (note in found) {
            if (note.storageKey in known) continue
            val caption = note.caption.takeIf { it.startsWith(TrashLog.ENCRYPTED_PREFIX) }?.let { TrashLog.parseCaption(it, captionKey) }
            val body = caption?.let { c -> download(provider, note.ref, master)?.let { TrashLog.read(it, c) } }
            if (body == null) { AppLog.warn("Skipped a Recently Deleted note that can't be read"); continue }
            store.addTrashNote(TrashLog.Note(note.messageId, note.date, body.op, body.ids, note.objectId, note.dateMs))
        }
    }

    /**
     * Makes the index follow the newest note of each item. Notes stay stored, so one that arrived before its photo
     * takes effect later. Changes this phone hasn't sent yet are newer than any note.
     */
    private suspend fun applyTrashNotes(messagesSeen: Boolean) {
        val earlier = store.trashNotes()
        if (earlier.isEmpty()) return
        // This order, as a send may finish meanwhile: an item's change is queued with it, and its note is stored
        // before the row goes. So each item read here is either waiting or its note is in `notes` (iOS).
        val items = store.items(TrashLog.latest(earlier).keys)
        val waiting = library.location?.let { store.queuedTrashChanges(it.key).values.flatten().toHashSet() } ?: emptySet()
        val newest = TrashLog.latest(store.trashNotes())
        val changed = ArrayList<LibraryItem>()
        var removed = 0
        for (item in items) {
            if (item.id in waiting) continue
            val note = newest[item.id] ?: continue
            when (val action = TrashLog.action(item, note, messagesSeen)) {
                TrashLog.Action.Remove -> { store.forgetDeletedItem(item); removed++ }
                else -> TrashLog.apply(action, item)?.let { changed += it }
            }
        }
        store.upsert(changed)
        if (changed.isNotEmpty() || removed > 0) AppLog.info("Recently Deleted synced: ${changed.size} items updated, $removed removed")
    }

    // Favorites and albums across devices (docs/CLOUD_FORMAT.md §7.3)

    /** Downloads notes this phone hasn't read; returns the items they're about. */
    private suspend fun readMetaNotes(provider: StorageProvider, found: List<FoundNote>, master: ByteArray, captionKey: ByteArray): Set<String> {
        val known = store.metaNotes().map { it.storageKey }.toHashSet()
        val touched = HashSet<String>()
        for (note in found) {
            if (note.storageKey in known) continue
            val caption = note.caption.takeIf { it.startsWith(MetaLog.ENCRYPTED_PREFIX) }?.let { MetaLog.parseCaption(it, captionKey) }
            val body = caption?.let { c -> download(provider, note.ref, master)?.let { MetaLog.read(it, c) } }
            if (body == null) { skippedMetaNotes = true; AppLog.warn("Skipped a favorites and albums note that can't be read"); continue }
            store.addMetaNote(MetaLog.Note(note.messageId, note.date, body.op, body.ids, body.album, note.objectId, note.dateMs))
            touched += body.ids
        }
        return touched
    }

    /**
     * Makes each item's favorite, Locked Folder flag and albums follow its newest notes, with changes this phone
     * hasn't sent yet on top. Each item is changed in place, so an upload finishing meanwhile isn't undone.
     * [only]: just these items (and any with changes waiting).
     */
    private suspend fun applyMetaNotes(only: Set<String>?) {
        val notes = store.metaNotes()
        val waiting = library.location?.let { store.queuedMetaChanges(it.key) } ?: emptyMap()
        if (notes.isEmpty() && waiting.isEmpty()) return
        val latest = MetaLog.latest(notes)
        val ids = (only?.intersect(latest.keys) ?: latest.keys) + waiting.keys
        if (ids.isEmpty()) return
        var changed = 0
        for (item in store.items(ids)) {
            val values = MetaLog.values(item.id, latest, waiting[item.id])
            if (!MetaLog.apply(values, item.favorite, item.locked, item.albums.ifEmpty { null }).changed) continue
            store.update(item.id) { now ->
                val applied = MetaLog.apply(values, now.favorite, now.locked, now.albums.ifEmpty { null })
                if (applied.changed) {
                    now.copy(
                        favorite = applied.favorite ?: false,
                        locked = applied.locked ?: false,
                        albums = applied.albums ?: emptyList(),
                    )
                } else {
                    now
                }
            }
            changed++
        }
        if (changed > 0) {
            AppLog.info("Favorites, albums and Locked Folder synced: $changed items updated")
            onMetaApplied?.invoke()
        }
    }

    /** No full scan has finished for this index yet (iOS `needsRepairScan`): notes and deletes wait for one. */
    suspend fun needsFullScan(): Boolean = store.meta(REPAIRED) == null

    /** Kept per library outside the index; set by the app. */
    var choices: app.lelvo.data.sync.LibraryChoices? = null

    /** Changes waiting from an earlier visit to this library were put back: they go now. */
    var onChoicesRestored: (() -> Unit)? = null

    /** After favorites / Locked Folder / albums notes are applied (iOS GalleryModel refreshes locked ids). */
    var onMetaApplied: (() -> Unit)? = null

    /** After encrypted device presence notes (`CGD1E:`) are listed during any scan (zero extra downloads). */
    var onDeviceObjectsScanned: ((objects: List<StoredObject>, full: Boolean, location: LibraryLocation, captionKey: ByteArray) -> Unit)? = null

    /** After this phone sent notes (iOS calls these on `LibraryService`): every device now uses Telegram's date. */
    suspend fun applyTrashNotesNow() = gate.withLock { applyTrashNotes(messagesSeen = false) }

    suspend fun applyMetaNotesNow(only: Set<String>?) = gate.withLock { applyMetaNotes(only) }

    /** Whether the last read skipped a favorites and albums note; compaction waits, so it can't overwrite it. */
    @Volatile var skippedMetaNotes = false
        private set

    /** Another device finished with a Recently Deleted note while this phone is open (iOS `followOtherDevice`). */
    var onTrashNoteRemoved: (() -> Unit)? = null

    /** A note's document, decrypted; null when it can't be opened. A network failure throws. */
    private suspend fun download(provider: StorageProvider, ref: ObjectRef, master: ByteArray): ByteArray? {
        val tmp = File.createTempFile("lelvo-note-", ".bin")
        try {
            provider.download(ref, tmp)
            return runCatching { FileCrypto.decrypt(tmp.readBytes(), master) }.getOrNull()
        } finally {
            tmp.delete()
        }
    }

    // Index snapshots (docs/CLOUD_FORMAT.md §7.1)

    /** Downloads and checks a snapshot; null (and a full scan instead) when anything about it is off. */
    private suspend fun readSnapshot(
        provider: StorageProvider,
        caption: String,
        ref: ObjectRef,
        master: ByteArray,
        captionKey: ByteArray,
    ): IndexSnapshot.Body? {
        val info = caption.takeIf { it.startsWith(IndexSnapshot.ENCRYPTED_PREFIX) }?.let { IndexSnapshot.parseCaption(it, captionKey) } ?: return null
        return try {
            download(provider, ref, master)?.let { IndexSnapshot.read(it, info) }
                ?: null.also { AppLog.warn("Index snapshot doesn't check out; reading the whole channel instead") }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            AppLog.warn("Couldn't read the index snapshot; reading the whole channel instead", e)
            null
        }
    }

    // Live changes from the other device

    private val pendingDeletes = HashSet<Long>()
    @Volatile private var recentScanScheduled = false
    @Volatile private var deletesScheduled = false

    /**
     * Uploads and deletes made on the user's other device show here while the app is open, instead of at the next
     * scan. Both wait a second to batch: a backup elsewhere sends a message every few seconds, and a bulk delete
     * arrives in many updates. Scans stay the catch-up path for whatever happened while the app wasn't running.
     */
    fun follow() {
        scope.launch {
            td.updates.collect { update ->
                val chatId = library.chatId ?: return@collect
                when (update) {
                    is TdApi.UpdateNewMessage -> if (update.message.chatId == chatId && update.message.sendingState == null && !recentScanScheduled) {
                        recentScanScheduled = true
                        scope.launch {
                            delay(1_000)
                            recentScanScheduled = false
                            if (library.isUnlocked && library.setupFinished) runCatching { scan(full = false) }
                                .onFailure { if (it !is CancellationException) AppLog.warn("Couldn't read new library messages", it) }
                        }
                    }
                    // Only deletes Telegram made for good, not TDLib dropping messages from its cache.
                    is TdApi.UpdateDeleteMessages -> if (update.chatId == chatId && update.isPermanent && !update.fromCache) {
                        val start = synchronized(pendingDeletes) {
                            pendingDeletes.addAll(update.messageIds.toList())
                            !deletesScheduled.also { deletesScheduled = true }
                        }
                        if (start) scope.launch { delay(1_000); applyDeletes() }
                    }
                    else -> Unit
                }
            }
        }
    }

    /** The same rules as a full scan, for the items that owned the deleted messages (iOS `applyDeletes`). */
    private suspend fun applyDeletes() = gate.withLock {
        val ids = synchronized(pendingDeletes) { pendingDeletes.toSet().also { pendingDeletes.clear(); deletesScheduled = false } }
        if (ids.isEmpty() || !library.isUnlocked) return@withLock
        val notesBefore = store.trashNotes().size
        store.removeTrashNotes(ids)
        // A note went: the other device recovered or deleted these items, so this one must follow.
        if (store.trashNotes().size < notesBefore) onTrashNoteRemoved?.let { scope.launch { it() } }
        // Favorites and albums notes go only once newer ones decide everything they did: nothing to follow.
        store.removeMetaNotes(ids)
        val changed = ArrayList<LibraryItem>()
        var removed = 0
        for (item in store.allItems()) {
            when (val outcome = LibraryIndexer.afterDeleting(ids, item)) {
                LibraryIndexer.DeleteOutcome.Unchanged -> Unit
                is LibraryIndexer.DeleteOutcome.Update -> changed += outcome.item
                LibraryIndexer.DeleteOutcome.Remove -> {
                    if (item.status == ItemStatus.Trashed) store.forgetDeletedItem(item) else store.delete(item.id)
                    removed++
                }
            }
        }
        store.upsert(changed)
        if (changed.isNotEmpty() || removed > 0) AppLog.info("Deleted on another device: ${ids.size} messages, $removed items removed, ${changed.size} updated")
    }

    internal companion object {
        const val LAST_SCAN = "lastScannedMessageId"
        const val DUPLICATES = "duplicateMessageIds"
        const val LAST_FULL_SCAN_AT = "lastChannelFullScanAt"
        const val DRIVE_SEEN_UP_TO = "driveSeenUpTo"
        const val DRIVE_CHANGES = "driveChangesToken"
        /** A quick Drive scan looks back 6 hours before the newest seen object so an in-flight upload isn't missed. */
        private const val DRIVE_QUICK_OVERLAP_MS = 6L * 3600_000L
        const val REPAIRED = "fullScanDone"
        const val LIBRARY = "libraryChatId"
        const val DEFAULT_PAGE_SIZE = 100

        /**
         * Pages through [StorageProvider.list] until the end, [stopAtMessageId],
         * a snapshot, or [ScanPaging]'s empty-page / no-progress guard. Honours [StorageError.RateLimited]
         * (`FLOOD_WAIT`) waits exactly via [sleep].
         */
        suspend fun scanProvider(
            provider: StorageProvider,
            captionKey: ByteArray,
            stopAtMessageId: Long = 0L,
            startAfter: ListCursor? = null,
            pageSize: Int = DEFAULT_PAGE_SIZE,
            allowSnapshot: Boolean = false,
            pagePaceMs: Long = 250L,
            readSnapshot: (suspend (caption: String, ref: ObjectRef) -> IndexSnapshot.Body?)? = null,
            progress: (Int) -> Unit = {},
            sleep: suspend (Long) -> Unit = { delay(it) },
            maxPages: Int? = null,
        ): ProviderScanResult {
            val cloud = ArrayList<CloudMessage>()
            val trash = ArrayList<FoundNote>()
            val meta = ArrayList<FoundNote>()
            val devices = ArrayList<StoredObject>()
            var fromSnapshot: IndexSnapshot.Body? = null
            var messages = 0
            var snapshots = 0
            var unreadable = 0
            var newest = 0L
            var cursor = startAfter
            var lastCursor = startAfter
            var emptyInARow = 0
            var reachedEnd = false
            var syntheticId = 1L
            var pagesFetched = 0

            scan@ while (true) {
                // Gentle pacing between history pages so a freshly logged-in session doesn't burst getChatHistory calls.
                if (cursor != startAfter) sleep(pagePaceMs)
                val page = retryingRateLimit(sleep) { provider.list(after = cursor, pageSize = pageSize) }
                pagesFetched++
                for (obj in page.objects) {
                    val telegramId = obj.ref.telegramMessageId
                    val msgId = telegramId ?: obj.ref.id.toLongOrNull() ?: syntheticId++
                    if (telegramId != null) {
                        newest = maxOf(newest, telegramId)
                        if (stopAtMessageId > 0L && telegramId <= stopAtMessageId) break@scan
                    }
                    messages++
                    val caption = obj.meta.caption
                    when {
                        IndexSnapshot.isSnapshot(caption) -> {
                            snapshots++
                            if (allowSnapshot) readSnapshot?.invoke(caption, obj.ref)?.let {
                                fromSnapshot = it
                                break@scan
                            }
                        }
                        TrashLog.isNote(caption) -> trash += FoundNote(msgId, obj.date.epochSecond, caption, obj.ref)
                        MetaLog.isNote(caption) -> meta += FoundNote(msgId, obj.date.epochSecond, caption, obj.ref)
                        DeviceLog.isNote(caption) -> devices += obj
                        CaptionCodec.isLelvo(caption) -> try {
                            val decoded = CaptionCodec.decode(caption, captionKey)
                            cloud += CloudMessage(
                                messageId = msgId,
                                meta = decoded,
                                fileId = obj.readHandle.orEmpty(),
                                uniqueId = obj.contentId.orEmpty(),
                                size = obj.size,
                                provider = obj.ref.provider,
                                objectId = obj.ref.id,
                            )
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            unreadable++
                        }
                    }
                }
                progress(messages)
                val next = page.next
                if (next == null) {
                    reachedEnd = true
                    break@scan
                }
                if (next == cursor) break@scan
                emptyInARow = if (page.objects.isEmpty()) emptyInARow + 1 else 0
                if (emptyInARow > ScanPaging.MAX_EMPTY_PAGES_IN_A_ROW) break@scan
                cursor = next
                lastCursor = next
                if (maxPages != null && pagesFetched >= maxPages) break@scan
            }
            return ProviderScanResult(
                cloud = cloud,
                trash = trash,
                meta = meta,
                devices = devices,
                fromSnapshot = fromSnapshot,
                messages = messages,
                snapshots = snapshots,
                unreadable = unreadable,
                newest = newest,
                reachedEnd = reachedEnd,
                lastCursor = lastCursor,
            )
        }

        internal data class DriveScanResult(
            val cloud: List<CloudMessage>,
            val objects: Int,
            val unreadable: Int,
            val reachedEnd: Boolean,
            val newestEpochMs: Long? = null,
            val trash: List<FoundNote> = emptyList(),
            val meta: List<FoundNote> = emptyList(),
            val devices: List<StoredObject> = emptyList(),
            val lastCursor: ListCursor? = null,
        )

        /**
         * Pure Drive folder scan (bug #8): lists pages of 1,000 (or objects created after [createdAfter] for a quick
         * delta scan), orders by [DriveFormat.OrderKey], assigns 1-based ranks as [CloudMessage.messageId] for the
         * indexer only while carrying [CloudMessage.objectRef], collects Recently Deleted and favorites/albums notes
         * (§10.2, §10.4), and skips non-Lelvo captions and snapshots without deleting them.
         */
        internal suspend fun scanDriveProvider(
            provider: StorageProvider,
            captionKey: ByteArray,
            progress: (Int) -> Unit = {},
            pageSize: Int = 1000,
            createdAfter: java.time.Instant? = null,
            startAfter: ListCursor? = null,
            maxPages: Int? = null,
        ): DriveScanResult {
            val all = ArrayList<StoredObject>()
            var cursor: ListCursor? = startAfter
            var lastCursor: ListCursor? = startAfter
            var reachedEnd = false
            var pagesFetched = 0
            while (true) {
                val page = if (createdAfter != null) {
                    provider.listCreatedAfter(createdAfter = createdAfter, after = cursor, pageSize = pageSize)
                } else {
                    provider.list(after = cursor, pageSize = pageSize)
                }
                pagesFetched++
                all += page.objects
                progress(all.size)
                val next = page.next
                if (next == null) {
                    reachedEnd = true
                    lastCursor = null
                    break
                }
                if (next == cursor) break
                cursor = next
                lastCursor = next
                if (maxPages != null && pagesFetched >= maxPages) break
            }
            val newestEpochMs = all.maxOfOrNull { it.date.toEpochMilli() }
            val keyed = all.map { DriveFormat.OrderKey(it.date, it.ref.id) to it }
            val ranks = DriveFormat.orderedRanks(keyed.map { it.first })
            val cloud = ArrayList<CloudMessage>()
            val trash = ArrayList<FoundNote>()
            val meta = ArrayList<FoundNote>()
            val devices = ArrayList<StoredObject>()
            var unreadable = 0
            for ((key, obj) in keyed) {
                val caption = obj.meta.caption
                when {
                    TrashLog.isNote(caption) -> trash += FoundNote(0L, obj.date.epochSecond, caption, obj.ref, obj.ref.id, obj.date.toEpochMilli())
                    MetaLog.isNote(caption) -> meta += FoundNote(0L, obj.date.epochSecond, caption, obj.ref, obj.ref.id, obj.date.toEpochMilli())
                    DeviceLog.isNote(caption) -> devices += obj
                    CaptionCodec.isLelvo(caption) -> try {
                        val metaDecoded = CaptionCodec.decode(caption, captionKey)
                        cloud += CloudMessage(
                            messageId = ranks[key] ?: 0L,
                            meta = metaDecoded,
                            fileId = "",
                            uniqueId = "",
                            size = obj.size,
                            provider = obj.ref.provider,
                            objectId = obj.ref.id,
                            objectRef = obj.ref,
                        )
                    } catch (_: Exception) {
                        unreadable++
                    }
                }
            }
            return DriveScanResult(
                cloud = cloud,
                objects = all.size,
                unreadable = unreadable,
                reachedEnd = reachedEnd,
                newestEpochMs = newestEpochMs,
                trash = trash,
                meta = meta,
                devices = devices,
                lastCursor = lastCursor,
            )
        }

        private suspend inline fun <T> retryingRateLimit(
            noinline sleep: suspend (Long) -> Unit,
            block: () -> T,
        ): T {
            var attempt = 0
            while (true) {
                try {
                    return block()
                } catch (e: StorageError.RateLimited) {
                    val waitSec = StorageRetry.delay(e, attempt++, jitter = 0.0) ?: throw e
                    sleep((waitSec * 1_000.0).toLong())
                }
            }
        }
    }
}
