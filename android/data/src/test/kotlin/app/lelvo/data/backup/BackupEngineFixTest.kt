package app.lelvo.data.backup

import app.lelvo.core.backup.RunStopClassifier
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.FakeStorageProvider
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageError
import app.lelvo.data.storage.TelegramUploadPacer
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.io.TempDir
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class BackupEngineFixTest {

    @Test
    fun rateLimitedFromFastVersionSetsPausedUntilAndNextPutWaits(@TempDir dir: File) = runBlocking<Unit> {
        var nowMs = 1_000_000L
        var persistedUntil = 0L
        val floodGate = FloodPauseGate(
            initialUntil = 0L,
            onPersist = { persistedUntil = it },
            nowMs = { nowMs },
            sleep = { ms -> nowMs += ms },
        )
        val pacer = TelegramUploadPacer(
            beforeSend = { floodGate.waitIfPaused() },
            spacingMs = 0L,
            nowMs = { nowMs },
            sleep = { ms -> nowMs += ms },
        )
        val provider = FakeStorageProvider(kind = StorageKind.Telegram)

        // 1. A fast-version upload hits FLOOD_WAIT 300 -> provider.put throws StorageError.RateLimited(300).
        provider.setFailNext(StorageError.RateLimited(retryAfterSeconds = 300))
        val fastFile = File(dir, "fast.cge").apply { writeBytes(ByteArray(32) { 1 }) }
        val fastObj = OutgoingObject(name = fastFile.name, file = fastFile, size = fastFile.length(), meta = ObjectMeta.Caption("CG1E:fast"))
        try {
            pacer.withSlot { provider.put(fastObj) }
        } catch (e: Exception) {
            val waitSeconds = BackupEngine.floodWaitSeconds(e)
            assertEquals(300, waitSeconds, "StorageError.RateLimited(300) must classify as a 300 s flood wait")
            floodGate.holdFor(waitSeconds!!)
        }

        val expectedUntil = 1_000_000L + 300_000L
        assertEquals(expectedUntil, floodGate.untilMs())
        assertEquals(expectedUntil, persistedUntil)

        // 2. The next put must wait out the full 300 s pause before sending.
        val nextFile = File(dir, "next.cge").apply { writeBytes(ByteArray(32) { 2 }) }
        val nextObj = OutgoingObject(name = nextFile.name, file = nextFile, size = nextFile.length(), meta = ObjectMeta.Caption("CG1E:next"))
        var putStartedAt = 0L
        pacer.withSlot {
            putStartedAt = nowMs
            provider.put(nextObj)
        }
        assertTrue(putStartedAt >= expectedUntil, "Next put started at $putStartedAt before pausedUntil $expectedUntil")
    }

    @Test
    fun storageErrorFailureReasonUsesUserMessage() {
        assertEquals(
            StorageError.QuotaExceeded.userMessage,
            BackupEngine.failureReason(StorageError.QuotaExceeded, doesNotFit = false),
        )
        assertEquals(
            StorageError.Refused.userMessage,
            BackupEngine.failureReason(StorageError.Refused, doesNotFit = false),
        )
        assertEquals(
            RunStopClassifier.FILE_DOES_NOT_FIT,
            BackupEngine.failureReason(StorageError.TransientServerError, doesNotFit = true),
        )
    }
}
