package app.lelvo.data.media

import app.lelvo.core.crypto.CgfeRandomReader
import app.lelvo.core.crypto.DecryptedChunkCache
import app.lelvo.core.crypto.FileCrypto
import app.lelvo.core.format.ByteRange
import app.lelvo.core.format.PartLayout
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.StorageProvider
import app.lelvo.data.LibraryService
import app.lelvo.data.storage.ActiveStorage
import app.lelvo.telegram.AuthStep
import app.lelvo.telegram.TdClient
import app.lelvo.telegram.TdFiles
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.drinkless.tdlib.TdApi
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.ConcurrentHashMap

/** What the user reads when a cloud file can't be shown (iOS `MediaReader.ReadError`). */
class MediaException(message: String) : Exception(message) {
    companion object {
        val missing = MediaException("This file is no longer in your library.")
        val locked = MediaException("Unlock the library with your passphrase to view encrypted items.")
        val offline = MediaException("Couldn't reach your storage. Check your connection and try again.")
    }
}

/**
 * Random-access reads of cloud resources (iOS `MediaReader`): plaintext ranges → CGFE chunks → split parts
 * (docs/CLOUD_FORMAT.md §5, §6.2) → [StorageProvider.read] for plain ranged reads, and TDLib streaming for video
 * playback. Only the chunks a read needs are fetched and decrypted.
 */
