package app.lelvo.data.storage

import app.lelvo.core.backup.RunStopCause
import app.lelvo.core.backup.RunStopClassifier
import app.lelvo.core.backup.TelegramErrorClassifier
import app.lelvo.core.backup.UploadPacing
import app.lelvo.core.backup.UploadSlots
import app.lelvo.core.format.HeaderResult
import app.lelvo.core.format.LibraryNames
import app.lelvo.core.format.PartLayout
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.AccountSummary
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.core.storage.LibraryHeaderRecord
import app.lelvo.core.storage.ListCursor
import app.lelvo.core.storage.ObjectInfo
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectPage
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.ProviderLimits
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.storage.StoredObject
import app.lelvo.data.LibraryService
import app.lelvo.data.backup.BackupEngine
import app.lelvo.telegram.TdClient
import app.lelvo.telegram.TdFiles
import app.lelvo.telegram.TdUploads
import app.lelvo.telegram.TelegramException
import app.lelvo.telegram.UploadStalledException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.drinkless.tdlib.TdApi
import java.io.File
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.coroutineContext

/**
 * Telegram behind the storage contract (docs/phase2/phase-2-storage-abstraction.md, task 2.5).
 * Mirrors `Shared/Services/Telegram/TelegramProvider.swift`.
 *
 * A thin wrapper: every call goes to the same `TdClient` / `TdFiles` / `TdUploads` / `LibraryService`
 * code the app already runs (stall watchdog, "load before delete"). `put` enforces Telegram's pacing
 * itself (two at once, 1.5 s apart, held during a FLOOD_WAIT), because the engine's slots only cover
 * its own lanes. An object is one document message; its ref id is the message id.
 */
