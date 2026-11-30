package app.lelvo.core.backup

import app.lelvo.core.crypto.FileCrypto
import org.junit.jupiter.api.io.TempDir
import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class KeptPartTest {
    private val saltA = ByteArray(16) { (it + 1).toByte() }
    private val saltB = ByteArray(16) { (it + 17).toByte() }
    private val nonce = ByteArray(12) { (it + 33).toByte() }
    private val sha = "a".repeat(64)
    private val plainHash = "b".repeat(64)

    @Test fun saveLoadAndRemoveRoundTrips(@TempDir dir: File) {
        val staging = File(dir, "staging")
        val src = File(dir, "part0.tmp").apply { writeBytes(ByteArray(128) { it.toByte() }) }
        val key = KeptPart.Key("item-1/unsafe", "o", 0)
        val after = FileCrypto.ResumePoint(128L, FileCrypto.DEFAULT_CHUNK_SIZE, saltA, nonce, plainHash)
        val record = KeptPart(
            size = 128L,
            sha256 = sha,
            base = 0L,
            partCount = 2,
            plaintextHash = plainHash,
            encrypted = true,
            fileSalt = saltA,
            after = after,
        )

        val dst = KeptPart.save(src, key, staging, record)
        assertTrue(dst.isFile)
        assertFalse(src.exists())

        val loaded = assertNotNull(KeptPart.load(key, staging))
        assertEquals(record, loaded)
        assertContentEquals(saltA, loaded.fileSalt)
        assertEquals(after, loaded.after)

        KeptPart.remove(key, staging)
        assertNull(KeptPart.load(key, staging))
        assertFalse(dst.exists())
    }

    @Test fun loadReturnsNullWhenPartFileTruncatedOrMissing(@TempDir dir: File) {
        val staging = File(dir, "staging")
        val src = File(dir, "part0.tmp").apply { writeBytes(ByteArray(64) { 1 }) }
        val key = KeptPart.Key("item-2", "o", 0)
        val record = KeptPart(64L, sha, 0L, 1, plainHash, true, saltA, null)
        val dst = KeptPart.save(src, key, staging, record)

        dst.writeBytes(ByteArray(32) { 1 })
        assertNull(KeptPart.load(key, staging))
    }

    @Test fun pruneDeletesExpiredAndKeepsFresh(@TempDir dir: File) {
        val staging = File(dir, "staging")
        val oldKey = KeptPart.Key("old", "o", 0)
        val newKey = KeptPart.Key("new", "o", 0)
        val oldFile = File(dir, "old.tmp").apply { writeBytes(ByteArray(16)) }
        val newFile = File(dir, "new.tmp").apply { writeBytes(ByteArray(16)) }
        KeptPart.save(oldFile, oldKey, staging, KeptPart(16L, sha, 0L, 1, plainHash, true, saltA, null))
        KeptPart.save(newFile, newKey, staging, KeptPart(16L, sha, 0L, 1, plainHash, true, saltA, null))

        val now = System.currentTimeMillis()
        val expired = now - KeptPart.MAX_AGE_MS - 60_000L
        KeptPart.partFile(oldKey, staging).setLastModified(expired)
        KeptPart.recordFile(oldKey, staging).setLastModified(expired)

        KeptPart.prune(staging, nowMs = now)
        assertNull(KeptPart.load(oldKey, staging))
        assertNotNull(KeptPart.load(newKey, staging))
    }

    @Test fun matchesChecksSaltOffsetHashAndContinuingPoint() {
        val part0 = KeptPart(100L, sha, 0L, 2, plainHash, true, saltA, null)
        assertTrue(part0.matches(100L, 0L, 2, plainHash, true, continuing = null))
        assertFalse(part0.matches(100L, 0L, 2, plainHash, true, continuing = FileCrypto.ResumePoint(0L, 4096, saltA, null, plainHash)))
        assertFalse(part0.matches(101L, 0L, 2, plainHash, true, continuing = null))
        assertFalse(part0.matches(100L, 0L, 2, "c".repeat(64), true, continuing = null))

        val part1 = KeptPart(100L, sha, 100L, 2, plainHash, true, saltA, null)
        val goodContinue = FileCrypto.ResumePoint(100L, 4096, saltA, nonce, plainHash)
        val wrongSalt = FileCrypto.ResumePoint(100L, 4096, saltB, nonce, plainHash)
        val wrongOffset = FileCrypto.ResumePoint(200L, 4096, saltA, nonce, plainHash)

        assertTrue(part1.matches(100L, 100L, 2, plainHash, true, continuing = goodContinue))
        assertFalse(part1.matches(100L, 100L, 2, plainHash, true, continuing = null))
        assertFalse(part1.matches(100L, 100L, 2, plainHash, true, continuing = wrongSalt))
        assertFalse(part1.matches(100L, 100L, 2, plainHash, true, continuing = wrongOffset))
    }
}
