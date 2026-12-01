package app.lelvo.core.index

import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.CloudMessage
import app.lelvo.core.format.Kind
import app.lelvo.core.format.Role
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

// Mirrors LibraryIndexerTests in Packages/LelvoCore/Tests (the build half; the delete half lands with Phase C).
class IndexerTest {
    private val id = "0b7c0e3e-6f1e-4c55-9a33-1f3f0c0a9d10"

    private fun meta(role: Role = Role.ORIGINAL, kind: Kind = Kind.PHOTO, part: List<Long>? = null) = CaptionMeta(
        id = id, r = role, k = kind, h = (if (role == Role.ORIGINAL) "a" else "b").repeat(64),
        n = if (role == Role.PAIRED_VIDEO) "IMG_1.MOV" else "IMG_1.HEIC", s = 1000, t = 1_700_000_000, g = listOf(1.5, 2.5), p = part,
    )

    private fun msg(mid: Long, role: Role = Role.ORIGINAL, kind: Kind = Kind.PHOTO, part: List<Long>? = null, size: Long = 100) =
        CloudMessage(mid, meta(role, kind, part), "f$mid", "u$mid", size)

    private fun CloudMessage.with(change: (CaptionMeta) -> CaptionMeta) = copy(meta = change(meta))

    @Test fun singlePhotoIsComplete() {
        val r = LibraryIndexer.build(listOf(msg(10)))
        val item = r.items.single()
        assertEquals(ItemStatus.BackedUp, item.status)
        assertEquals(listOf(10L), item.parts.getValue("o").map { it.messageId })
        assertEquals(1.5, item.latitude)
        assertEquals(1_700_000_000_000L, item.createdAt)
        assertTrue(r.orphanMessageIds.isEmpty())
    }

    @Test fun duplicatesKeepLowestMessageId() {
        val r = LibraryIndexer.build(listOf(msg(30), msg(10), msg(20)))
        assertEquals(listOf(10L), r.items[0].parts.getValue("o").map { it.messageId })
        assertEquals(listOf(20L, 30L), r.orphanMessageIds)
    }

    @Test fun editedVersionIsRequiredWhenDeclared() {
        val original = msg(1).with { it.copy(ed = 1) }
        val missing = LibraryIndexer.build(listOf(original))
        assertTrue(missing.items[0].hasEdit)
        assertEquals(ItemStatus.Failed, missing.items[0].status)

        val edited = msg(2, Role.EDITED).with { it.copy(n = "FullSizeRender.heic", s = 900) }
        val complete = LibraryIndexer.build(listOf(original, edited)).items[0]
        assertEquals(ItemStatus.BackedUp, complete.status)
        assertEquals("FullSizeRender.heic", complete.editedName)
        assertEquals(900L, complete.editedSize)
        assertEquals(listOf(2L), complete.parts.getValue("e").map { it.messageId })
    }

    @Test fun uneditedItemNeedsNoEditedVersion() {
        val item = LibraryIndexer.build(listOf(msg(1))).items[0]
        assertTrue(!item.hasEdit)
        assertEquals(ItemStatus.BackedUp, item.status)
    }

    @Test fun livePhotoNeedsPairedVideo() {
        assertEquals(ItemStatus.Failed, LibraryIndexer.build(listOf(msg(1, kind = Kind.LIVE))).items[0].status)
        val complete = LibraryIndexer.build(listOf(msg(1, kind = Kind.LIVE), msg(2, Role.PAIRED_VIDEO, Kind.LIVE))).items[0]
        assertEquals(ItemStatus.BackedUp, complete.status)
        assertEquals(ItemKind.LivePhoto, complete.kind)
        assertEquals("IMG_1.MOV", complete.pairedVideoName)
        assertEquals(listOf(1L, 2L), complete.allMessageIds)
    }

    @Test fun splitPartsMustAllBePresent() {
        val ps = 1999L * 1_048_576
        val missing = LibraryIndexer.build(listOf(msg(1, kind = Kind.VIDEO, part = listOf(0, 3, ps)), msg(3, kind = Kind.VIDEO, part = listOf(2, 3, ps))))
        assertEquals(ItemStatus.Failed, missing.items[0].status)
        val all = LibraryIndexer.build(
            listOf(msg(3, kind = Kind.VIDEO, part = listOf(2, 3, ps)), msg(1, kind = Kind.VIDEO, part = listOf(0, 3, ps)), msg(2, kind = Kind.VIDEO, part = listOf(1, 3, ps))),
        )
        assertEquals(ItemStatus.BackedUp, all.items[0].status)
        assertEquals(listOf(1L, 2L, 3L), all.items[0].parts.getValue("o").map { it.messageId })
    }

