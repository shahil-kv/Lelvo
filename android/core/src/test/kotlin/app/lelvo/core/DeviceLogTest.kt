package app.lelvo.core

import app.lelvo.core.crypto.E2EKeys
import app.lelvo.core.format.DeviceLog
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ObjectRef
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class DeviceLogTest {
    @Test
    fun captionRoundTripsEncryptedAndRejectsWrongKey() {
        val keyA = E2EKeys.random().captionKey
        val keyB = E2EKeys.random().captionKey
        val payload = DeviceLog.Payload(
            op = DeviceLog.Op.SEEN.wire,
            id = "dev-abc123",
            name = "Pixel 9",
            os = DeviceLog.Platform.ANDROID.wire,
            app = "1.5.8",
            ts = 1_767_168_000L,
        )

        val encrypted = DeviceLog.caption(payload, keyA)
        assertTrue(DeviceLog.isNote(encrypted))
        assertTrue(encrypted.startsWith(DeviceLog.ENCRYPTED_PREFIX))
        assertTrue(encrypted.length < 320)
        assertFalse(encrypted.contains("Pixel"))
        assertEquals(payload, DeviceLog.parseCaption(encrypted, keyA))
        assertNull(DeviceLog.parseCaption(encrypted, keyB))
        assertNull(DeviceLog.parseCaption(encrypted, null))
    }

    @Test
    fun reduceTracksActiveDevicesAndHonorsRevoke() {
        val t1 = 1_700_000_000L
        val t2 = 1_700_010_000L
        val t3 = 1_700_020_000L
        val entries = listOf(
            DeviceLog.Entry(
                DeviceLog.Payload(op = "seen", id = "ios-1", name = "iPhone 17", os = "ios", app = "1.5.8", ts = t2),
                ObjectRef(StorageKind.OwnCloud, "f1"),
                t2,
            ),
            DeviceLog.Entry(
                DeviceLog.Payload(op = "seen", id = "and-1", name = "Pixel 9", os = "android", app = "1.5.8", ts = t1),
                ObjectRef(StorageKind.OwnCloud, "f2"),
                t1,
            ),
            DeviceLog.Entry(
                DeviceLog.Payload(op = "seen", id = "mac-1", name = "MacBook Pro", os = "macos", app = "1.5.8", ts = t1),
                ObjectRef(StorageKind.OwnCloud, "f3"),
                t1,
            ),
            DeviceLog.Entry(
                DeviceLog.Payload(op = "revoke", id = "mac-1", ts = t3),
                ObjectRef(StorageKind.OwnCloud, "f4"),
                t3,
            ),
        )

        val snap = DeviceLog.reduce(entries, currentDeviceId = "and-1", localUnlockedEpochSec = t1)
        assertFalse(snap.currentDeviceRevoked)
        assertEquals(listOf("and-1", "ios-1"), snap.devices.map { it.id })

        val macSnap = DeviceLog.reduce(entries, currentDeviceId = "mac-1", localUnlockedEpochSec = t2)
        assertTrue(macSnap.currentDeviceRevoked)

        val macReUnlocked = DeviceLog.reduce(entries, currentDeviceId = "mac-1", localUnlockedEpochSec = t3 + 60)
        assertFalse(macReUnlocked.currentDeviceRevoked)
    }

    @Test
    fun heartbeatIntervalsRespectTelegramAndCloudProviders() {
        val now = 1_767_168_000L
        assertTrue(DeviceLog.shouldPublishHeartbeat(null, now, StorageKind.Telegram))
        assertFalse(DeviceLog.shouldPublishHeartbeat(now - 3L * 86_400L, now, StorageKind.Telegram))
        assertTrue(DeviceLog.shouldPublishHeartbeat(now - 7L * 86_400L, now, StorageKind.Telegram))
        assertFalse(DeviceLog.shouldPublishHeartbeat(now - 12L * 3_600L, now, StorageKind.OwnCloud))
        assertTrue(DeviceLog.shouldPublishHeartbeat(now - 24L * 3_600L, now, StorageKind.OwnCloud))
    }
}