class TelegramProvider(
    private val td: TdClient,
    private val files: TdFiles,
    private val uploads: TdUploads,
    private val library: LibraryService,
    /** The channel this provider acts on, fixed for its life: message ids only mean something in their own channel. */
    val chatId: Long,
    private val pacer: TelegramUploadPacer,
) : StorageProvider {

    override val kind: StorageKind = StorageKind.Telegram

    @Volatile private var cachedUploadLimit: Long = PartLayout.STANDARD_LIMIT

    /** Two uploads at most (AGENTS.md 3). Parts follow the account's per-file limit (CLOUD_FORMAT §5). */
    override val limits: ProviderLimits
        get() = ProviderLimits(
            parallelUploads = BackupEngine.MAX_CONCURRENT_UPLOADS,
            maxObjectSize = cachedUploadLimit,
            partSize = cachedUploadLimit,
        )

    /** Queries the live Telegram account upload limit (standard 2 GB vs Premium 4 GB) and caches it for [limits]. */
    suspend fun uploadLimit(): Long = uploads.uploadLimit().also { cachedUploadLimit = it }

    /** Persistent TDLib remote file ids by message id, so ranged reads don't fetch the message every time. */
    private val remoteIds = ConcurrentHashMap<Long, String>()

    // MARK: - Library

    override suspend fun readHeader(): LibraryHeaderRecord? = withContext(Dispatchers.IO) {
        val chat = chat()
        mapped {
            when (val result = library.readHeader(chat)) {
                is HeaderResult.Found -> LibraryHeaderRecord(listOf(result.header.line))
                HeaderResult.Missing -> null
                is HeaderResult.Newer, HeaderResult.Damaged -> throw StorageError.IntegrityMismatch
            }
        }
    }

    override suspend fun title(): String = withContext(Dispatchers.IO) {
        val chat = chat()
        mapped {
            files.ensureChat(chat)
            val info = runCatching { td.send(TdApi.GetChat(chat)) }
                .onFailure { if (it is CancellationException) throw it }
                .getOrNull()
            info?.title?.let(LibraryNames::plain)?.takeIf { it.isNotBlank() } ?: "Lelvo Library"
        }
    }

    // MARK: - Objects

    override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject = withContext(Dispatchers.IO) {
        val chat = chat()
        val message = pacer.withSlot {
            mapped {
                uploads.sendDocument(chat, obj.file, obj.meta.caption) { sent, _ ->
                    progress(sent)
                }
            }
        }
        val stored = stored(message)
        if (stored == null) {
            // Telegram confirmed something that isn't a document: never count it, and don't leave it in the channel.
            runCatching { uploads.deleteMessages(chat, listOf(message.id)) }
                .onFailure { if (it is CancellationException) throw it }
            throw StorageError.IntegrityMismatch
        }
        val doc = (message.content as? TdApi.MessageDocument)?.document?.document
        if (doc != null) {
            if (doc.remote.id.isNotEmpty()) remoteIds[message.id] = doc.remote.id
            // TDLib keeps the local file path as this file's copy; callers delete temp files after put.
            uploads.forgetLocalCopy(doc.id)
        }
        stored
    }

    override suspend fun list(after: ListCursor?, pageSize: Int): ObjectPage = withContext(Dispatchers.IO) {
        val chat = chat()
        val from = after?.value?.toLongOrNull() ?: 0L
        val page = mapped {
            if (after == null) files.ensureChat(chat)
            files.documents(chat, fromMessageId = from, limit = pageSize.coerceIn(1, 100))
        }
        val objects = page.messages.mapNotNull { m ->
            val doc = (m.content as? TdApi.MessageDocument)?.document?.document
            if (doc != null && doc.remote.id.isNotEmpty()) remoteIds[m.id] = doc.remote.id
            stored(m)
        }
        // TDLib answers 0 once there is nothing older; an empty page before 0 is NOT the end (ScanPaging).
        val next = if (page.nextFromMessageId == 0L) {
            null
        } else {
            ListCursor(page.nextFromMessageId.toString())
        }
        ObjectPage(objects = objects, next = next)
    }

    override suspend fun read(ref: ObjectRef, range: LongRange, priority: Int): ByteArray = withContext(Dispatchers.IO) {
        if (range.isEmpty()) return@withContext ByteArray(0)
        val remoteId = remoteId(ref)
        val count = (range.last - range.first) + 1L
        mapped { files.read(remoteId, offset = range.first, count = count) }
    }

    override suspend fun download(ref: ObjectRef, to: File, progress: (Long) -> Unit) = withContext(Dispatchers.IO) {
        val remoteId = remoteId(ref)
        val cached = mapped { files.download(remoteId) }
        try {
            mapped {
                to.parentFile?.mkdirs()
                cached.copyTo(to, overwrite = true)
                progress(to.length())
            }
        } finally {
            // Free TDLib's cached copy once copied out to [to] (notes/snapshots), as before.
            runCatching { files.deleteLocalCopy(remoteId) }
                .onFailure { if (it is CancellationException) throw it }
        }
    }

    override suspend fun exists(refs: List<ObjectRef>): Set<ObjectRef> = withContext(Dispatchers.IO) {
        val chat = chat()
        val ids = refs.mapNotNull { it.telegramMessageId }
        if (ids.isEmpty()) return@withContext emptySet()
        val there = mapped { files.existingMessages(chat, ids) }
        there.map(ObjectRef::telegram).toSet()
    }

    override suspend fun describe(ref: ObjectRef): ObjectInfo? = withContext(Dispatchers.IO) {
        val chat = chat()
        val id = messageId(ref)
        val message = mapped {
            files.ensureChat(chat)
            try {
                td.send(TdApi.GetMessage(chat, id))
            } catch (e: TelegramException) {
                // 404/400 means "message gone"; any other failure throws so a passing error never reads as deleted.
                if (e.code == 404 || e.code == 400) return@mapped null
                throw e
            }
        } ?: return@withContext null
        val file = (message.content as? TdApi.MessageDocument)?.document?.document ?: return@withContext null
        // Still uploading from some device: not stored yet.
        if (!file.remote.isUploadingCompleted && file.remote.id.isEmpty()) return@withContext null
        if (file.remote.id.isNotEmpty()) remoteIds[id] = file.remote.id
        ObjectInfo(size = file.size, sha256 = null)
    }

    override suspend fun delete(refs: List<ObjectRef>) = withContext(Dispatchers.IO) {
        val chat = chat()
        val ids = refs.mapNotNull { it.telegramMessageId }
        if (ids.isEmpty()) return@withContext
        mapped { uploads.deleteMessages(chat, ids) }
        for (id in ids) remoteIds.remove(id)
    }

    // MARK: - Account

    override suspend fun account(): AccountSummary = withContext(Dispatchers.IO) {
        val me = runCatching { td.send(TdApi.GetMe()) }
            .onFailure { if (it is CancellationException) throw it }
            .getOrNull()
        val name = listOfNotNull(me?.firstName, me?.lastName)
            .filter { it.isNotBlank() }
            .joinToString(" ")
        AccountSummary(displayName = name, freeBytes = null)
    }

    override suspend fun serverTime(timeoutMs: Long): Instant? = withContext(Dispatchers.IO) {
        // Never the device clock: Recently Deleted's 30 days must not end early because a phone's date is wrong.
        td.telegramTimeMs(timeoutMs)?.let(Instant::ofEpochMilli)
    }

    override suspend fun signOut() {
        td.logOut()
    }

    /** Deletes this library's channel for everyone; only [chatId], the channel this provider is pinned to (AGENTS.md 3). */
    override suspend fun removeLibrary() = withContext(Dispatchers.IO) {
        val chat = chat()
        val deleted = mapped { td.deleteChannel(chat) }
        if (!deleted) throw app.lelvo.core.storage.LibraryNotOwnedException()
    }

    // MARK: - Helpers

    /**
     * The pinned channel, while it is still this device's library. After a switch, a caller that captured this
     * provider must not go on deleting by message id: those ids could be real photos in the new channel.
     */
    private fun chat(): Long {
        // Not `NotFound`: that means "this object is gone", and no library must never read as a deleted photo.
        if (library.chatId != chatId) throw StorageError.NoLibrary
        return chatId
    }

    private fun messageId(ref: ObjectRef): Long =
        ref.telegramMessageId ?: throw StorageError.NotFound

    private suspend fun remoteId(ref: ObjectRef): String {
        val id = messageId(ref)
        remoteIds[id]?.let { return it }
        val chat = chat()
        val message = mapped {
            files.ensureChat(chat)
            try {
                td.send(TdApi.GetMessage(chat, id))
            } catch (e: TelegramException) {
                if (e.code == 404 || e.code == 400) throw StorageError.NotFound
                throw e
            }
        }
        val remoteId = (message.content as? TdApi.MessageDocument)?.document?.document?.remote?.id
            ?.takeIf { it.isNotEmpty() }
            ?: throw StorageError.NotFound
        remoteIds[id] = remoteId
        return remoteId
    }

    private suspend inline fun <T> mapped(block: () -> T): T = try {
        block()
    } catch (e: CancellationException) {
        // Never wrap coroutine cancellation in StorageError: callers and structured concurrency rely on CancellationException.
        throw e
    } catch (t: Throwable) {
        // Disk full is a local OS error, not a remote storage error: pass through so BackupEngine.runStopCause stops the run.
        if (isDiskFull(t)) throw t
        throw storageError(t)
    }

    companion object {
        /** Whether [error] (or a cause within 4 levels) is a local disk-full error (`ENOSPC`). */
        fun isDiskFull(error: Throwable): Boolean {
            var cur: Throwable? = error
            var depth = 0
            while (cur != null && depth < 4) {
                val errno = runCatching { (cur as? android.system.ErrnoException)?.errno }.getOrNull()
                if (RunStopClassifier.isDiskFull(errno, cur.message)) return true
                cur = cur.cause
                depth++
            }
            return false
        }
        /**
         * Canonical error for anything the Telegram layer throws. Unknown errors count as passing ones:
         * when in doubt, retry and keep data rather than call a photo gone.
         */
        fun storageError(error: Throwable): StorageError = when (error) {
            is StorageError -> error
            is CancellationException -> StorageError.Cancelled
            is UploadStalledException -> StorageError.TransientServerError
            is TelegramException -> {
                // The run-stopping ones first, so the engine still stops the whole run on them.
                when (RunStopClassifier.cause(error.code, error.message)) {
                    RunStopCause.SessionEnded -> StorageError.AuthRevoked
                    RunStopCause.ChannelUnavailable -> StorageError.LibraryUnavailable
                    else -> StorageError.fromTelegram(TelegramErrorClassifier.classify(error.code, error.message))
                }
            }
            else -> StorageError.TransientServerError
        }

        private fun stored(message: TdApi.Message): StoredObject? {
            val doc = message.content as? TdApi.MessageDocument ?: return null
            val file = doc.document.document
            return StoredObject(
                ref = ObjectRef.telegram(message.id),
                size = file.size,
                sha256 = null,
                date = Instant.ofEpochSecond(message.date.toLong()),
                meta = ObjectMeta.Caption(doc.caption.text),
                readHandle = file.remote.id.takeIf { it.isNotEmpty() },
                contentId = file.remote.uniqueId.takeIf { it.isNotEmpty() },
                previewHandle = doc.document.thumbnail?.file?.remote?.id?.takeIf { it.isNotEmpty() },
            )
        }
    }
}

