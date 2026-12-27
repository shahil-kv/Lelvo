package app.lelvo.core.backup

import app.lelvo.core.crypto.E2EKeys
import app.lelvo.core.format.CaptionCodec
import app.lelvo.core.format.CloudMessage
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryIndexer
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.LibraryLocation
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MultiCopyPlanTest {
    private val telegram = LibraryLocation.Telegram(chatId = -1001234567890L)
    private val telegramOther = LibraryLocation.Telegram(chatId = -1009999999999L)
    private val drive = LibraryLocation.Drive(
        folderId = "folder-abc",
        libraryId = "0123456789abcdef0123456789abcdef",
    )

    @Test
    fun secondCopyRequiresDifferentProviderKind() {
        assertTrue(MultiCopyPlan.isEligibleSecondCopy(telegram, drive))
        assertTrue(MultiCopyPlan.isEligibleSecondCopy(drive, telegram))
        assertFalse(MultiCopyPlan.isEligibleSecondCopy(telegram, telegram))
        assertFalse(MultiCopyPlan.isEligibleSecondCopy(telegram, telegramOther))
    }

    @Test
    fun fullyProtectedRequiresAllDestinationsAndAllParts() {
        val partial = ItemCopyRecord(
            itemId = "item-1",
            expectedPartCount = 2,
            confirmedParts = mapOf(telegram.key to setOf(0, 1), drive.key to setOf(0)),
        )
        assertFalse(MultiCopyPlan.isFullyProtected(partial, listOf(telegram.key, drive.key)))

        val complete = ItemCopyRecord(
            itemId = "item-2",
            expectedPartCount = 2,
            confirmedParts = mapOf(telegram.key to setOf(0, 1), drive.key to setOf(0, 1)),
        )
        assertTrue(MultiCopyPlan.isFullyProtected(complete, listOf(telegram.key, drive.key)))
    }

    @Test
    fun summarizeCountsProtectedPartialAndPendingPerDestination() {
        val destinations = listOf(
            CopyDestination(telegram, "Telegram Library", CopyRole.PRIMARY),
            CopyDestination(drive, "Google Drive", CopyRole.SECONDARY),
        )
        val items = listOf(
            ItemCopyRecord("a", 1, mapOf(telegram.key to setOf(0), drive.key to setOf(0))),
            ItemCopyRecord("b", 1, mapOf(telegram.key to setOf(0))),
            ItemCopyRecord("c", 2, mapOf(telegram.key to setOf(0))),
        )
        val summary = MultiCopyPlan.summarize(items, destinations)
        assertEquals(3, summary.totalItems)
        assertEquals(1, summary.fullyProtectedCount)
        assertEquals(1, summary.partialCount)
        assertEquals(2, summary.verifiedByDestination[telegram.key])
        assertEquals(1, summary.pendingByDestination[telegram.key])
        assertEquals(1, summary.verifiedByDestination[drive.key])
        assertEquals(2, summary.pendingByDestination[drive.key])
    }

    @Test
    fun auditDetectsRepairableMissingPartsAndUnrecoverableItems() {
        val items = listOf(
            ItemCopyRecord("ok", 2, mapOf(telegram.key to setOf(0, 1), drive.key to setOf(0, 1))),
            ItemCopyRecord("tg-missing", 2, mapOf(telegram.key to setOf(0), drive.key to setOf(0, 1))),
            ItemCopyRecord("drive-missing", 1, mapOf(telegram.key to setOf(0), drive.key to emptySet())),
            ItemCopyRecord("both-missing", 2, mapOf(telegram.key to setOf(0), drive.key to setOf(1))),
        )
        val report = MultiCopyPlan.audit(items, telegram.key, drive.key, nowMs = 1000L)
        assertEquals(4, report.checkedItemCount)
        assertEquals(1, report.healthyItemCount)
        assertFalse(report.isHealthy)
        assertEquals(2, report.repairActions.size)
        assertEquals(
            CopyRepairAction("tg-missing", drive.key, telegram.key, listOf(1)),
            report.repairActions[0],
        )
        assertEquals(
            CopyRepairAction("drive-missing", telegram.key, drive.key, listOf(0)),
            report.repairActions[1],
        )
        assertEquals(listOf("both-missing"), report.unrecoverableItemIds)
    }

    @Test
    fun expirationPausesSecondaryButKeepsPrimaryActive() {
        val primary = CopyDestination(telegram, "Telegram", CopyRole.PRIMARY, CopyDestinationState.ACTIVE)
        val secondary = CopyDestination(drive, "Google Drive", CopyRole.SECONDARY, CopyDestinationState.ACTIVE)
        assertEquals(CopyDestinationState.ACTIVE, MultiCopyPlan.effectiveState(primary, isPlus = false))
        assertEquals(CopyDestinationState.PAUSED_BY_EXPIRATION, MultiCopyPlan.effectiveState(secondary, isPlus = false))
        assertEquals(CopyDestinationState.ACTIVE, MultiCopyPlan.effectiveState(secondary, isPlus = true))
    }

    @Test
    fun multipleLibrariesFirstFreeAdditionalRequiresPlus() {
        assertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 0, isPlus = false))
        assertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = -1, isPlus = false))
        assertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 1, isPlus = false))
        // Expiration promise: expired Plus users with multiple existing libraries can still open them,
        // while creating further libraries requires Plus again.
        assertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 2, isPlus = false))
        assertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 3, isPlus = false))
        assertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 0, isPlus = true))
        assertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 1, isPlus = true))
        assertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 5, isPlus = true))
    }

    @Test
    fun arePartsVerifiedRejectsPartialOrMismatchedSizes() {
        assertTrue(MultiCopyPlan.arePartsVerified(mapOf(0 to 100L, 1 to 200L), listOf(100L, 200L)))
        assertFalse(MultiCopyPlan.arePartsVerified(mapOf(0 to 100L, 2 to 200L), listOf(100L, 200L)))
        assertFalse(MultiCopyPlan.arePartsVerified(mapOf(0 to 100L, 1 to 199L), listOf(100L, 200L)))
        assertFalse(MultiCopyPlan.arePartsVerified(mapOf(0 to 100L), listOf(100L, 200L)))
        assertFalse(MultiCopyPlan.arePartsVerified(mapOf(0 to 100L), emptyList()))
    }

    @Test
    fun supportsAutomaticSecondCopyMatchesImplementedProviders() {
        assertTrue(MultiCopyPlan.supportsAutomaticSecondCopy(StorageKind.Telegram))
        assertFalse(MultiCopyPlan.supportsAutomaticSecondCopy(StorageKind.OwnCloud))
    }

    @Test
    fun mirroredPartsDecodeIntoRestorableLibraryItem() {
        val keys = E2EKeys(ByteArray(32) { it.toByte() })
        val itemId = "123e4567-e89b-12d3-a456-426614174000"
        val origHash = "a".repeat(64)
        val pvHash = "b".repeat(64)
        val thumbHash = "c".repeat(64)
        val item = LibraryItem(
            id = itemId,
            localId = "local-1",
            sha256 = origHash,
            filename = "IMG_1001.HEIC",
            kind = ItemKind.LivePhoto,
            createdAt = 1_700_000_000_000L,
            latitude = 37.3349,
            longitude = -122.0090,
            width = 4032,
            height = 3024,
            fileSize = 3_500_000L,
            status = ItemStatus.BackedUp,
            favorite = true,
            albums = listOf("Trips"),
            parts = mapOf(
                "o" to listOf(
                    RemoteFile(10L, "f1", "u1", 2_000_000L),
                    RemoteFile(11L, "f2", "u2", 1_500_512L),
                ),
                "pv" to listOf(RemoteFile(12L, "f3", "u3", 1_200_256L)),
                "t" to listOf(RemoteFile(13L, "f4", "u4", 24_576L)),
            ),
            expectedParts = mapOf("o" to 2, "pv" to 1, "t" to 1),
            encrypted = true,
            roleHashes = mapOf("o" to origHash, "pv" to pvHash, "t" to thumbHash),
            pairedVideoName = "IMG_1001.MOV",
            pairedVideoSize = 1_200_000L,
        )

        val plans = MultiCopyPlan.mirrorParts(item)
        assertEquals(4, plans.size)

        val scanned = plans.mapIndexed { i, plan ->
            val encoded = CaptionCodec.encode(plan.meta, keys.captionKey)
            assertTrue(encoded.startsWith(CaptionCodec.ENCRYPTED_PREFIX))
            val decoded = CaptionCodec.decode(encoded, keys.captionKey)
            CloudMessage(
                messageId = 100L + i,
                meta = decoded,
                fileId = "drive-file-$i",
                uniqueId = "sha-$i",
                size = plan.file.size,
                provider = StorageKind.OwnCloud,
                objectId = "drive-file-$i",
            )
        }

        val rebuilt = LibraryIndexer.build(scanned)
        assertEquals(1, rebuilt.items.size)
        val restored = rebuilt.items.first()
        assertEquals(itemId, restored.id)
        assertEquals(ItemStatus.BackedUp, restored.status)
        assertEquals("IMG_1001.HEIC", restored.filename)
        assertEquals(ItemKind.LivePhoto, restored.kind)
        assertEquals(2, restored.parts["o"]?.size)
        assertEquals(1, restored.parts["pv"]?.size)
        assertEquals(1, restored.parts["t"]?.size)
        assertEquals(listOf("Trips"), restored.albums)
        assertTrue(restored.favorite)
    }

    @Test
    fun canMirrorItemEnforcesE2EOnDriveAndRequiresCloudParts() {
        val noParts = LibraryItem(
            id = "123e4567-e89b-12d3-a456-426614174001",
            localId = "local-1",
            sha256 = "a".repeat(64),
            filename = "IMG_1.HEIC",
            kind = ItemKind.Photo,
            createdAt = null,
            fileSize = 1000L,
            status = ItemStatus.BackedUp,
            encrypted = true,
        )
        assertFalse(MultiCopyPlan.canMirrorItem(noParts, libraryEncrypted = true, destinationKind = StorageKind.OwnCloud))

        val encryptedWithParts = noParts.copy(
            parts = mapOf("o" to listOf(RemoteFile(1L, "f1", "u1", 1060L))),
            expectedParts = mapOf("o" to 1),
        )
        assertTrue(MultiCopyPlan.canMirrorItem(encryptedWithParts, libraryEncrypted = true, destinationKind = StorageKind.OwnCloud))
        // Unencrypted library -> refused for Drive (D-010)
        assertFalse(MultiCopyPlan.canMirrorItem(encryptedWithParts, libraryEncrypted = false, destinationKind = StorageKind.OwnCloud))

        val plainItem = encryptedWithParts.copy(encrypted = false)
        // Legacy plain item in a mixed library -> refused for Drive (D-010)
        assertFalse(MultiCopyPlan.canMirrorItem(plainItem, libraryEncrypted = true, destinationKind = StorageKind.OwnCloud))
    }
}
