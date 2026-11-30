package app.lelvo.core.storage

import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.CloudMessage
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.Kind
import app.lelvo.core.format.Role
import app.lelvo.core.format.TrashLog
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryIndexer
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.support.StorageWords
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class LibraryLocationAndWordsTest {

    @Test fun libraryLocationRoundTripsAndNeverDecodesUnknownAsTelegram() {
        val tg = LibraryLocation.Telegram(-1001234567890L)
        assertEquals(StorageKind.Telegram, tg.kind)
        assertEquals("-1001234567890", tg.key)
        assertEquals(-1001234567890L, tg.telegramChatId)
        assertNull(tg.driveFolderId)
        assertEquals(tg, LibraryLocation.fromJson(tg.toJson()))

        val libId = DriveFormat.newLibraryId()
        val drv = LibraryLocation.Drive(folderId = "folder-abc", libraryId = libId)
        assertEquals(StorageKind.OwnCloud, drv.kind)
        assertEquals("drive:$libId", drv.key)
        assertNull(drv.telegramChatId)
        assertEquals("folder-abc", drv.driveFolderId)
        assertEquals(drv, LibraryLocation.fromJson(drv.toJson()))
        assertTrue(drv.isSameLibrary(LibraryLocation.Drive(folderId = "folder-moved", libraryId = libId)))

        // Bug #1: unknown kind never decodes as Telegram.
        assertFailsWith<IllegalArgumentException> {
            LibraryLocation.fromJson("""{"kind":"dropbox","folderId":"x"}""")
        }
        // Invalid libraryId is rejected.
        assertFailsWith<IllegalArgumentException> {
            LibraryLocation.fromJson("""{"kind":"drive","folderId":"f","libraryId":"NOT-HEX"}""")
        }
    }

    @Test fun storageWordsCoversAllKindsAndNull() {
        val tg = StorageWords(StorageKind.Telegram)
        assertEquals("Telegram", tg.name)
        assertEquals("your Telegram library", tg.yourLibrary)
        assertEquals("Your Telegram library", tg.YourLibrary)
        assertEquals("the Telegram library", tg.theLibrary)

        val drv = StorageWords(StorageKind.OwnCloud)
        assertEquals("Google Drive", drv.name)
        assertEquals("your Google Drive library", drv.yourLibrary)
        assertEquals("Your Google Drive library", drv.YourLibrary)
        assertEquals("the Google Drive library", drv.theLibrary)

        val none = StorageWords(null)
        assertEquals("your storage", none.name)
        assertEquals("your library", none.yourLibrary)
        assertEquals("Your library", none.YourLibrary)
        assertEquals("the library", none.theLibrary)
    }

    @Test fun allRefsAndAllObjectsGoneHandleDriveItemsWithZeroMessageId() {
        val driveRef = ObjectRef(StorageKind.OwnCloud, "drv-file-1")
        val thumbRef = ObjectRef(StorageKind.OwnCloud, "drv-thumb-1")
        val item = LibraryItem(
            id = "item-drive-1",
            localId = null,
            sha256 = "a".repeat(64),
            filename = "IMG_0001.JPG",
            kind = ItemKind.Photo,
            createdAt = 1_700_000_000_000L,
            fileSize = 1000L,
            status = ItemStatus.Trashed,
            encrypted = true,
            parts = mapOf(
                "o" to listOf(RemoteFile(messageId = 0L, fileId = "", uniqueId = "", size = 1053L, provider = StorageKind.OwnCloud, objectId = "drv-file-1")),
                "t" to listOf(RemoteFile(messageId = 0L, fileId = "", uniqueId = "", size = 200L, provider = StorageKind.OwnCloud, objectId = "drv-thumb-1")),
            ),
            expectedParts = mapOf("o" to 1, "t" to 1),
        )

        // Bug #6: allRefs returns real Drive refs, never ObjectRef.telegram(0).
        assertEquals(listOf(driveRef, thumbRef), item.allRefs)
        assertFalse(TrashLog.allObjectsGone(item, setOf(driveRef)))
        assertFalse(TrashLog.allObjectsGone(item, setOf(thumbRef)))
        assertTrue(TrashLog.allObjectsGone(item, emptySet()))
        assertTrue(TrashLog.allObjectsGone(item, setOf(ObjectRef.telegram(0L))))

        // An item with no known refs never counts as gone.
        val empty = item.copy(parts = emptyMap())
        assertFalse(TrashLog.allObjectsGone(empty, emptySet()))
    }

    @Test fun libraryIndexerStoresDriveObjectRefWithZeroMessageId() {
        val metaO = CaptionMeta(
            id = "item-1",
            r = Role.ORIGINAL,
            k = Kind.PHOTO,
            h = "a".repeat(64),
            n = "IMG_1.JPG",
            s = 500L,
            e = 1,
        )
        val metaT = metaO.copy(r = Role.THUMBNAIL, s = 50L)
        val refO = ObjectRef(StorageKind.OwnCloud, "drv-orig")
        val refT = ObjectRef(StorageKind.OwnCloud, "drv-thumb")

        // Bug #8: rank is messageId for ordering only; RemoteFile stores messageId=0 + provider=OwnCloud + objectId.
        val res = LibraryIndexer.build(
            listOf(
                CloudMessage(messageId = 2L, meta = metaO, fileId = "", uniqueId = "", size = 553L, provider = StorageKind.OwnCloud, objectId = "drv-orig-dup", objectRef = ObjectRef(StorageKind.OwnCloud, "drv-orig-dup")),
                CloudMessage(messageId = 1L, meta = metaO, fileId = "", uniqueId = "", size = 553L, provider = StorageKind.OwnCloud, objectId = "drv-orig", objectRef = refO),
                CloudMessage(messageId = 3L, meta = metaT, fileId = "", uniqueId = "", size = 103L, provider = StorageKind.OwnCloud, objectId = "drv-thumb", objectRef = refT),
            ),
        )
        assertEquals(1, res.items.size)
        val built = res.items.single()
        val origPart = built.parts.getValue("o").single()
        assertEquals(0L, origPart.messageId)
        assertEquals(StorageKind.OwnCloud, origPart.provider)
        assertEquals("drv-orig", origPart.objectId)
        assertEquals(refO, origPart.ref)
    }

    @Test fun onboardingCopyDriveSetupHasExpectedStrings() {
        val setup = OnboardingCopy.release.driveSetup
        assertEquals("Back up to Google Drive", setup.title)
        assertTrue(setup.body.contains("Lelvo"))
        assertEquals(3, setup.points.size)
        assertEquals("Continue with Google", setup.button)
        assertEquals("Not affiliated with or endorsed by Google.", setup.footnote)
    }
}
