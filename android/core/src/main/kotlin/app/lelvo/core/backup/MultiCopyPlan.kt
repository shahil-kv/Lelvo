package app.lelvo.core.backup

import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.LibraryLocation

enum class CopyRole {
    PRIMARY,
    SECONDARY,
}

enum class CopyDestinationState {
    ACTIVE,
    SYNCING,
    RATE_LIMITED,
    QUOTA_FULL,
    NEEDS_RECONNECT,
    PAUSED_BY_EXPIRATION,
}

data class CopyDestination(
    val location: LibraryLocation,
    val displayName: String,
    val role: CopyRole,
    val state: CopyDestinationState = CopyDestinationState.ACTIVE,
) {
    val id: String get() = location.key
}

data class ItemCopyRecord(
    val itemId: String,
    val expectedPartCount: Int,
    val confirmedParts: Map<String, Set<Int>>,
) {
    fun isComplete(destinationKey: String): Boolean {
        if (expectedPartCount <= 0) return false
        val parts = confirmedParts[destinationKey] ?: return false
        return parts.size >= expectedPartCount && (0 until expectedPartCount).all { it in parts }
    }

    fun missingPartIndices(destinationKey: String): List<Int> {
        if (expectedPartCount <= 0) return emptyList()
        val present = confirmedParts[destinationKey].orEmpty()
        return (0 until expectedPartCount).filter { it !in present }
    }
}

data class MultiCopySummary(
    val totalItems: Int,
    val fullyProtectedCount: Int,
    val partialCount: Int,
    val verifiedByDestination: Map<String, Int>,
    val pendingByDestination: Map<String, Int>,
)

data class CopyRepairAction(
    val itemId: String,
    val sourceDestinationKey: String,
    val targetDestinationKey: String,
    val missingPartIndices: List<Int>,
)

data class IntegrityAuditReport(
    val checkedAtMs: Long,
    val checkedItemCount: Int,
    val healthyItemCount: Int,
    val repairActions: List<CopyRepairAction>,
    val unrecoverableItemIds: List<String>,
) {
    val isHealthy: Boolean get() = repairActions.isEmpty() && unrecoverableItemIds.isEmpty()
    val missingPartTotal: Int get() = repairActions.sumOf { it.missingPartIndices.size }
}

/**
 * Pure, cross-platform rules for Multi-Copy Backup (3-2-1 Safety) and Integrity Audit.
 * Mirrors `LelvoCore.MultiCopyPlan` on Apple.
 */
object MultiCopyPlan {
    /**
     * A second copy must live on a different storage provider kind (e.g. Telegram <-> Google Drive):
     * never mirror a library onto itself and never spread one library across multiple Telegram accounts.
     */
    fun isEligibleSecondCopy(primary: LibraryLocation, candidate: LibraryLocation): Boolean {
        if (primary.isSameLibrary(candidate)) return false
        return primary.kind != candidate.kind
    }

    /** Whether this build supports setting up automatic second-copy cloud mirroring from [primaryKind]. */
    fun supportsAutomaticSecondCopy(primaryKind: StorageKind): Boolean =
        primaryKind == StorageKind.Telegram

    /**
     * Strict part-level verification (AGENTS.md Rule 1): every expected index `0 until expectedSizes.size`
     * must be confirmed with the exact expected byte size. Partial uploads or edited-size mismatches fail.
     */
    fun arePartsVerified(
        confirmedSizeByIndex: Map<Int, Long>,
        expectedSizes: List<Long>,
    ): Boolean {
        if (expectedSizes.isEmpty()) return false
        for (idx in expectedSizes.indices) {
            val expectedSize = expectedSizes[idx]
            if (expectedSize <= 0L || confirmedSizeByIndex[idx] != expectedSize) return false
        }
        return true
    }

    /**
     * Free Up Space / "Protected" rule (AGENTS.md 1): an item counts as fully protected ONLY when
     * every active required destination has confirmed every expected part.
     */
    fun isFullyProtected(item: ItemCopyRecord, requiredDestinationKeys: List<String>): Boolean {
        if (requiredDestinationKeys.isEmpty()) return false
        return requiredDestinationKeys.all { item.isComplete(it) }
    }

    fun summarize(items: List<ItemCopyRecord>, destinations: List<CopyDestination>): MultiCopySummary {
        val keys = destinations.map { it.id }
        var fullyProtected = 0
        var partial = 0
        val verified = keys.associateWith { 0 }.toMutableMap()
        val pending = keys.associateWith { 0 }.toMutableMap()

        for (item in items) {
            var completeOnCount = 0
            for (key in keys) {
                if (item.isComplete(key)) {
                    verified[key] = (verified[key] ?: 0) + 1
                    completeOnCount++
                } else {
                    pending[key] = (pending[key] ?: 0) + 1
                }
            }
            if (keys.isNotEmpty() && completeOnCount == keys.size) {
                fullyProtected++
            } else if (completeOnCount > 0) {
                partial++
            }
        }

        return MultiCopySummary(
            totalItems = items.size,
            fullyProtectedCount = fullyProtected,
            partialCount = partial,
            verifiedByDestination = verified,
            pendingByDestination = pending,
        )
    }

    fun audit(
        items: List<ItemCopyRecord>,
        primaryKey: String,
        secondaryKey: String,
        nowMs: Long = System.currentTimeMillis(),
    ): IntegrityAuditReport {
        var healthy = 0
        val repairs = mutableListOf<CopyRepairAction>()
        val unrecoverable = mutableListOf<String>()

        for (item in items) {
            val primaryMissing = item.missingPartIndices(primaryKey)
            val secondaryMissing = item.missingPartIndices(secondaryKey)

            when {
                primaryMissing.isEmpty() && secondaryMissing.isEmpty() -> healthy++
                primaryMissing.isNotEmpty() && secondaryMissing.isEmpty() -> repairs += CopyRepairAction(
                    itemId = item.itemId,
                    sourceDestinationKey = secondaryKey,
                    targetDestinationKey = primaryKey,
                    missingPartIndices = primaryMissing,
                )
                primaryMissing.isEmpty() && secondaryMissing.isNotEmpty() -> repairs += CopyRepairAction(
                    itemId = item.itemId,
                    sourceDestinationKey = primaryKey,
                    targetDestinationKey = secondaryKey,
                    missingPartIndices = secondaryMissing,
                )
                else -> unrecoverable += item.itemId
            }
        }

        return IntegrityAuditReport(
            checkedAtMs = nowMs,
            checkedItemCount = items.size,
            healthyItemCount = healthy,
            repairActions = repairs,
            unrecoverableItemIds = unrecoverable,
        )
    }

    fun effectiveState(destination: CopyDestination, isPlus: Boolean): CopyDestinationState {
        if (destination.role == CopyRole.SECONDARY && !isPlus) {
            return CopyDestinationState.PAUSED_BY_EXPIRATION
        }
        return destination.state
    }

    /** Multiple Libraries rule (Step 2): first library is free; creating additional libraries requires Plus. */
    fun canCreateAdditionalLibrary(existingLibraryCount: Int, isPlus: Boolean): Boolean =
        existingLibraryCount < 1 || isPlus
}
