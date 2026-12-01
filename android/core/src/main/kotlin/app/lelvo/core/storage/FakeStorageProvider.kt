package app.lelvo.core.storage

import app.lelvo.core.crypto.Hashing
import app.lelvo.core.onboarding.StorageKind
import java.io.File
import java.time.Instant

/** In-memory provider for the storage contract tests, data-layer unit tests, and provider-conformance.json (D-003). */
class FakeStorageProvider(
    override val kind: StorageKind = StorageKind.OwnCloud,
    override val limits: ProviderLimits = ProviderLimits(
        parallelUploads = 2,
        maxObjectSize = 64L shl 20,
        partSize = 8L shl 20,
    ),
) : StorageProvider {

    data class ReceivedPut(
        val name: String,
        val meta: ObjectMeta,
        val data: ByteArray,
    ) {
        override fun equals(other: Any?): Boolean =
            other is ReceivedPut && name == other.name && meta == other.meta && data.contentEquals(other.data)

        override fun hashCode(): Int {
            var result = name.hashCode()
            result = 31 * result + meta.hashCode()
            result = 31 * result + data.contentHashCode()
            return result
        }
    }

    private data class Entry(val data: ByteArray, val stored: StoredObject)

    private val lock = Any()
    private var header: LibraryHeaderRecord? = null
    private val objects = LinkedHashMap<String, Entry>()
    private val order = mutableListOf<String>()
    private var nextId = 1

    /** Every `put` as the provider received it: the "no plaintext leaves" check reads this. */
    private val receivedList = mutableListOf<ReceivedPut>()

    /** Makes the next put store this many bytes fewer, to test the size check. */
    private var truncateNextPut: Long = 0

    /** Thrown by the next call, then cleared. */
    private var failNext: StorageError? = null

    private var now: Instant = Instant.ofEpochSecond(1_790_000_000L)

    suspend fun received(): List<ReceivedPut> = synchronized(lock) { receivedList.toList() }
    suspend fun setTruncateNextPut(bytes: Long) = synchronized(lock) { truncateNextPut = bytes }
    suspend fun setFailNext(error: StorageError?) = synchronized(lock) { failNext = error }
    suspend fun setNow(instant: Instant) = synchronized(lock) { now = instant }

    private fun check() {
        val e = failNext ?: return
        failNext = null
        throw e
    }

    override suspend fun readHeader(): LibraryHeaderRecord? = synchronized(lock) {
        check()
        header
    }

    suspend fun setHeader(header: LibraryHeaderRecord?) = synchronized(lock) {
        this.header = header
    }

    override suspend fun title(): String = synchronized(lock) {
        check()
        "Lelvo Library"
    }

    override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject = synchronized(lock) {
        check()
        val raw = obj.file.readBytes()
        receivedList.add(ReceivedPut(obj.name, obj.meta, raw))
        val data = if (truncateNextPut > 0L) {
            val cut = truncateNextPut.coerceAtMost(raw.size.toLong()).toInt()
            truncateNextPut = 0L
            raw.copyOf(maxOf(0, raw.size - cut))
        } else {
            raw
        }
        progress(data.size.toLong())
        val id = nextId.toString()
        nextId += 1
        val stored = StoredObject(
            ref = ObjectRef(provider = kind, id = id),
            size = data.size.toLong(),
            sha256 = if (limits.requiresChecksum) Hashing.sha256Hex(data) else null,
            date = now,
            meta = obj.meta,
        )
        objects[id] = Entry(data, stored)
        order.add(id)
        stored
    }

    override suspend fun list(after: ListCursor?, pageSize: Int): ObjectPage = synchronized(lock) {
        check()
        val live = order.filter { objects.containsKey(it) }
        val start = after?.let { cursor ->
            val index = live.indexOf(cursor.value)
            if (index >= 0) index + 1 else null
        } ?: 0
        val page = live.drop(start).take(pageSize)
        val next = if (start + page.size < live.size) page.lastOrNull()?.let(::ListCursor) else null
        ObjectPage(objects = page.mapNotNull { objects[it]?.stored }, next = next)
    }

    override suspend fun read(ref: ObjectRef, range: LongRange, priority: Int): ByteArray = synchronized(lock) {
        check()
        val entry = objects[ref.id] ?: throw StorageError.NotFound
        if (range.isEmpty()) return@synchronized ByteArray(0)
        val size = entry.data.size.toLong()
        val lower = range.first.coerceIn(0L, size).toInt()
        val upperExclusive = if (range.last >= size) {
            entry.data.size
        } else {
            (range.last + 1L).coerceIn(lower.toLong(), size).toInt()
        }
        entry.data.copyOfRange(lower, upperExclusive)
    }

    override suspend fun download(ref: ObjectRef, to: File, progress: (Long) -> Unit) = synchronized(lock) {
        check()
        val entry = objects[ref.id] ?: throw StorageError.NotFound
        to.writeBytes(entry.data)
        progress(entry.data.size.toLong())
    }

    override suspend fun exists(refs: List<ObjectRef>): Set<ObjectRef> = synchronized(lock) {
        check()
        refs.filter { it.provider == kind && objects.containsKey(it.id) }.toSet()
    }

    override suspend fun describe(ref: ObjectRef): ObjectInfo? = synchronized(lock) {
        check()
        if (ref.provider != kind) return@synchronized null
        val entry = objects[ref.id] ?: return@synchronized null
        ObjectInfo(size = entry.stored.size, sha256 = entry.stored.sha256)
    }

    override suspend fun delete(refs: List<ObjectRef>) = synchronized(lock) {
        check()
        for (r in refs) objects.remove(r.id)
    }

    override suspend fun account(): AccountSummary = synchronized(lock) {
        check()
        AccountSummary(displayName = "Test", freeBytes = 1L shl 30)
    }

    override suspend fun serverTime(timeoutMs: Long): Instant? = synchronized(lock) {
        check()
        now
    }

    override suspend fun signOut() = synchronized(lock) {
        check()
    }

    @Volatile var removed = false
        private set

    override suspend fun removeLibrary() = synchronized(lock) {
        check()
        objects.clear(); order.clear(); header = null; removed = true
    }
}