class MediaReader(
    private val files: TdFiles,
    private val library: LibraryService,
    private val td: TdClient,
    private val storage: ActiveStorage,
) {
    /** Message id → a remote id that works this session (the stored one, or a fresh one from the message). */
    private val remoteIds = ConcurrentHashMap<Long, String>()
    /** item/role → CGFE header. */
    private val headers = ConcurrentHashMap<String, ByteArray>()
    private val headerGen = ConcurrentHashMap<String, java.util.concurrent.atomic.AtomicInteger>()
    private val chunks = DecryptedChunkCache()

    fun parts(item: LibraryItem, role: String): List<RemoteFile> = item.parts[role].orEmpty()

    /** Size of the stored stream (ciphertext), summed over parts. */
    fun streamSize(item: LibraryItem, role: String): Long = parts(item, role).sumOf { it.size }

    /** Cold start: waits for Telegram only when the active library is on Telegram (bug #5). */
    suspend fun waitUntilReady() {
        if (!library.usesTelegram) return
        if (td.auth.value == AuthStep.Ready) return
        withTimeoutOrNull(30_000) { td.auth.first { it == AuthStep.Ready } } ?: throw MediaException.offline
    }

    /**
     * The stored remote id usually works. A file reference can expire, though, and then the message has the current
     * one (iOS looks every file up through its message; this saves that round trip when it isn't needed).
     */
    private suspend fun remoteId(part: RemoteFile): String {
        remoteIds[part.messageId]?.let { return it }
        val id = if (part.fileId.isNotEmpty() && runCatching { files.file(part.fileId) }.isSuccess) part.fileId else {
            val chatId = library.chatId ?: throw MediaException.missing
            files.ensureChat(chatId)
            val message = runCatching { td.send(TdApi.GetMessage(chatId, part.messageId)) }.getOrNull() ?: throw MediaException.missing
            (message.content as? TdApi.MessageDocument)?.document?.document?.remote?.id ?: throw MediaException.missing
        }
        remoteIds[part.messageId] = id
        return id
    }

    /**
     * Raw stored bytes for [range], across split parts. [streaming] reads through the continuous download the video
     * player keeps running ahead (iOS `streamRead`, on TDLib directly); plain ranged reads go through
     * [StorageProvider.read]. A fast version (`sp`) has its index first, so it never needs small reads elsewhere.
     */
    suspend fun readStream(item: LibraryItem, role: String, range: ByteRange, streaming: Boolean = false): ByteArray {
        val ps = parts(item, role)
        if (ps.isEmpty()) throw MediaException.missing
        // Streaming on Drive (and any non-Telegram provider) uses plain ranged reads via StorageProvider (bug #5).
        if (!streaming || ps.any { it.provider != StorageKind.Telegram }) {
            return readRange(storage.requireCurrent(), ps, range, DEFAULT_READ_PRIORITY)
        }
        val partSize = if (ps.size > 1) ps[0].size else maxOf(ps[0].size, 1)
        val layout = PartLayout(partSize, ps.sumOf { it.size })
        val segments = layout.segments(range)
        if (segments.size == 1) {
            val s = segments[0]
            return files.streamRead(remoteId(ps[s.part]), s.offset, s.length, smallReads = role != "sp")
        }
        val out = java.io.ByteArrayOutputStream(range.length.toInt())
        for (s in segments) out.write(files.streamRead(remoteId(ps[s.part]), s.offset, s.length, smallReads = role != "sp"))
        return out.toByteArray()
    }

    private suspend fun reader(item: LibraryItem, role: String, streaming: Boolean = false): CgfeRandomReader {
        val master = library.keys?.master ?: throw MediaException.locked
        val key = "${item.id}/$role"
        val gen = headerGen.computeIfAbsent(key) { java.util.concurrent.atomic.AtomicInteger(0) }.get()
        val header = headers[key] ?: readStream(item, role, ByteRange(0, FileCrypto.HEADER_LENGTH.toLong()), streaming = streaming).also {
            if (headerGen[key]?.get() == gen) headers[key] = it
        }
        return CgfeRandomReader(header, streamSize(item, role), master)
    }

    /** Plaintext size of a resource. */
    suspend fun plaintextSize(item: LibraryItem, role: String): Long =
        if (item.encrypted) reader(item, role).layout.plaintextSize else streamSize(item, role)

    /** Plaintext bytes for [range], decrypting only the chunks needed. [streaming]: for the video player. */
    suspend fun read(item: LibraryItem, role: String, range: ByteRange, streaming: Boolean = false): ByteArray {
        if (!item.encrypted) return readStream(item, role, range, streaming)
        val r = reader(item, role, streaming = streaming)
        return r.read(range, chunks, "${item.id}/$role") { cipher -> readStream(item, role, cipher, streaming) }
    }

    /** Writes the whole plaintext resource to [destination] in 8 MiB steps (photos, sharing, saving). */
    suspend fun download(item: LibraryItem, role: String, destination: File, progress: (Float) -> Unit = {}) = withContext(Dispatchers.IO) {
        destination.parentFile?.mkdirs()
        // A Telegram file stored in one message comes down in one TDLib download; Drive uses ranged reads below.
        val ps = parts(item, role)
        val isTelegram = ps.all { it.provider == StorageKind.Telegram }
        // Fast path for single-part encrypted non-Telegram (Drive) files up to 8 MiB: fetch and decrypt in one HTTPS
        // round trip instead of fetching the 25-byte CGFE header first and the body second.
        if (!isTelegram && item.encrypted && ps.size == 1 && ps[0].size in 1L..STEP) {
            val master = library.keys?.master ?: throw MediaException.locked
            val cipher = storage.requireCurrent().read(ps[0].ref, 0L until ps[0].size, DEFAULT_READ_PRIORITY)
            val plain = FileCrypto.decrypt(cipher, master)
            destination.writeBytes(plain)
            progress(1f)
            return@withContext
        }
        try {
            if (isTelegram) {
                ps.singleOrNull()?.takeIf { it.size <= WHOLE_LIMIT }?.let { files.download(remoteId(it), priority = 32) }
            }
            val total = plaintextSize(item, role)
            FileOutputStream(destination).use { out ->
                var offset = 0L
                while (offset < total) {
                    val data = read(item, role, ByteRange(offset, minOf(total, offset + STEP)))
                    if (data.isEmpty()) break
                    out.write(data)
                    offset += data.size
                    progress(offset.toFloat() / maxOf(total, 1))
                }
                if (offset != total) throw MediaException.missing
            }
        } finally {
            // Telegram's copy of the ciphertext isn't needed once the plaintext is cached (or on error/cancellation).
            if (isTelegram) {
                kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) {
                    for (p in parts(item, role)) remoteIds[p.messageId]?.let { files.deleteLocalCopy(it) }
                }
            }
        }
    }

    /**
     * The encrypted thumbnail (role `t`, one small file), downloaded whole and decrypted: one trip per tile.
     * On Drive this is one ranged read of the whole small file via [StorageProvider.read] (bug #5).
     */
    suspend fun thumbnail(item: LibraryItem): ByteArray = withContext(Dispatchers.IO) {
        val master = library.keys?.master ?: throw MediaException.locked
        val part = parts(item, "t").singleOrNull() ?: throw MediaException.missing
        val cipher = if (part.provider == StorageKind.Telegram) {
            val id = remoteId(part)
            val bytes = files.download(id, priority = 8).readBytes()
            files.deleteLocalCopy(id)
            bytes
        } else {
            if (part.size <= 0L) throw MediaException.missing
            storage.requireCurrent().read(part.ref, 0L until part.size, priority = 8)
        }
        FileCrypto.decrypt(cipher, master)
    }

    /**
     * Warms the first [bytes] of a cloud video resource (TDLib local cache on Telegram; CGFE header + chunk cache on
     * Google Drive) so tapping or swiping to it starts immediately (iOS `MediaReader.prefetch`). Safe to cancel.
     */
    suspend fun prefetch(item: LibraryItem, role: String, bytes: Long = 1024L shl 10) = withContext(Dispatchers.IO) {
        val part = parts(item, role).firstOrNull() ?: return@withContext
        runCatching {
            if (part.provider == StorageKind.Telegram) {
                waitUntilReady()
                files.prefetch(remoteId(part), minOf(bytes, part.size), priority = 8)
            } else {
                val total = plaintextSize(item, role)
                if (total > 0L) read(item, role, ByteRange(0L, minOf(total, bytes)))
            }
        }
    }

    suspend fun telegramStorageBytes(): Long = files.storageBytes()
    suspend fun trimTelegramFiles(maxBytes: Long) = files.trim(maxBytes)
    suspend fun clearTelegramFiles() {
        files.clearAll()
        forgetCaches()
    }

    /** A resource was replaced (a remade fast version): its old header and decrypted chunks must not be read against the new bytes. */
    fun forget(itemId: String, role: String) {
        val key = "$itemId/$role"
        headerGen.computeIfAbsent(key) { java.util.concurrent.atomic.AtomicInteger(0) }.incrementAndGet()
        headers.remove(key)
        chunks.remove(key)
    }

    fun forgetCaches() {
        remoteIds.clear()
        headerGen.values.forEach { it.incrementAndGet() }
        headers.clear()
        chunks.removeAll()
    }

    internal companion object {
        const val STEP = 8L shl 20
        const val WHOLE_LIMIT = 64L shl 20
        const val DEFAULT_READ_PRIORITY = 16

        /**
         * Plain ranged read across split [parts] through [StorageProvider.read]. Cancellation propagates as
         * [kotlinx.coroutines.CancellationException] and is never wrapped in [app.lelvo.core.storage.StorageError].
         */
        suspend fun readRange(
            provider: StorageProvider,
            parts: List<RemoteFile>,
            range: ByteRange,
            priority: Int = DEFAULT_READ_PRIORITY,
        ): ByteArray {
            if (parts.isEmpty()) throw MediaException.missing
            if (range.length <= 0L) return ByteArray(0)
            val partSize = if (parts.size > 1) parts[0].size else maxOf(parts[0].size, 1L)
            val layout = PartLayout(partSize, parts.sumOf { it.size })
            val segments = layout.segments(range)
            if (segments.isEmpty()) return ByteArray(0)
            if (segments.size == 1) {
                val s = segments[0]
                return provider.read(parts[s.part].ref, s.offset until (s.offset + s.length), priority)
            }
            val out = java.io.ByteArrayOutputStream(range.length.toInt())
            for (s in segments) {
                out.write(provider.read(parts[s.part].ref, s.offset until (s.offset + s.length), priority))
            }
            return out.toByteArray()
        }
    }
}
