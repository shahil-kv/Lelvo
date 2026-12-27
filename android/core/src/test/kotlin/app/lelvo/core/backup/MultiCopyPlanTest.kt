package app.lelvo.core.backup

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
        assertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 1, isPlus = false))
        assertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 3, isPlus = false))
        assertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount = 1, isPlus = true))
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
}
