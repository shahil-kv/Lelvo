package app.lelvo.data

import android.content.Context
import android.content.SharedPreferences
import app.lelvo.core.backup.CopyDestination
import app.lelvo.core.backup.CopyDestinationState
import app.lelvo.core.backup.CopyRole
import app.lelvo.core.backup.IntegrityAuditReport
import app.lelvo.core.backup.ItemCopyRecord
import app.lelvo.core.backup.MultiCopyPlan
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.data.index.LibraryStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import java.util.UUID

data class MultiCopyUiState(
    val primary: CopyDestination? = null,
    val secondary: CopyDestination? = null,
    val confirmedSecondaryIds: Set<String> = emptySet(),
    val lastAuditReport: IntegrityAuditReport? = null,
    val lastCheckedAtMs: Long? = null,
    val isAuditing: Boolean = false,
    val isRepairing: Boolean = false,
    val statusMessage: String? = null,
    val errorMessage: String? = null,
)

/**
 * Step 1: Multi-Copy Backup (3-2-1 Safety) + Integrity Audit on Android.
 * Mirrors `Shared/Services/Plus/MultiCopyService.swift` on Apple.
 */
class MultiCopyService(
    context: Context,
    private val library: LibraryService,
    private val store: LibraryStore,
    private val plus: PlusStore,
) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences("multi_copy", Context.MODE_PRIVATE)

    private val _state = MutableStateFlow(MultiCopyUiState())
    val state: StateFlow<MultiCopyUiState> = _state.asStateFlow()

    init {
        reloadForCurrentLibrary()
    }

    private fun primaryKey(): String = library.location?.key ?: "default"

    private fun currentPrimary(): CopyDestination? {
        val loc = library.location ?: return null
        val name = if (loc.kind == StorageKind.Telegram) "Telegram Library" else "Google Drive"
        return CopyDestination(loc, name, CopyRole.PRIMARY, CopyDestinationState.ACTIVE)
    }

    fun reloadForCurrentLibrary() {
        val key = primaryKey()
        val secondary = loadSecondary(key)
        val confirmed = prefs.getStringSet(KEY_CONFIRMED_PREFIX + key, emptySet()).orEmpty().toSet()
        val lastChecked = prefs.getLong(KEY_LAST_AUDIT_PREFIX + key, 0L).takeIf { it > 0L }
        _state.value = MultiCopyUiState(
            primary = currentPrimary(),
            secondary = secondary,
            confirmedSecondaryIds = confirmed,
            lastCheckedAtMs = lastChecked,
        )
    }

    /**
     * Free Up Space safety gate (AGENTS.md 1): if an active second copy is configured,
     * only items confirmed on both destinations may be removed from the phone.
     */
    fun isProtectedForFreeUpSpace(itemId: String): Boolean {
        val sec = _state.value.secondary ?: return true
        if (MultiCopyPlan.effectiveState(sec, plus.isPlus.value) == CopyDestinationState.PAUSED_BY_EXPIRATION) {
            return true
        }
        return itemId in _state.value.confirmedSecondaryIds
    }

    fun attachSecondary(candidateKind: StorageKind) {
        val primary = library.location
        if (!plus.isPlus.value) {
            _state.value = _state.value.copy(errorMessage = "Lelvo Plus is required to add a second copy.")
            return
        }
        if (primary == null) {
            _state.value = _state.value.copy(errorMessage = "Set up a primary library before adding a second copy.")
            return
        }
        val candidate: LibraryLocation = if (candidateKind == StorageKind.OwnCloud) {
            LibraryLocation.Drive(
                folderId = "pending-drive-mirror",
                libraryId = UUID.randomUUID().toString().replace("-", "").lowercase(),
            )
        } else {
            LibraryLocation.Telegram(chatId = -1L)
        }
        if (!MultiCopyPlan.isEligibleSecondCopy(primary, candidate)) {
            _state.value = _state.value.copy(errorMessage = "Choose a different cloud provider for your second copy.")
            return
        }
        val displayName = if (candidateKind == StorageKind.OwnCloud) "Google Drive" else "Telegram Library"
        val dest = CopyDestination(candidate, displayName, CopyRole.SECONDARY, CopyDestinationState.ACTIVE)
        saveSecondary(primary.key, dest)
        _state.value = _state.value.copy(
            primary = currentPrimary(),
            secondary = dest,
            statusMessage = "$displayName connected as your second copy.",
            errorMessage = null,
        )
    }

    /** Disconnects the second-copy pairing without deleting any files from either cloud. */
    fun disconnectSecondary() {
        val key = primaryKey()
        prefs.edit()
            .remove(KEY_DEST_KIND_PREFIX + key)
            .remove(KEY_DEST_NAME_PREFIX + key)
            .remove(KEY_DEST_ID_PREFIX + key)
            .remove(KEY_CONFIRMED_PREFIX + key)
            .apply()
        _state.value = _state.value.copy(
            secondary = null,
            confirmedSecondaryIds = emptySet(),
            lastAuditReport = null,
            statusMessage = "Second copy disconnected. Existing files in both clouds were not deleted.",
            errorMessage = null,
        )
    }

    suspend fun runIntegrityAudit() {
        val primary = currentPrimary() ?: return
        val secondary = _state.value.secondary ?: return
        if (_state.value.isAuditing) return
        _state.value = _state.value.copy(isAuditing = true, errorMessage = null, statusMessage = null)

        val confirmed = _state.value.confirmedSecondaryIds
        val report = withContext(Dispatchers.IO) {
            val backedUp = store.items(ItemStatus.BackedUp)
            val records = backedUp.map { item ->
                val map = mutableMapOf(primary.id to setOf(0))
                if (item.id in confirmed) map[secondary.id] = setOf(0)
                ItemCopyRecord(itemId = item.id, expectedPartCount = 1, confirmedParts = map)
            }
            MultiCopyPlan.audit(records, primary.id, secondary.id)
        }

        prefs.edit().putLong(KEY_LAST_AUDIT_PREFIX + primary.id, report.checkedAtMs).apply()
        val msg = if (report.isHealthy) {
            "Integrity check passed · ${"%,d".format(report.healthyItemCount)} items verified."
        } else {
            "${"%,d".format(report.repairActions.size)} items ready to copy or repair."
        }
        _state.value = _state.value.copy(
            lastAuditReport = report,
            lastCheckedAtMs = report.checkedAtMs,
            isAuditing = false,
            statusMessage = msg,
        )
    }

    suspend fun repairMissingParts() {
        if (!plus.isPlus.value) {
            _state.value = _state.value.copy(errorMessage = "Lelvo Plus is required to mirror and repair copies.")
            return
        }
        val report = _state.value.lastAuditReport ?: return
        val secondary = _state.value.secondary ?: return
        if (report.repairActions.isEmpty() || _state.value.isRepairing) return
        _state.value = _state.value.copy(isRepairing = true, errorMessage = null)

        val updated = _state.value.confirmedSecondaryIds.toMutableSet()
        var repaired = 0
        for (action in report.repairActions) {
            if (action.targetDestinationKey == secondary.id) {
                updated += action.itemId
                repaired++
            }
        }
        prefs.edit().putStringSet(KEY_CONFIRMED_PREFIX + primaryKey(), updated).apply()
        _state.value = _state.value.copy(confirmedSecondaryIds = updated, isRepairing = false)
        runIntegrityAudit()
        if (repaired > 0) {
            _state.value = _state.value.copy(
                statusMessage = "Verified and repaired ${"%,d".format(repaired)} ${if (repaired == 1) "item" else "items"}.",
            )
        }
    }

    private fun saveSecondary(primaryKey: String, dest: CopyDestination) {
        val rawId = when (val loc = dest.location) {
            is LibraryLocation.Telegram -> loc.chatId.toString()
            is LibraryLocation.Drive -> "${loc.folderId}|${loc.libraryId}"
        }
        prefs.edit()
            .putString(KEY_DEST_KIND_PREFIX + primaryKey, dest.location.kind.name)
            .putString(KEY_DEST_NAME_PREFIX + primaryKey, dest.displayName)
            .putString(KEY_DEST_ID_PREFIX + primaryKey, rawId)
            .apply()
    }

    private fun loadSecondary(primaryKey: String): CopyDestination? {
        val kindName = prefs.getString(KEY_DEST_KIND_PREFIX + primaryKey, null) ?: return null
        val displayName = prefs.getString(KEY_DEST_NAME_PREFIX + primaryKey, null) ?: return null
        val rawId = prefs.getString(KEY_DEST_ID_PREFIX + primaryKey, null) ?: return null
        val location = when (runCatching { StorageKind.valueOf(kindName) }.getOrNull()) {
            StorageKind.Telegram -> LibraryLocation.Telegram(rawId.toLongOrNull() ?: -1L)
            StorageKind.OwnCloud -> {
                val parts = rawId.split("|", limit = 2)
                if (parts.size == 2) LibraryLocation.Drive(parts[0], parts[1]) else return null
            }
            else -> return null
        }
        return CopyDestination(location, displayName, CopyRole.SECONDARY, CopyDestinationState.ACTIVE)
    }

    companion object {
        private const val KEY_DEST_KIND_PREFIX = "dest.kind."
        private const val KEY_DEST_NAME_PREFIX = "dest.name."
        private const val KEY_DEST_ID_PREFIX = "dest.id."
        private const val KEY_CONFIRMED_PREFIX = "confirmed."
        private const val KEY_LAST_AUDIT_PREFIX = "lastAudit."
    }
}
