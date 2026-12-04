package app.lelvo.data.media

import app.lelvo.core.format.ByteRange
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.FakeStorageProvider
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.io.TempDir
import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class MediaReaderTest {

    private suspend fun storeBytes(provider: FakeStorageProvider, dir: File, bytes: ByteArray, name: String): RemoteFile {
        val file = File(dir, name).apply { writeBytes(bytes) }
        val stored = provider.put(
            OutgoingObject(name = name, file = file, size = bytes.size.toLong(), meta = ObjectMeta.Caption("CG1:{}")),
        )
        return RemoteFile(
            messageId = stored.ref.id.toLong(),
            fileId = "",
            uniqueId = "",
            size = stored.size,
            provider = stored.ref.provider,
            objectId = stored.ref.id,
        )
    }

    @Test fun rangeBoundsSingleAndMultiPart(@TempDir dir: File) = runBlocking<Unit> {
        val provider = FakeStorageProvider(kind = StorageKind.OwnCloud)
        val part0Bytes = ByteArray(10) { it.toByte() } // 0..9
        val part1Bytes = ByteArray(6) { (10 + it).toByte() } // 10..15
        val p0 = storeBytes(provider, dir, part0Bytes, "part0.cge")
        val p1 = storeBytes(provider, dir, part1Bytes, "part1.cge")
        val parts = listOf(p0, p1)

        // Exact start of part 0
        assertContentEquals(byteArrayOf(0, 1, 2, 3), MediaReader.readRange(provider, parts, ByteRange(0, 4)))
        // Across part boundary (indices 8..12)
        assertContentEquals(byteArrayOf(8, 9, 10, 11, 12), MediaReader.readRange(provider, parts, ByteRange(8, 13)))
        // Exact end of part 1
        assertContentEquals(byteArrayOf(13, 14, 15), MediaReader.readRange(provider, parts, ByteRange(13, 16)))
        // Empty range
        assertEquals(0, MediaReader.readRange(provider, parts, ByteRange(5, 5)).size)
        // Full combined stream
        assertContentEquals(part0Bytes + part1Bytes, MediaReader.readRange(provider, parts, ByteRange(0, 16)))
    }

    @Test fun cancellationStaysCancellationException(@TempDir dir: File) = runBlocking<Unit> {
        val base = FakeStorageProvider(kind = StorageKind.OwnCloud)
        val part = storeBytes(base, dir, ByteArray(16) { 1 }, "part.cge")
        val started = CompletableDeferred<Unit>()
        val gate = CompletableDeferred<Unit>()
        val suspendingProvider = object : StorageProvider by base {
            override suspend fun read(ref: ObjectRef, range: LongRange, priority: Int): ByteArray {
                started.complete(Unit)
                gate.await()
                return base.read(ref, range, priority)
            }
        }

        var caught: Throwable? = null
        val job = async {
            try {
                MediaReader.readRange(suspendingProvider, listOf(part), ByteRange(0, 8))
            } catch (t: Throwable) {
                caught = t
                throw t
            }
        }
        started.await()
        job.cancelAndJoin()
        assertTrue(caught is CancellationException, "Expected CancellationException, got $caught")
    }

    @Test fun missingObjectThrowsNotFound(): Unit = runBlocking {
        val provider = FakeStorageProvider(kind = StorageKind.OwnCloud)
        val missing = RemoteFile(
            messageId = 999L,
            fileId = "",
            uniqueId = "",
            size = 64L,
            provider = StorageKind.OwnCloud,
            objectId = "999",
        )

        assertFailsWith<StorageError.NotFound> {
            MediaReader.readRange(provider, listOf(missing), ByteRange(0, 16))
        }
    }
}
