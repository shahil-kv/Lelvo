package app.lelvo.data.storage.drive

import app.lelvo.core.format.CaptionCodec
import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.Kind
import app.lelvo.core.format.Role
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryIndexer
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.FakeStorageProvider
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.ProviderLimits
import app.lelvo.core.storage.StorageError
import app.lelvo.data.LibraryScanner
import app.lelvo.data.backup.BackupEngine
import app.lelvo.data.backup.FreeUpSpaceService
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.time.Instant
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Tests for Round 2 Drive-library bugs (#1, #2, #4, #6, #7, #8) in the data layer.
 */
class DriveLibraryIntegrationTest {

    @TempDir
    lateinit var tempDir: File

    @Test
    fun bug4FreeUpSpaceVerifiesDrivePartsByRefAndRejectsOtherProviderParts() = runBlocking<Unit> {
        val drive = FakeStorageProvider(
            kind = StorageKind.OwnCloud,
            limits = ProviderLimits(2, DriveFormat.PART_LIMIT, DriveFormat.PART_LIMIT, requiresChecksum = true),
        )
        val fOrig = File(tempDir, "o.cg").apply { writeBytes(ByteArray(500) { 1 }) }
        val fThumb = File(tempDir, "t.cg").apply { writeBytes(ByteArray(120) { 2 }) }
        val sOrig = drive.put(OutgoingObject(DriveFormat.newObjectName(), fOrig, 500, ObjectMeta.Caption("CG1E:o")))
        val sThumb = drive.put(OutgoingObject(DriveFormat.newObjectName(), fThumb, 120, ObjectMeta.Caption("CG1E:t")))

        // Drive parts have messageId == 0; Free Up Space must verify by part.ref, not ObjectRef.telegram(0).
        val driveItem = LibraryItem(
            id = "item-1",
            localId = "local-1",
            sha256 = "a".repeat(64),
            filename = "IMG_1.JPG",
            kind = ItemKind.Photo,
            createdAt = 1_700_000_000_000L,
            fileSize = 400L,
            status = ItemStatus.BackedUp,
            encrypted = true,
            parts = mapOf(
                "o" to listOf(RemoteFile(0L, "", "", 500L, StorageKind.OwnCloud, sOrig.ref.id)),
                "t" to listOf(RemoteFile(0L, "", "", 120L, StorageKind.OwnCloud, sThumb.ref.id)),
            ),
            expectedParts = mapOf("o" to 1, "t" to 1),
        )
        assertTrue(FreeUpSpaceService.verifyParts(drive, driveItem))

        // A part belonging to Telegram checked against a Drive provider must return false (keep the photo).
        val wrongProviderItem = driveItem.copy(
            parts = driveItem.parts + ("o" to listOf(RemoteFile(42L, "f", "u", 500L, StorageKind.Telegram, "42"))),
        )
        assertFalse(FreeUpSpaceService.verifyParts(drive, wrongProviderItem))
    }

    @Test
    fun bug7StalePartDeleteRemovesDriveObjectByRef() = runBlocking<Unit> {
        val drive = FakeStorageProvider(
            kind = StorageKind.OwnCloud,
            limits = ProviderLimits(2, DriveFormat.PART_LIMIT, DriveFormat.PART_LIMIT, requiresChecksum = true),
        )
        val f = File(tempDir, "stale.cg").apply { writeBytes(ByteArray(64) { 9 }) }
        val stored = drive.put(OutgoingObject(DriveFormat.newObjectName(), f, 64, ObjectMeta.Caption("CG1E:sp")))
        val stalePart = RemoteFile(0L, "", "", 64L, StorageKind.OwnCloud, stored.ref.id)

        assertEquals(setOf(stored.ref), drive.exists(listOf(stalePart.ref)))
        drive.delete(listOf(stalePart.ref))
        assertTrue(drive.exists(listOf(stalePart.ref)).isEmpty())
    }

    @Test
    fun bug8ScanDriveProviderOrdersByObjectOrderSkipsNotesAndStoresDriveRefs() = runBlocking<Unit> {
        val captionKey = ByteArray(32) { (it + 5).toByte() }
        val drive = FakeStorageProvider(
            kind = StorageKind.OwnCloud,
            limits = ProviderLimits(2, DriveFormat.PART_LIMIT, DriveFormat.PART_LIMIT, requiresChecksum = true),
        )

        val metaO = CaptionMeta("00000000-0000-0000-0000-000000000001", Role.ORIGINAL, Kind.PHOTO, "b".repeat(64), "P.JPG", 100L, e = 1)
        val metaT = metaO.copy(r = Role.THUMBNAIL, s = 20L)
        val capO = CaptionCodec.encode(metaO, captionKey)
        val capT = CaptionCodec.encode(metaT, captionKey)

        val f1 = File(tempDir, "1.cg").apply { writeBytes(ByteArray(153)) }
        val f2 = File(tempDir, "2.cg").apply { writeBytes(ByteArray(73)) }
        val fNote = File(tempDir, "note.cg").apply { writeBytes(ByteArray(40)) }

        drive.setNow(Instant.parse("2026-11-30T10:00:01Z"))
        val storedO = drive.put(OutgoingObject(DriveFormat.newObjectName(), f1, 153, ObjectMeta.Caption(capO)))
        drive.setNow(Instant.parse("2026-11-30T10:00:02Z"))
        val storedT = drive.put(OutgoingObject(DriveFormat.newObjectName(), f2, 73, ObjectMeta.Caption(capT)))
        // Trash note & snapshot captions must be skipped on Drive without throwing or deleting.
        drive.setNow(Instant.parse("2026-11-30T10:00:03Z"))
        val storedNote = drive.put(OutgoingObject(DriveFormat.newObjectName(), fNote, 40, ObjectMeta.Caption("CGT1E:ignored")))

        val scanned = LibraryScanner.scanDriveProvider(drive, captionKey, pageSize = 2)
        assertTrue(scanned.reachedEnd)
        assertEquals(3, scanned.objects)
        assertEquals(0, scanned.unreadable)
        assertEquals(2, scanned.cloud.size)
        // Note must never be deleted by scanDriveProvider.
        assertEquals(setOf(storedNote.ref), drive.exists(listOf(storedNote.ref)))

        val built = LibraryIndexer.build(scanned.cloud).items.single()
        val oPart = built.parts.getValue("o").single()
        val tPart = built.parts.getValue("t").single()
        assertEquals(0L, oPart.messageId)
        assertEquals(StorageKind.OwnCloud, oPart.provider)
        assertEquals(storedO.ref.id, oPart.objectId)
        assertEquals(storedT.ref.id, tPart.objectId)
    }

    @Test
    fun bug2DriveLocationHasNullChatIdAndDailyCapHasPlain24HourMessage() {
        val loc = LibraryLocation.Drive("folder-1", DriveFormat.newLibraryId())
        assertNull(loc.telegramChatId)
        assertEquals(StorageKind.OwnCloud, loc.kind)

        val msg = BackupEngine.failureReason(StorageError.RateLimited(86_400), doesNotFit = false)
        assertEquals("Google Drive has reached its upload limit for today. Backup continues in 24 hours.", msg)
        assertFalse(msg.contains("86400"))
    }
}