    @Test fun aGapInThePartsIsIncompleteEvenWhenTheCountLooksRight() {
        // Parts 0 and 2 of a declared 2: the count matches but part 1 is missing.
        val r = LibraryIndexer.build(listOf(msg(1, part = listOf(0, 2, 10)), msg(2, part = listOf(2, 2, 10))))
        assertEquals(ItemStatus.Failed, r.items[0].status)
    }

    @Test fun encryptedItemsRequireThumbnail() {
        val o = msg(1).with { it.copy(e = 1) }
        assertEquals(ItemStatus.Failed, LibraryIndexer.build(listOf(o)).items[0].status)
        val t = msg(2, Role.THUMBNAIL).with { it.copy(e = 1) }
        val item = LibraryIndexer.build(listOf(o, t)).items[0]
        assertEquals(ItemStatus.BackedUp, item.status)
        assertTrue(item.encrypted)
    }

    @Test fun onlyCopiesLeftAreOrphansNotAnItem() {
        val r = LibraryIndexer.build(listOf(msg(5, Role.THUMBNAIL), msg(6, Role.SCREEN_COPY)))
        assertTrue(r.items.isEmpty())
        assertEquals(listOf(5L, 6L), r.orphanMessageIds)
    }

    @Test fun roleDetailsAreKept() {
        val item = LibraryIndexer.build(
            listOf(
                msg(1).with { it.copy(m = "image/heic", tz = 330, l = "asset-1", wh = listOf(4032, 3024), a = listOf("Paris"), fav = 1, hid = 1) },
                msg(2, Role.SMOOTH_PREVIEW).with { it.copy(h = "f".repeat(64)) },
            ),
        ).items[0]
        assertEquals("image/heic", item.mimeType)
        assertEquals(330, item.tzOffsetMinutes)
        assertEquals("asset-1", item.sourceLocalId)
        assertEquals(4032 to 3024, item.width to item.height)
        assertEquals(listOf("Paris"), item.albums)
        assertTrue(item.favorite && item.hidden)
        assertEquals("f".repeat(64), item.roleHashes["sp"])
        assertEquals("a".repeat(64), item.sha256)
    }

    @Test fun newestFirst() {
        val other = "1b7c0e3e-6f1e-4c55-9a33-1f3f0c0a9d10"
        val r = LibraryIndexer.build(listOf(msg(1), CloudMessage(2, meta().copy(id = other, t = 1_800_000_000), "f", "u", 1)))
        assertEquals(listOf(other, id), r.items.map { it.id })
        assertNotEquals(r.items[0].createdAt, r.items[1].createdAt)
    }

    // Recent scans and deletes from another device (mirrors the iOS IndexerTests of the same names).

    @Test fun fastVersionScannedLaterKeepsTheOriginal() {
        val item = LibraryIndexer.build(listOf(msg(10, kind = Kind.VIDEO, size = 1000))).items[0]
        val fast = CaptionMeta(id = id, r = Role.of("sp")!!, k = Kind.VIDEO, h = "f".repeat(64), n = "IMG_1-fast.mp4", s = 100, wh = listOf(1920, 1080))
        val new = CloudMessage(20, fast, "f20", "u20", 100)
        val rebuilt = LibraryIndexer.build(LibraryIndexer.knownMessages(item, setOf(20L)) + new).items[0]
        assertEquals(item.filename, rebuilt.filename)
        assertEquals(item.fileSize, rebuilt.fileSize)
        assertEquals(item.sha256, rebuilt.sha256)
        assertEquals("f".repeat(64), rebuilt.roleHashes["sp"])
        assertEquals(ItemStatus.BackedUp, rebuilt.status)
    }

    @Test fun deletingTheOnlyMessageOfAPhoneLinkedItemAsksForARetry() {
        val item = LibraryIndexer.build(listOf(msg(10))).items[0].copy(localId = "asset-1")
        val missing = (LibraryIndexer.afterDeleting(setOf(10L), item) as LibraryIndexer.DeleteOutcome.Update).item
        assertEquals(ItemStatus.Failed, missing.status)
        assertTrue(missing.parts.isEmpty())
        assertEquals("asset-1", missing.localId)
    }