/**
 * Marks a coroutine that already holds an upload slot from [pacer], so nested `provider.put` calls
 * reuse the lane/note slot instead of acquiring a second one (no deadlock, still strictly <= 2 in flight).
 */
private class PacerSlotHeld(val pacer: TelegramUploadPacer) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<PacerSlotHeld>
}

/**
 * Single shared upload slot counter and pacing clock for Telegram: both [BackupEngine]'s upload lanes,
 * [BackupEngine.withNoteSlot], and every [TelegramProvider.put] call acquire from this ONE [UploadSlots]
 * instance (max 2 concurrent uploads, starts [spacingMs] apart, held during FLOOD_WAIT; AGENTS.md 3).
 */
class TelegramUploadPacer(
    private val beforeSend: (suspend () -> Unit)? = null,
    private val maxConcurrent: Int = BackupEngine.MAX_CONCURRENT_UPLOADS,
    spacingMs: Long = BackupEngine.UPLOAD_SPACING_MS,
    private val isFreshSession: () -> Boolean = { false },
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    private val sleep: suspend (Long) -> Unit = { delay(it) },
) {
    private val gate = Any()
    private val slots = UploadSlots(maxConcurrent)
    private val pacing = UploadPacing(baseSpacingMs = spacingMs)
    private var nextStartMs = 0L

    /** Widens spacing and temporarily drops to 1 lane after Telegram returns FLOOD_WAIT (#153). */
    fun recordFloodWait() {
        synchronized(gate) { pacing.recordFloodWait() }
    }

    /** Runs a backup lane item inside one of the shared upload slots. */
    suspend fun <T> withLaneSlot(block: suspend () -> T): T {
        if (coroutineContext[PacerSlotHeld]?.pacer === this) return block()
        while (!synchronized(gate) { slots.acquireForLane(pacing.maxConcurrent(isFreshSession(), maxConcurrent)) }) sleep(POLL_MS)
        return try {
            withContext(PacerSlotHeld(this)) { block() }
        } finally {
            synchronized(gate) { slots.release() }
        }
    }

    /**
     * Runs a note send (Recently Deleted, favorites/albums) in one of the shared upload slots,
     * with priority over the next lane item.
     */
    suspend fun <T> withNoteSlot(block: suspend () -> T): T {
        if (coroutineContext[PacerSlotHeld]?.pacer === this) return block()
        try {
            while (!synchronized(gate) { slots.acquireForNote() }) sleep(POLL_MS)
        } catch (e: CancellationException) {
            synchronized(gate) { slots.stopWaitingForNote() }
            throw e
        }
        return try {
            withContext(PacerSlotHeld(this)) { block() }
        } finally {
            synchronized(gate) { slots.release() }
        }
    }

    /** Enforces the shared slot limit, adaptive start spacing, and FLOOD_WAIT hold around a single upload send. */
    suspend fun <T> withSlot(block: suspend () -> T): T {
        if (coroutineContext[PacerSlotHeld]?.pacer === this) {
            paceStart()
            beforeSend?.invoke()
            return block().also { synchronized(gate) { pacing.recordSendSuccess(isFreshSession()) } }
        }
        while (!synchronized(gate) { slots.acquireForLane(pacing.maxConcurrent(isFreshSession(), maxConcurrent)) }) sleep(POLL_MS)
        return try {
            withContext(PacerSlotHeld(this)) {
                paceStart()
                beforeSend?.invoke()
                block().also { synchronized(gate) { pacing.recordSendSuccess(isFreshSession()) } }
            }
        } finally {
            synchronized(gate) { slots.release() }
        }
    }

    private suspend fun paceStart() {
        val waitMs = synchronized(gate) {
            val now = nowMs()
            val start = maxOf(now, nextStartMs)
            nextStartMs = start + pacing.spacingMs(isFreshSession())
            start - now
        }
        if (waitMs > 0L) sleep(waitMs)
    }

    private companion object {
        const val POLL_MS = 200L
    }
}

