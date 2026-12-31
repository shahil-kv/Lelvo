package app.lelvo.core.index

import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ObjectRef
import org.junit.jupiter.api.Test
import kotlin.system.measureTimeMillis
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Verifies Phase 2 task 2.6: existing v5 Telegram index rows decode in place with `provider = Telegram`
 * and `objectId = messageId.toString()`, non-Telegram rows round-trip `provider` + `objectId`, and
 * decoding a 40,000-item index stays well within budget.
 */
class IndexMigration40kTest {

    @Test
    fun legacyV5TelegramRowDecodesWithDefaultProviderAndObjectId() {
        val v5Extras = """{"e":{"o":1,"t":1},"enc":1,"p":{"o":[{"f":"r1","m":4096,"s":12345,"u":"u1"}],"t":[{"f":"r2","m":4097,"s":512,"u":"u2"}]}}"""
        val decoded = ItemExtras.decode(v5Extras)
        val orig = decoded.parts.getValue("o").single()
        assertEquals(4096L, orig.messageId)
        assertEquals(StorageKind.Telegram, orig.provider)
        assertEquals("4096", orig.objectId)
        assertEquals(ObjectRef(StorageKind.Telegram, "4096"), orig.ref)
        assertEquals(12345L, orig.size)

        // Default Telegram rows stay compact (no redundant pr/oid keys written).
        val item = LibraryItem(
            id = "item-1", localId = null, sha256 = "abcd", filename = "IMG_0001.JPG",
            kind = ItemKind.Photo, createdAt = 1_700_000_000_000L, fileSize = 12345L,
            status = ItemStatus.BackedUp, encrypted = true,
            parts = decoded.parts, expectedParts = decoded.expectedParts,
        )
        val reencoded = ItemExtras.encode(item)
        assertFalse(reencoded.contains("\"pr\""))
        assertFalse(reencoded.contains("\"oid\""))
    }

    @Test
    fun nonTelegramProviderPartRoundTrips() {
        val drivePart = RemoteFile(
            messageId = 0L,
            fileId = "",
            uniqueId = "",
            size = 98_765L,
            provider = StorageKind.OwnCloud,
            objectId = "1a2b3c4d5e-drive-id",
        )
        val item = LibraryItem(
            id = "drive-1", localId = null, sha256 = "deadbeef", filename = "IMG_0002.HEIC",
            kind = ItemKind.Photo, createdAt = 1_700_000_000_000L, fileSize = 98_765L,
            status = ItemStatus.BackedUp, encrypted = true,
            parts = mapOf("o" to listOf(drivePart)), expectedParts = mapOf("o" to 1),
        )
        val encoded = ItemExtras.encode(item)
        assertTrue(encoded.contains("\"pr\":\"drive\""), "Expected provider wire name in $encoded")
        assertTrue(encoded.contains("\"oid\":\"1a2b3c4d5e-drive-id\""), "Expected object id in $encoded")

        val decoded = ItemExtras.decode(encoded).parts.getValue("o").single()
        assertEquals(drivePart, decoded)
        assertEquals(ObjectRef(StorageKind.OwnCloud, "1a2b3c4d5e-drive-id"), decoded.ref)
    }

    @Test
    fun unknownProviderThrowsSoRowIsSkippedNeverMappedToTelegram() {
        val futureExtras = """{"e":{"o":1},"enc":1,"p":{"o":[{"f":"","m":0,"oid":"future-key-1","pr":"futureCloud","s":4096,"u":""},{"f":"r1","m":42,"s":4096,"u":"u1"}]}}"""
        val error = assertFailsWith<UnknownStorageProviderException> {
            ItemExtras.decode(futureExtras)
        }
        assertEquals("futureCloud", error.wireName)
    }

    @Test
    fun fortyThousandLegacyRowsDecodeInPlaceQuickly() {
        val count = 40_000
        val rows = Array(count) { i ->
            val msgId = 10_000L + i
            """{"e":{"o":1,"t":1},"enc":1,"p":{"o":[{"f":"f$i","m":$msgId,"s":2097152,"u":"u$i"}],"t":[{"f":"tf$i","m":${msgId + 100_000},"s":4096,"u":"tu$i"}]}}"""
        }
        var verified = 0
        val elapsedMs = measureTimeMillis {
            for (i in 0 until count) {
                val decoded = ItemExtras.decode(rows[i])
                val orig = decoded.parts.getValue("o")[0]
                if (orig.provider == StorageKind.Telegram && orig.objectId == (10_000L + i).toString()) {
                    verified++
                }
            }
        }
        assertEquals(count, verified)
        println("IndexMigration40kTest: decoded $count legacy v5 rows in $elapsedMs ms")
        assertTrue(elapsedMs < 5_000L, "Decoding 40k rows took $elapsedMs ms")
    }
}