    @Test fun deletingACloudOnlyOrTrashedItemRemovesIt() {
        val item = LibraryIndexer.build(listOf(msg(10))).items[0]
        assertEquals(LibraryIndexer.DeleteOutcome.Remove, LibraryIndexer.afterDeleting(setOf(10L), item))
        assertEquals(LibraryIndexer.DeleteOutcome.Remove, LibraryIndexer.afterDeleting(setOf(10L), item.copy(status = ItemStatus.Trashed)))
    }

    @Test fun deletingOnePartLeavesTheItemIncomplete() {
        val item = LibraryIndexer.build(listOf(msg(10, part = listOf(0, 2, 100)), msg(11, part = listOf(1, 2, 100)))).items[0].copy(localId = "asset-1")
        assertEquals(ItemStatus.BackedUp, item.status)
        val rebuilt = (LibraryIndexer.afterDeleting(setOf(11L), item) as LibraryIndexer.DeleteOutcome.Update).item
        assertEquals(ItemStatus.Failed, rebuilt.status)
        assertEquals(listOf(10L), rebuilt.parts.getValue("o").map { it.messageId })
        assertEquals("asset-1", rebuilt.localId)
    }

    @Test fun deletingAnOptionalRoleKeepsTheItemBackedUpAndInTheTrash() {
        val item = LibraryIndexer.build(listOf(msg(10), msg(20, Role.of("t")!!))).items[0]
            .copy(status = ItemStatus.Trashed, trashedAt = 1_800_000_000_000)
        val rebuilt = (LibraryIndexer.afterDeleting(setOf(20L), item) as LibraryIndexer.DeleteOutcome.Update).item
        assertTrue(rebuilt.parts["t"].isNullOrEmpty())
        assertEquals(ItemStatus.Trashed, rebuilt.status)
        assertEquals(item.trashedAt, rebuilt.trashedAt)
    }

    @Test fun otherMessagesAndItemsBeingUploadedAreLeftAlone() {
        val item = LibraryIndexer.build(listOf(msg(10))).items[0]
        assertEquals(LibraryIndexer.DeleteOutcome.Unchanged, LibraryIndexer.afterDeleting(setOf(99L), item))
        assertEquals(LibraryIndexer.DeleteOutcome.Unchanged, LibraryIndexer.afterDeleting(setOf(10L), item.copy(status = ItemStatus.Uploading)))
    }

    /** EDGE_CASES F9: files deleted in Drive outside Lelvo, matched by object id (Drive parts have no message id). */
    @Test fun driveFilesDeletedOutsideLelvoUpdateTheirItemsOnly() {
        fun drive(role: Role, fileId: String, item: String) = CloudMessage(
            0, meta(role).copy(id = item), "", "", 100,
            objectRef = app.lelvo.core.storage.ObjectRef(app.lelvo.core.onboarding.StorageKind.OwnCloud, fileId),
        )
        val items = LibraryIndexer.build(listOf(drive(Role.ORIGINAL, "a-o", "a"), drive(Role.of("t")!!, "a-t", "a"),
            drive(Role.ORIGINAL, "b-o", "b"), drive(Role.of("t")!!, "b-t", "b"))).items
        val a = items.first { it.id == "a" }.copy(localId = "asset-a")
        val b = items.first { it.id == "b" }
        assertEquals(LibraryIndexer.DeleteOutcome.Unchanged, LibraryIndexer.afterDeletingObjects(setOf("b-t"), a))
        val bAfter = (LibraryIndexer.afterDeletingObjects(setOf("b-t"), b) as LibraryIndexer.DeleteOutcome.Update).item
        assertTrue(bAfter.parts["t"].isNullOrEmpty())
        assertEquals("b-o", bAfter.parts.getValue("o").first().objectId)
        val aAfter = (LibraryIndexer.afterDeletingObjects(setOf("a-o"), a) as LibraryIndexer.DeleteOutcome.Update).item
        assertEquals(ItemStatus.Failed, aAfter.status)
        assertEquals("asset-a", aAfter.localId)
        assertEquals(LibraryIndexer.DeleteOutcome.Remove, LibraryIndexer.afterDeletingObjects(setOf("b-o"), b))
    }