/**
 * Supplies the active [StorageProvider] for the currently configured library ([LibraryLocation]), pinning each
 * provider to its location and creating a fresh one if the user switches libraries.
 */
class ActiveStorage(
    private val td: TdClient,
    private val files: TdFiles,
    private val uploads: TdUploads,
    private val library: LibraryService,
    val pacer: TelegramUploadPacer,
    private val drive: DriveBridge? = null,
    private val s3Provider: () -> StorageProvider? = { null },
    private val webdavProvider: () -> StorageProvider? = { null },
    private val hadItems: () -> Boolean = { true },
) {
    private val lock = Any()
    private var cachedLocation: LibraryLocation? = null
    private var cachedProvider: StorageProvider? = null

    fun current(): StorageProvider? = currentPinnedLocation()?.second

    /**
     * Returns the active library's [LibraryLocation] and its pinned [StorageProvider] as one snapshot,
     * or `null` when no library is configured.
     */
    fun currentPinnedLocation(): Pair<LibraryLocation, StorageProvider>? {
        synchronized(lock) {
            val loc = library.location ?: return null
            val existing = cachedProvider
            if (existing != null && cachedLocation == loc) return loc to existing
            val created = makeProvider(loc) ?: return null
            cachedLocation = loc
            cachedProvider = created
            return loc to created
        }
    }

    /** Telegram-only convenience snapshot for Telegram-only callers (note sync, snapshots). */
    fun currentPinned(): Pair<Long, StorageProvider>? {
        val (loc, prov) = currentPinnedLocation() ?: return null
        val chatId = loc.telegramChatId ?: return null
        return chatId to prov
    }

    /**
     * Supplies the [StorageProvider] pinned to [forLocation], or `null` if the active library has
     * switched away (mirrors Swift `AppEnvironment.storage(for:)`).
     */
    fun provider(forLocation: LibraryLocation): StorageProvider? {
        synchronized(lock) {
            if (library.location != forLocation) return null
            val existing = cachedProvider
            if (existing != null && cachedLocation == forLocation) return existing
            val created = makeProvider(forLocation) ?: return null
            cachedLocation = forLocation
            cachedProvider = created
            return created
        }
    }

    /** Telegram-only convenience lookup for jobs that took a `chatId`. */
    fun provider(forChatId: Long): StorageProvider? = provider(LibraryLocation.Telegram(forChatId))

    private fun makeProvider(loc: LibraryLocation): StorageProvider? = when (loc) {
        is LibraryLocation.Telegram -> TelegramProvider(
            td = td,
            files = files,
            uploads = uploads,
            library = library,
            chatId = loc.chatId,
            pacer = pacer,
        )
        is LibraryLocation.Drive -> drive?.takeIf { it.isAvailable }?.provider(loc.folderId, hadItems)
        is LibraryLocation.S3 -> s3Provider()
        is LibraryLocation.WebDAV -> webdavProvider()
    }

    fun requireCurrent(): StorageProvider = current() ?: throw StorageError.NoLibrary
}
