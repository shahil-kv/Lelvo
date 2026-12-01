package app.lelvo.core.format

import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.onboarding.StorageKind
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class DriveNotesOrderTest {
    private fun item(id: String, status: ItemStatus) = LibraryItem(
        id = id,
        localId = null,
        sha256 = "abc",
        filename = "IMG_1.HEIC",
        kind = ItemKind.Photo,
        createdAt = 1_700_000_000_000L,
        fileSize = 10L,
        status = status,
    )

    @Test
    fun driveTrashNotesOrderByCreatedTimeThenFileId() {
        val t1Sec = 1_700_000_000L
        val t2Sec = 1_700_000_001L
        val del = TrashLog.Note(0L, t1Sec, TrashLog.Op.DELETE, listOf("a"), objectId = "file-a", dateMs = t1Sec * 1000L)
        val recSameSec = TrashLog.Note(0L, t1Sec, TrashLog.Op.RECOVER, listOf("a"), objectId = "file-b", dateMs = t1Sec * 1000L)
        val delLater = TrashLog.Note(0L, t2Sec, TrashLog.Op.DELETE, listOf("a"), objectId = "file-0", dateMs = t2Sec * 1000L)

        assertTrue(recSameSec.isNewerThan(del))
        assertTrue(delLater.isNewerThan(recSameSec))
        assertEquals("file-0", TrashLog.latest(listOf(delLater, del, recSameSec))["a"]?.storageKey)
        assertEquals(ObjectRef(StorageKind.OwnCloud, "file-a"), del.ref)

        assertEquals(
            setOf("file-a", "file-b"),
            TrashLog.notesToRemove(listOf(del, recSameSec), setOf("a")).map { it.storageKey }.toSet(),
        )

        val trashed = item("a", ItemStatus.Trashed)
        val toConfirm = TrashLog.notesToConfirmNotes(listOf(trashed), listOf(del, recSameSec, delLater), emptySet())
        assertEquals(listOf(ObjectRef(StorageKind.OwnCloud, "file-0")), toConfirm.map { it.ref })
        assertTrue(TrashLog.uncoveredByKey(listOf(trashed), listOf(delLater), setOf("file-0"), emptySet()).isEmpty())
        assertEquals(listOf("a"), TrashLog.uncoveredByKey(listOf(trashed), listOf(delLater), emptySet(), emptySet()).map { it.id })
    }

    @Test
    fun driveMetaNotesOrderByCreatedTimeThenFileId() {
        val t1Sec = 1_700_000_000L
        val t2Sec = 1_700_000_001L
        val fav = MetaLog.Note(0L, t1Sec, MetaLog.Op.FAVORITE, listOf("a", "b"), objectId = "file-a", dateMs = t1Sec * 1000L)
        val unfavSameSec = MetaLog.Note(0L, t1Sec, MetaLog.Op.UNFAVORITE, listOf("a"), objectId = "file-b", dateMs = t1Sec * 1000L)
        val refavLater = MetaLog.Note(0L, t2Sec, MetaLog.Op.FAVORITE, listOf("a"), objectId = "file-0", dateMs = t2Sec * 1000L)

        assertTrue(unfavSameSec.isNewerThan(fav))
        assertTrue(refavLater.isNewerThan(unfavSameSec))
        assertEquals(ObjectRef(StorageKind.OwnCloud, "file-a"), fav.ref)

        val latest = MetaLog.latest(listOf(refavLater, fav, unfavSameSec))
        assertEquals(true, latest["a"]?.get(MetaLog.Key.Favorite)?.value)
        assertEquals(true, latest["b"]?.get(MetaLog.Key.Favorite)?.value)
        assertEquals(
            listOf("file-b"),
            MetaLog.notesToRemove(listOf(fav, unfavSameSec, refavLater), known = null, nowEpochSeconds = t2Sec).map { it.storageKey },
        )
    }
}
