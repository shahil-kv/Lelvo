package app.lelvo.core.storage

import app.lelvo.core.backup.TelegramErrorKind
import app.lelvo.core.onboarding.StorageKind
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.nio.file.Path
import java.time.Instant
import java.util.UUID
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class StorageProviderTest {

    @TempDir
    lateinit var tempDir: Path

    private fun tempFile(bytes: ByteArray): File {
        val file = tempDir.resolve("storage-${UUID.randomUUID()}.bin").toFile()
        file.writeBytes(bytes)
        return file
    }

    private fun outgoing(file: File, size: Long, sha: String? = null): OutgoingObject =
        OutgoingObject(
            name = "0123456789abcdef0123456789abcdef.cg",
            file = file,
            size = size,
            meta = ObjectMeta.Caption("CG1E:AAAA"),
            sha256 = sha,
        )

    @Test
    fun putListReadDeleteRoundTrip() = runBlocking<Unit> {
        val p = FakeStorageProvider()
        val file = tempFile(ByteArray(100) { it.toByte() })
        val sent = outgoing(file, size = 100)
        val stored = p.put(sent) {}
        assertTrue(StorageConfirmation.confirms(stored, sent))
        assertEquals(StorageKind.OwnCloud, stored.ref.provider)
        assertEquals(ObjectMeta.Caption("CG1E:AAAA"), stored.meta)

        val page = p.list(after = null, pageSize = 10)
        assertEquals(listOf(stored.ref), page.objects.map { it.ref })
        assertNull(page.next)
        assertContentEquals(
            byteArrayOf(10, 11, 12, 13),
            p.read(stored.ref, range = 10L until 14L, priority = 32),
        )

        p.delete(listOf(stored.ref))
        // Deleting again is not an error (CONTRACTS.md §1).
        p.delete(listOf(stored.ref))
        assertTrue(p.exists(listOf(stored.ref)).isEmpty())
        assertThrows<StorageError.NotFound> {
            p.read(stored.ref, range = 0L until 1L, priority = 32)
        }
    }

    @Test
    fun shortStoreIsNeverConfirmed() = runBlocking<Unit> {
        val p = FakeStorageProvider()
        p.setTruncateNextPut(1)
        val sent = outgoing(tempFile(ByteArray(50) { 7 }), size = 50)
        val stored = p.put(sent) {}
        assertEquals(49L, stored.size)
        assertFalse(StorageConfirmation.confirms(stored, sent))
    }

    @Test
    fun checksumMustMatchWhenBothKnowIt() {
        val ref = ObjectRef(provider = StorageKind.OwnCloud, id = "1")
        val sent = OutgoingObject(
            name = "x.cg",
            file = File("/dev/null"),
            size = 4,
            meta = ObjectMeta.Caption("CG1E:"),
            sha256 = "ABCD",
        )
        fun stored(sha: String?): StoredObject = StoredObject(
            ref = ref,
            size = 4,
            sha256 = sha,
            date = Instant.EPOCH,
            meta = ObjectMeta.Caption("CG1E:"),
        )
        assertTrue(StorageConfirmation.confirms(stored("abcd"), sent))
        assertFalse(StorageConfirmation.confirms(stored("abce"), sent))
        // Telegram reports no checksum: size alone decides.
        assertTrue(StorageConfirmation.confirms(stored(null), sent))
    }

    @Test
    fun listPagesThroughEverything() = runBlocking<Unit> {
        val p = FakeStorageProvider()
        for (i in 0 until 5) {
            p.put(outgoing(tempFile(byteArrayOf(i.toByte())), size = 1)) {}
        }
        val seen = mutableListOf<String>()
        var cursor: ListCursor? = null
        do {
            val page = p.list(after = cursor, pageSize = 2)
            seen += page.objects.map { it.ref.id }
            cursor = page.next
        } while (cursor != null)
        assertEquals(listOf("1", "2", "3", "4", "5"), seen)
    }

    @Test
    fun retryableErrors() {
        assertTrue(StorageError.RateLimited(retryAfterSeconds = 30).isRetryable)
        assertTrue(StorageError.NetworkUnavailable.isRetryable)
        assertTrue(StorageError.TransientServerError.isRetryable)
        assertFalse(StorageError.QuotaExceeded.isRetryable)
        assertFalse(StorageError.IntegrityMismatch.isRetryable)
        assertFalse(StorageError.AuthRevoked.isRetryable)
    }

    @Test
    fun telegramKindsMapToCanonicalErrors() {
        assertEquals(
            StorageError.RateLimited(retryAfterSeconds = 42),
            StorageError.fromTelegram(TelegramErrorKind.FloodWait(seconds = 42)),
        )
        assertEquals(
            StorageError.RateLimited(retryAfterSeconds = 1),
            StorageError.fromTelegram(TelegramErrorKind.FloodWait(seconds = 0)),
        )
        assertEquals(
            StorageError.TransientServerError,
            StorageError.fromTelegram(TelegramErrorKind.Transient),
        )
        assertEquals(
            StorageError.AuthExpired,
            StorageError.fromTelegram(TelegramErrorKind.Auth),
        )
        assertEquals(StorageError.Refused, StorageError.fromTelegram(TelegramErrorKind.Permanent))
        assertFalse(StorageError.Refused.isRetryable)
        assertEquals(app.lelvo.core.backup.RunStopCause.SessionEnded, StorageError.AuthExpired.runStopCause)
        assertEquals(app.lelvo.core.backup.RunStopCause.SessionEnded, StorageError.AuthRevoked.runStopCause)
        assertEquals(app.lelvo.core.backup.RunStopCause.StorageFull, StorageError.QuotaExceeded.runStopCause)
        // After a library switch: the switch stops the run, not a library problem.
        assertNull(StorageError.NoLibrary.runStopCause)
        assertEquals(app.lelvo.core.backup.RunStopCause.ChannelUnavailable, StorageError.LibraryUnavailable.runStopCause)
        assertEquals(TelegramErrorKind.Transient, StorageError.IntegrityMismatch.telegramKind)
    }

    @Test
    fun errorsReachTheCaller() = runBlocking<Unit> {
        val p = FakeStorageProvider()
        p.setFailNext(StorageError.RateLimited(retryAfterSeconds = 12))
        val thrown = assertThrows<StorageError.RateLimited> { p.title() }
        assertEquals(StorageError.RateLimited(retryAfterSeconds = 12), thrown)
        assertEquals("Lelvo Library", p.title())
    }

    @Test
    fun refsRoundTripAsJSON() {
        val ref = ObjectRef(provider = StorageKind.Telegram, id = "4096")
        val json = ref.toJson()
        assertTrue(json.contains("\"telegram\""), "Expected wire provider name in $json")
        assertEquals(ref, ObjectRef.fromJson(json))
    }

    @Test
    fun onlyTheExactLibraryNameConfirmsDeletion() {
        val title = "Family Photos"
        assertTrue(LibraryDeletionCheck.nameMatches("Family Photos", title))
        // A keyboard's trailing space is fine; anything else isn't (same cases as iOS LibraryDeletionTests).
        assertTrue(LibraryDeletionCheck.nameMatches(" Family Photos ", title))
        assertFalse(LibraryDeletionCheck.nameMatches("family photos", title))
        assertFalse(LibraryDeletionCheck.nameMatches("Family Photo", title))
        assertFalse(LibraryDeletionCheck.nameMatches("Family  Photos", title))
        assertFalse(LibraryDeletionCheck.nameMatches("", title))
        assertFalse(LibraryDeletionCheck.nameMatches("", "  "))
        assertTrue(LibraryDeletionCheck.nameMatches("Lelvo 📷", "Lelvo 📷"))
    }

    @Test
    fun removingALibraryEmptiesItAndCanRunTwice() = runBlocking<Unit> {
        val p = FakeStorageProvider()
        p.put(outgoing(tempFile(byteArrayOf(1, 2, 3)), 3)) {}
        p.removeLibrary()
        assertTrue(p.removed)
        assertTrue(p.list(null, 10).objects.isEmpty())
        p.removeLibrary()
    }
}
