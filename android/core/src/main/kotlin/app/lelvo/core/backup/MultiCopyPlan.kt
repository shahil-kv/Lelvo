package app.lelvo.core.backup

import app.lelvo.core.format.CaptionMeta
import app.lelvo.core.format.Kind
import app.lelvo.core.format.Role
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.RemoteFile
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
 * One concrete cloud part to mirror onto a secondary destination, paired with its standard Format-1 [CaptionMeta]
 * so the secondary cloud folder is a 100% self-contained, restorable Lelvo library (CLOUD_FORMAT §3, §10).
 */
data class MirrorPartPlan(
    val flatIndex: Int,
    val role: Role,
    val partIndexInRole: Int,
    val partCountInRole: Int,
    val file: RemoteFile,
    val meta: CaptionMeta,
)

/**
 * Pure, cross-platform rules for Multi-Copy Backup (3-2-1 Safety) and Integrity Audit.
 * Mirrors `LelvoCore.MultiCopyPlan` on Apple.
 */
object MultiCopyPlan {
    /** Stable role ordering used when enumerating parts to mirror and verify. */
    val mirrorRoleOrder: List<Role> = listOf(
        Role.ORIGINAL, Role.PAIRED_VIDEO, Role.EDITED, Role.THUMBNAIL, Role.SCREEN_COPY,
        Role.SMOOTH_PREVIEW, Role.ADJUSTMENT, Role.ADJUSTMENT_SECONDARY, Role.RAW_ALTERNATE,
        Role.EDITED_PAIRED_VIDEO, Role.METADATA,
    )

    /**
     * Builds the ordered list of parts + standard Format-1 [CaptionMeta] to mirror [item] to a secondary cloud
     * (e.g. Google Drive Copy 2) so the secondary folder restores identically through `LibraryIndexer`.
     */
    fun mirrorParts(item: LibraryItem, src: String = "android"): List<MirrorPartPlan> {
        val kind = when (item.kind) {
            ItemKind.LivePhoto -> Kind.LIVE
            ItemKind.Video -> Kind.VIDEO
            ItemKind.Photo -> Kind.PHOTO
        }
        val out = mutableListOf<MirrorPartPlan>()
        var flatIndex = 0

        for (role in mirrorRoleOrder) {
            val roleParts = item.parts[role.wire].orEmpty()
            if (roleParts.isEmpty()) continue

            val roleHash = normalizedHash(item.roleHashes[role.wire], item.sha256)
            val roleName = filenameForRole(role, item)
            val roleSize = plaintextSizeForRole(role, item, roleParts)
            val isSplit = roleParts.size > 1

            roleParts.forEachIndexed { partIdx, file ->
                val partList = if (isSplit) {
                    val nominalPartSize = if (partIdx == 0) file.size else roleParts[0].size
                    listOf(partIdx.toLong(), roleParts.size.toLong(), nominalPartSize)
                } else null

                val meta = CaptionMeta(
                    id = item.id.lowercase(),
                    r = role,
                    k = kind,
                    h = roleHash,
                    n = roleName,
                    s = roleSize,
                    m = when (role) {
                        Role.ORIGINAL -> item.mimeType
                        Role.THUMBNAIL -> "image/jpeg"
                        else -> null
                    },
                    t = item.createdAt?.let { it / 1000L },
                    tz = item.tzOffsetMinutes,
                    g = item.latitude?.let { lat -> item.longitude?.let { lon -> CaptionMeta.roundedGps(lat, lon) } },
                    wh = if (item.width > 0) listOf(item.width, item.height) else null,
                    d = if (role == Role.THUMBNAIL) null else item.duration,
                    c = item.codec,
                    hdr = item.hdr,
                    a = item.albums.takeIf { it.isNotEmpty() },
                    fav = if (item.favorite) 1 else null,
                    p = partList,
                    e = if (item.encrypted) 1 else null,
                    src = src,
                    l = item.sourceLocalId ?: item.localId,
                    ed = if (role == Role.ORIGINAL && item.hasEdit) 1 else null,
                    hid = if (item.hidden) 1 else null,
                    th = if (role == Role.ORIGINAL) item.thumbHash else null,
                )
                out += MirrorPartPlan(
                    flatIndex = flatIndex,
                    role = role,
                    partIndexInRole = partIdx,
                    partCountInRole = roleParts.size,
                    file = file,
                    meta = meta,
                )
                flatIndex++
            }
        }
        return out
    }

    private fun normalizedHash(candidate: String?, fallback: String): String {
        if (candidate != null && candidate.length == 64) return candidate
        if (fallback.length == 64) return fallback
        return "0".repeat(64)
    }

    private fun filenameForRole(role: Role, item: LibraryItem): String = when (role) {
        Role.ORIGINAL -> item.filename
        Role.PAIRED_VIDEO -> item.pairedVideoName ?: item.filename
        Role.EDITED -> item.editedName ?: item.filename
        Role.THUMBNAIL -> "thumb.jpg"
        else -> item.roleNames[role.wire] ?: item.filename
    }

    private fun plaintextSizeForRole(role: Role, item: LibraryItem, roleParts: List<RemoteFile>): Long = when (role) {
        Role.ORIGINAL -> maxOf(item.fileSize, 1L)
        Role.PAIRED_VIDEO -> maxOf(item.pairedVideoSize ?: roleParts.sumOf { it.size }, 1L)
        Role.EDITED -> maxOf(item.editedSize ?: roleParts.sumOf { it.size }, 1L)
        else -> maxOf(roleParts.sumOf { it.size }, 1L)
    }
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
        primaryKind == StorageKind.Telegram ||
            primaryKind == StorageKind.OwnCloud ||
            primaryKind == StorageKind.S3 ||
            primaryKind == StorageKind.WebDAV

    /** Returns eligible secondary storage kinds (excluding [primaryKind] and non-automatic kinds). */
    fun candidateSecondaryKinds(primaryKind: StorageKind, available: List<StorageKind>): List<StorageKind> =
        available.distinct().filter { it != primaryKind && supportsAutomaticSecondCopy(it) }

    /**
     * Enforces D-010 (end-to-end encryption on every non-Telegram provider) and prevents mirroring
     * items that have no recorded cloud parts. Never allows plaintext bytes or captions onto Drive/S3.
     */
    fun canMirrorItem(
        item: LibraryItem,
        libraryEncrypted: Boolean,
        destinationKind: StorageKind,
    ): Boolean {
        if (item.status != app.lelvo.core.index.ItemStatus.BackedUp) return false
        if (destinationKind != StorageKind.Telegram) {
            if (!libraryEncrypted || !item.encrypted) return false
        }
        return mirrorParts(item).isNotEmpty()
    }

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
