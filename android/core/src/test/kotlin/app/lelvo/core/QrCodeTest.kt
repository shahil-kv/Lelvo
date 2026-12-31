package app.lelvo.core

import app.lelvo.core.crypto.QrCode
import app.lelvo.core.crypto.RecoveryKey
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class QrCodeTest {
    @Test
    fun encodesRecoveryKeyPayloadAtVersion8HWithValidFindersAndTiming() {
        val key = RecoveryKey.random()
        val payload = key.qrPayload("77e7")
        val qr = QrCode.encode(payload)

        // 83-byte payload fits cleanly in Version 8-H (49x49, capacity 84 bytes, 30% error correction).
        assertEquals(8, qr.version)
        assertEquals(49, qr.size)

        // Top-left, top-right, and bottom-left 7x7 finder outer borders & 3x3 centers are dark.
        fun assertFinder(ox: Int, oy: Int) {
            for (i in 0..6) {
                assertTrue(qr[ox + i, oy])
                assertTrue(qr[ox + i, oy + 6])
                assertTrue(qr[ox, oy + i])
                assertTrue(qr[ox + 6, oy + i])
            }
            for (dy in 2..4) for (dx in 2..4) assertTrue(qr[ox + dx, oy + dy])
            assertFalse(qr[ox + 1, oy + 1])
            assertFalse(qr[ox + 5, oy + 5])
        }
        assertFinder(0, 0)
        assertFinder(qr.size - 7, 0)
        assertFinder(0, qr.size - 7)

        // Timing patterns alternate dark/light starting dark at coordinate 8.
        for (i in 8 until qr.size - 8) {
            assertEquals(i % 2 == 0, qr[i, 6])
            assertEquals(i % 2 == 0, qr[6, i])
        }

        // Always-dark module at (8, size - 8) and quiet zone outside bounds.
        assertTrue(qr[8, qr.size - 8])
        assertFalse(qr[-1, 0])
        assertFalse(qr[qr.size, 0])
    }

    @Test
    fun selectsSmallestVersionForShortAndLongPayloads() {
        assertEquals(1, QrCode.encode("HELLO").version)
        assertEquals(21, QrCode.encode("HELLO").size)
        assertEquals(6, QrCode.encode("a".repeat(58)).version)
        assertEquals(10, QrCode.encode("a".repeat(119)).version)
        assertFailsWith<IllegalArgumentException> { QrCode.encode("a".repeat(140)) }
    }
}
