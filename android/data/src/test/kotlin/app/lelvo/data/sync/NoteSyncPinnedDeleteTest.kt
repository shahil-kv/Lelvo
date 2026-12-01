package app.lelvo.data.sync

import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.FakeStorageProvider
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.io.TempDir
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class NoteSyncPinnedDeleteTest {

    private fun trashedItem(id: String, ref: ObjectRef): LibraryItem = LibraryItem(
        id = id,
        localId = null,
        sha256 = "h-$id",
        filename = "$id.jpg",
        kind = ItemKind.Photo,
        createdAt = 1_700_000_000_000L,
        fileSize = 64L,
        status = ItemStatus.Trashed,
        parts = mapOf(
            "o" to listOf(
                RemoteFile(
                    messageId = ref.telegramMessageId ?: 0L,
                    fileId = "f-$id",
                    uniqueId = "u-$id",
                    size = 64L,
                    provider = ref.provider,
                    objectId = ref.id,
                ),
            ),
        ),
        expectedParts = mapOf("o" to 1),
    )

    @Test
    fun librarySwitchBetweenDeleteBatchesSendsNoDeleteToNewLibrary(@TempDir dir: File) = runBlocking<Unit> {
        val oldChatId = -1001L
        val newChatId = -1002L
        var activeChatId = oldChatId

        val oldStorage = FakeStorageProvider(kind = StorageKind.Telegram)
        val newStorage = FakeStorageProvider(kind = StorageKind.Telegram)

        // Seed both channels with the same message ids (1 and 2) so a misrouted delete would hit the new library.
        val f1 = File(dir, "1.cge").apply { writeBytes(ByteArray(64) { 1 }) }
        val f2 = File(dir, "2.cge").apply { writeBytes(ByteArray(64) { 2 }) }
        val oldRef1 = oldStorage.put(OutgoingObject("1.cge", f1, f1.length(), ObjectMeta.Caption("CG1E:1"))).ref
        val oldRef2 = oldStorage.put(OutgoingObject("2.cge", f2, f2.length(), ObjectMeta.Caption("CG1E:2"))).ref
        val newRef1 = newStorage.put(OutgoingObject("1.cge", f1, f1.length(), ObjectMeta.Caption("CG1E:n1"))).ref
        val newRef2 = newStorage.put(OutgoingObject("2.cge", f2, f2.length(), ObjectMeta.Caption("CG1E:n2"))).ref
        assertEquals(oldRef1, newRef1)
        assertEquals(oldRef2, newRef2)

        // Pinned provider mirrors TelegramProvider.chat(): refuses once activeChatId != oldChatId.
        val pinnedOldProvider = object : StorageProvider by oldStorage {
            override suspend fun delete(refs: List<ObjectRef>) {
                if (activeChatId != oldChatId) throw StorageError.NoLibrary
                oldStorage.delete(refs)
            }
        }

        val batch1 = listOf(trashedItem("item-1", oldRef1))
        val batch2 = listOf(trashedItem("item-2", oldRef2))
        var batchesStarted = 0

        val completed = NoteSync.deleteBatchesPinned(
            batches = listOf(batch1, batch2),
            hasRemote = true,
            deleteOne = { batch ->
                batchesStarted++
                pinnedOldProvider.delete(batch.flatMap { it.parts.values.flatten().map { p -> p.ref } })
                // User switches library right after batch 1 completes.
                if (batchesStarted == 1) activeChatId = newChatId
            },
            sleep = {},
        )

        assertFalse(completed, "Delete loop must abort when the library switches between batches")
        // Batch 1 deleted from the old library; batch 2 was aborted before touching anything.
        assertEquals(setOf(oldRef2), oldStorage.exists(listOf(oldRef1, oldRef2)))
        // Zero deletes reached the new library: both objects in the new library remain untouched.
        assertEquals(setOf(newRef1, newRef2), newStorage.exists(listOf(newRef1, newRef2)))
        assertTrue(batchesStarted == 2)
    }
}
