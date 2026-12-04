package app.lelvo.data

import app.lelvo.core.format.CaptionCodec
import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.Kind
import app.lelvo.core.format.Role
import app.lelvo.core.index.LibraryIndexer
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.FakeStorageProvider
import app.lelvo.core.storage.ListCursor
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.io.TempDir
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class LibraryScannerTest {
    private val captionKey = ByteArray(32) { (it + 1).toByte() }

    private fun makeMeta(id: String, createdSec: Long, filename: String = "$id.jpg"): CaptionMeta = CaptionMeta(
        id = id,
        r = Role.ORIGINAL,
        k = Kind.PHOTO,
        h = "a".repeat(64),
        n = filename,
        s = 128L,
        m = "image/jpeg",
        t = createdSec,
        e = 1,
    )

    private suspend fun putPhoto(
        provider: FakeStorageProvider,
        dir: File,
        id: String,
        createdSec: Long,
    ): String {
        val file = File(dir, "$id-${System.nanoTime()}.cge").apply { writeBytes(ByteArray(128) { 7 }) }
        val caption = CaptionCodec.encode(makeMeta(id, createdSec), captionKey)
        val stored = provider.put(OutgoingObject(name = file.name, file = file, size = file.length(), meta = ObjectMeta.Caption(caption)))
        return stored.ref.id
    }

    @Test fun threePageListingOrdersAndDedupesAndStoresProviderRef(@TempDir dir: File) = runBlocking<Unit> {
        val provider = FakeStorageProvider(kind = StorageKind.OwnCloud)
        val id1 = "00000000-0000-0000-0000-000000000001"
        val id2 = "00000000-0000-0000-0000-000000000002"
        val id3 = "00000000-0000-0000-0000-000000000003"
        val id4 = "00000000-0000-0000-0000-000000000004"
        // 5 stored objects across 3 pages (pageSize = 2): 4 distinct items + 1 duplicate of id1.
        val firstObjId = putPhoto(provider, dir, id1, 1_700_000_100L)
        putPhoto(provider, dir, id2, 1_700_000_400L)
        putPhoto(provider, dir, id3, 1_700_000_200L)
        val dupObjId = putPhoto(provider, dir, id1, 1_700_000_100L) // duplicate, higher id -> orphan
        putPhoto(provider, dir, id4, 1_700_000_300L)

        val progressCounts = mutableListOf<Int>()
        val scan = LibraryScanner.scanProvider(
            provider = provider,
            captionKey = captionKey,
            pageSize = 2,
            progress = { progressCounts += it },
        )

        assertTrue(scan.reachedEnd)
        assertEquals(5, scan.messages)
        assertEquals(listOf(2, 4, 5), progressCounts)

        val built = LibraryIndexer.build(scan.cloud)
        assertEquals(listOf(id2, id4, id3, id1), built.items.map { it.id })
        assertEquals(listOf(dupObjId.toLong()), built.orphanMessageIds)

        val item1Part = built.items.first { it.id == id1 }.parts.getValue("o").single()
        assertEquals(StorageKind.OwnCloud, item1Part.provider)
        assertEquals(firstObjId, item1Part.objectId)
        assertEquals(firstObjId.toLong(), item1Part.messageId)
    }

    @Test fun cursorResumeContinuesFromGivenCursor(@TempDir dir: File) = runBlocking<Unit> {
        val provider = FakeStorageProvider(kind = StorageKind.Telegram)
        val p1 = "00000000-0000-0000-0000-000000000011"
        val p2 = "00000000-0000-0000-0000-000000000012"
        val p3 = "00000000-0000-0000-0000-000000000013"
        val p4 = "00000000-0000-0000-0000-000000000014"
        val id1 = putPhoto(provider, dir, p1, 100L)
        val id2 = putPhoto(provider, dir, p2, 200L)
        val id3 = putPhoto(provider, dir, p3, 300L)
        val id4 = putPhoto(provider, dir, p4, 400L)

        // Resume after object id2: should read only p3 and p4.
        val resumed = LibraryScanner.scanProvider(
            provider = provider,
            captionKey = captionKey,
            startAfter = ListCursor(id2),
            pageSize = 1,
        )

        assertTrue(resumed.reachedEnd)
        assertEquals(2, resumed.messages)
        assertEquals(listOf(p3, p4), resumed.cloud.map { it.meta.id })
        assertEquals(listOf(id3, id4), resumed.cloud.map { it.objectId })
        assertTrue(resumed.cloud.all { it.provider == StorageKind.Telegram })
        // Sanity check id1 was skipped.
        assertTrue(resumed.cloud.none { it.objectId == id1 })
    }

    @Test fun emptyLibraryReachesEndWithZeroItems() = runBlocking<Unit> {
        val provider = FakeStorageProvider(kind = StorageKind.Telegram)

        val scan = LibraryScanner.scanProvider(provider = provider, captionKey = captionKey, pageSize = 2)

        assertTrue(scan.reachedEnd)
        assertEquals(0, scan.messages)
        assertTrue(scan.cloud.isEmpty())
    }

    @Test fun scanProviderDoesNotCallReadHeader(@TempDir dir: File) = runBlocking<Unit> {
        val base = FakeStorageProvider(kind = StorageKind.Telegram)
        putPhoto(base, dir, "p1", 100L)
        val throwingHeaderProvider = object : StorageProvider by base {
            override suspend fun readHeader() = throw StorageError.IntegrityMismatch
        }

        val scan = LibraryScanner.scanProvider(provider = throwingHeaderProvider, captionKey = captionKey)

        assertTrue(scan.reachedEnd)
        assertEquals(1, scan.messages)
    }

    @Test fun libraryUnavailablePropagates(): Unit = runBlocking {
        val provider = FakeStorageProvider(kind = StorageKind.Telegram)
        provider.setFailNext(StorageError.LibraryUnavailable)

        assertFailsWith<StorageError.LibraryUnavailable> {
            LibraryScanner.scanProvider(provider = provider, captionKey = captionKey)
        }
    }

    @Test fun rateLimitedWaitsExactRetryAfterSeconds(@TempDir dir: File) = runBlocking<Unit> {
        val provider = FakeStorageProvider(kind = StorageKind.Telegram)
        putPhoto(provider, dir, "p1", 100L)
        provider.setFailNext(StorageError.RateLimited(retryAfterSeconds = 17))

        val sleeps = mutableListOf<Long>()
        val scan = LibraryScanner.scanProvider(
            provider = provider,
            captionKey = captionKey,
            sleep = { sleeps += it },
        )

        assertEquals(listOf(17_000L), sleeps)
        assertEquals(1, scan.messages)
        assertTrue(scan.reachedEnd)
    }
}