    @Test fun trashedAtSurvivesTheIndexRow() {
        val item = LibraryIndexer.build(listOf(msg(10))).items[0].copy(status = ItemStatus.Trashed, trashedAt = 1_800_000_000_000)
        assertEquals(item.trashedAt, ItemExtras.apply(item.copy(trashedAt = null), ItemExtras.decode(ItemExtras.encode(item))).trashedAt)
    }
}

class ThumbHashItemTest {
    private val id = "0b7c0e3e-6f1e-4c55-9a33-1f3f0c0a9d10"

    private fun message(th: String?): CloudMessage = CloudMessage(
        10, CaptionMeta(id = id, r = Role.ORIGINAL, k = Kind.PHOTO, h = "a".repeat(64), n = "IMG_1.HEIC", s = 1000, t = 1_700_000_000, th = th),
        "f10", "u10", 100,
    )

    @Test fun theThumbHashInACaptionReachesTheItemAndSurvivesAMerge() {
        val built = LibraryIndexer.build(listOf(message("AAECAwQ="))).items.single()
        assertEquals("AAECAwQ=", built.thumbHash)
        val scanned = LibraryIndexer.build(listOf(message(null))).items.single()
        assertEquals(null, scanned.thumbHash)
        assertEquals("local-hash", scanned.keepingLocalState(built.copy(thumbHash = "local-hash")).thumbHash)
        assertEquals("AAECAwQ=", built.keepingLocalState(built.copy(thumbHash = "local-hash")).thumbHash)
    }

    @Test fun rowsSavedBeforeThumbHashStillReadAndNewRowsKeepOldReadersWorking() {
        val item = LibraryIndexer.build(listOf(message(null))).items.single()
        val without = ItemExtras.encode(item)
        assertTrue(!without.contains("\"th\""), "absent when null: an old build sees the same row")
        assertEquals(null, ItemExtras.decode(without).thumbHash)
        val withHash = ItemExtras.encode(item.copy(thumbHash = "AAECAwQ="))
        assertEquals("AAECAwQ=", ItemExtras.decode(withHash).thumbHash)
        assertEquals("AAECAwQ=", ItemExtras.apply(item, ItemExtras.decode(withHash)).thumbHash)
        // A row from the future with an unknown key still decodes.
        assertEquals("AAECAwQ=", ItemExtras.decode(withHash.removeSuffix("}") + ""","zz":1}""").thumbHash)
    }
}

class ScanPagingTest {
    @Test fun zeroNextIdIsTheOnlyRealEnd() {
        val paging = ScanPaging()
        assertEquals(ScanPaging.Step.Next(500), paging.step(0, 500, pageWasEmpty = false))
        assertEquals(ScanPaging.Step.Finished, paging.step(500, 0, pageWasEmpty = false))
        assertEquals(ScanPaging.Step.Finished, ScanPaging().step(0, 0, pageWasEmpty = true))
    }

    @Test fun anEmptyPageBeforeTheEndKeepsGoing() {
        val paging = ScanPaging()
        assertEquals(ScanPaging.Step.Next(900), paging.step(0, 900, pageWasEmpty = true))
        assertEquals(ScanPaging.Step.Next(800), paging.step(900, 800, pageWasEmpty = false))
        assertEquals(ScanPaging.Step.Finished, paging.step(800, 0, pageWasEmpty = false))
    }

    @Test fun tooManyEmptyPagesOrNoProgressGivesUpNotFinished() {
        val paging = ScanPaging()
        var from = 1000L
        repeat(ScanPaging.MAX_EMPTY_PAGES_IN_A_ROW) {
            val next = from - 1
            assertEquals(ScanPaging.Step.Next(next), paging.step(from, next, pageWasEmpty = true))
            from = next
        }
        assertEquals(ScanPaging.Step.GaveUp, paging.step(from, from - 1, pageWasEmpty = true))
        assertEquals(ScanPaging.Step.GaveUp, ScanPaging().step(700, 700, pageWasEmpty = false))
    }

    @Test fun aPageWithMessagesResetsTheEmptyCount() {
        val paging = ScanPaging()
        paging.step(10, 9, pageWasEmpty = true)
        paging.step(9, 8, pageWasEmpty = true)
        paging.step(8, 7, pageWasEmpty = false)
        assertEquals(ScanPaging.Step.Next(6), paging.step(7, 6, pageWasEmpty = true))
    }
}
