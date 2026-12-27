package app.lelvo.data

import android.content.Context
import android.content.SharedPreferences
import app.lelvo.core.backup.CopyDestination
import app.lelvo.core.backup.CopyDestinationState
import app.lelvo.core.backup.CopyRole
import app.lelvo.core.backup.IntegrityAuditReport
import app.lelvo.core.backup.ItemCopyRecord
import app.lelvo.core.backup.MultiCopyPlan
import app.lelvo.core.format.CaptionCodec
import app.lelvo.core.format.DriveFormat
import app.lelvo.core.format.LibraryHeader
import app.lelvo.core.format.LibraryNames
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.index.RemoteFile
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.LibraryLocation
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageConfirmation
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.storage.StorageRetry
import app.lelvo.core.support.AppLog
import app.lelvo.data.index.LibraryStore
import app.lelvo.data.storage.DriveBridge
import app.lelvo.data.storage.DriveSignInStep
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong

/** Persisted confirmation record for one mirrored part on the secondary provider. */
data class ConfirmedSecondaryPart(
    val partIndex: Int,
    val ref: ObjectRef,
    val size: Long,
    val sha256: String?,
)

data class MultiCopyUiState(
    val primary: CopyDestination? = null,
    val secondary: CopyDestination? = null,
    val confirmedPartsByItem: Map<String, List<ConfirmedSecondaryPart>> = emptyMap(),
    /** Items whose secondary parts match EVERY expected primary part index and byte size. */
    val verifiedSecondaryItemCount: Int = 0,
    val lastAuditReport: IntegrityAuditReport? = null,
    val lastCheckedAtMs: Long? = null,
    val isConnecting: Boolean = false,
    val isAuditing: Boolean = false,
    val isRepairing: Boolean = false,
    val mirrorProgress: Pair<Int, Int>? = null,
    val statusMessage: String? = null,
    val errorMessage: String? = null,
)

/**
 * Multi-Copy Backup (second independent cloud copy) + copy verification on Android.
 * Mirrors `Shared/Services/Plus/MultiCopyService.swift` on Apple:
 * - Connects a secondary `StorageProvider` (Google Drive via `DriveBridge.createLibrary`)
 *   carrying the same `LibraryHeader` so one recovery key unlocks both clouds.
 * - Transfers encrypted CGFE parts directly between providers and confirms every part via
 *   `StorageConfirmation.confirms(...)` before recording it (AGENTS.md Rule 1).
 * - Audits secondary health via `StorageProvider.describeAll(...)`, treating `AuthExpired`/`AuthRevoked`
 *   as `NEEDS_RECONNECT` rather than deletion.
 */
class MultiCopyService(
    context: Context,
    private val library: LibraryService,
    private val store: LibraryStore,
    private val plus: PlusStore,
    private val drive: DriveBridge,
    private val primaryProvider: () -> StorageProvider?,
) {
    private val appContext = context.applicationContext
    private val prefs: SharedPreferences =
        appContext.getSharedPreferences("multi_copy", Context.MODE_PRIVATE)
    private val ledgerDir: File = File(appContext.noBackupFilesDir, "multicopy").apply { mkdirs() }
    private val stagingDir: File = File(appContext.cacheDir, "multicopy-staging").apply { mkdirs() }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val reloadGeneration = AtomicLong(0L)

    private var repairJob: Job? = null

    private val _state = MutableStateFlow(MultiCopyUiState())
    val state: StateFlow<MultiCopyUiState> = _state.asStateFlow()

    init {
        reloadForCurrentLibrary()
    }

    private fun primaryKey(): String = library.location?.key ?: "default"

    private fun currentPrimary(): CopyDestination? {
        val loc = library.location ?: return null
        val name = when (loc) {
            is LibraryLocation.Telegram -> "Telegram Library"
            is LibraryLocation.Drive -> "Google Drive"
            is LibraryLocation.S3 -> if (loc.bucket.isBlank()) "S3 Storage" else "S3 · ${loc.bucket}"
        }
        return CopyDestination(loc, name, CopyRole.PRIMARY, CopyDestinationState.ACTIVE)
    }

    fun reloadForCurrentLibrary() {
        repairJob?.cancel()
        repairJob = null
        val gen = reloadGeneration.incrementAndGet()
        val key = primaryKey()
        val primary = currentPrimary()
        val secondary = loadSecondary(key)
        val lastChecked = prefs.getLong(KEY_LAST_AUDIT_PREFIX + key, 0L).takeIf { it > 0L }
        _state.value = MultiCopyUiState(
            primary = primary,
            secondary = secondary,
            lastCheckedAtMs = lastChecked,
        )
        scope.launch {
            val ledger = loadLedger(key)
            val verifiedCount = countVerifiedCompleteItems(ledger)
            if (reloadGeneration.get() != gen) return@launch
            _state.value = _state.value.copy(
                confirmedPartsByItem = ledger,
                verifiedSecondaryItemCount = verifiedCount,
            )
        }
    }

    /**
     * Free Up Space safety gate (AGENTS.md Rule 1): when an active second copy is configured,
     * an item is eligible for local removal only after every expected primary part index is
     * confirmed on the secondary destination with the exact same byte size.
     */
    fun isProtectedForFreeUpSpace(item: LibraryItem): Boolean {
        val sec = _state.value.secondary ?: return true
        if (MultiCopyPlan.effectiveState(sec, plus.isPlus.value) == CopyDestinationState.PAUSED_BY_EXPIRATION) {
            return true
        }
        val confirmed = _state.value.confirmedPartsByItem[item.id] ?: return false
        val byIndex = confirmed.associate { it.partIndex to it.size }
        val expectedSizes = MultiCopyPlan.mirrorParts(item).map { it.file.size }
        return MultiCopyPlan.arePartsVerified(byIndex, expectedSizes)
    }

    /** Automatically audits and mirrors newly backed-up items right after a primary backup finishes. */
    fun triggerAutoMirrorIfNeeded() {
        val sec = _state.value.secondary ?: return
        if (!plus.isPlus.value) return
        val effective = MultiCopyPlan.effectiveState(sec, plus.isPlus.value)
        if (effective != CopyDestinationState.ACTIVE && effective != CopyDestinationState.SYNCING) return
        if (_state.value.isAuditing || _state.value.isRepairing || _state.value.isConnecting) return
        scope.launch {
            runIntegrityAudit()
            val report = _state.value.lastAuditReport
            if (report != null && report.repairActions.isNotEmpty()) {
                repairMissingParts()
            }
        }
    }

    /**
     * Starts Google Drive sign-in for a second copy. Returns [DriveSignInStep.NeedsConsent] if the UI
     * must launch Google's consent sheet; otherwise completes folder creation immediately.
     */
    suspend fun beginConnectGoogleDriveSecondCopy(): DriveSignInStep? {
        _state.value = _state.value.copy(errorMessage = null, statusMessage = null)
        if (!plus.isPlus.value) {
            _state.value = _state.value.copy(errorMessage = "Lelvo Plus is required to add a second copy.")
            return null
        }
        val primary = library.location
        if (primary == null) {
            _state.value = _state.value.copy(errorMessage = "Set up a primary library before adding a second copy.")
            return null
        }
        if (!MultiCopyPlan.supportsAutomaticSecondCopy(primary.kind)) {
            _state.value = _state.value.copy(
                errorMessage = "Automatic second-copy mirroring currently supports Telegram libraries to Google Drive.",
            )
            return null
        }
        if (!drive.isAvailable) {
            _state.value = _state.value.copy(errorMessage = "Google Drive sign-in is not available in this build.")
            return null
        }
        if (_state.value.isConnecting) return null
        _state.value = _state.value.copy(isConnecting = true)

        return try {
            when (val step = drive.authorizeInteractive()) {
                is DriveSignInStep.NeedsConsent -> {
                    _state.value = _state.value.copy(isConnecting = false)
                    step
                }
                DriveSignInStep.SignedIn -> {
                    finishConnectGoogleDriveSecondCopy(startMirroring = true)
                    DriveSignInStep.SignedIn
                }
            }
        } catch (e: StorageError) {
            _state.value = _state.value.copy(isConnecting = false, errorMessage = e.userMessage)
            null
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            AppLog.warn("MultiCopy: Google Drive sign-in failed (${e.message})")
            _state.value = _state.value.copy(
                isConnecting = false,
                errorMessage = "Couldn't connect Google Drive. Try again.",
            )
            null
        }
    }

    /** Finishes creating and attaching the Google Drive second copy after authorization succeeds. */
    suspend fun finishConnectGoogleDriveSecondCopy(startMirroring: Boolean = true): Boolean = withContext(Dispatchers.IO) {
        val primary = library.location ?: return@withContext false
        _state.value = _state.value.copy(isConnecting = true, errorMessage = null, statusMessage = null)
        try {
            val primaryTitle = runCatching { primaryProvider()?.title() }.getOrNull() ?: "Lelvo Library"
            val made = drive.createLibrary("${LibraryNames.plain(primaryTitle)} (Copy 2)", stagingDir)
            (library.header as? LibraryHeader.V2)?.let { header ->
                val lines = header.messageText.lines().filter { it.isNotBlank() }
                drive.writeHeader(made.folderId, lines, stagingDir)
            }
            val location = LibraryLocation.Drive(folderId = made.folderId, libraryId = made.libraryId)
            if (!MultiCopyPlan.isEligibleSecondCopy(primary, location)) {
                _state.value = _state.value.copy(
                    isConnecting = false,
                    errorMessage = "Choose a different cloud provider for your second copy.",
                )
                return@withContext false
            }
            val dest = CopyDestination(location, "Google Drive", CopyRole.SECONDARY, CopyDestinationState.ACTIVE)
            saveSecondary(primary.key, dest)
            _state.value = _state.value.copy(
                primary = currentPrimary(),
                secondary = dest,
                isConnecting = false,
                statusMessage = "Google Drive connected as your second copy.",
                errorMessage = null,
            )
            AppLog.info("MultiCopy: created and attached Google Drive second copy")

            if (startMirroring) {
                scope.launch {
                    runIntegrityAudit()
                    val report = _state.value.lastAuditReport
                    if (report != null && report.repairActions.isNotEmpty()) {
                        repairMissingParts()
                    }
                }
            }
            true
        } catch (e: StorageError) {
            _state.value = _state.value.copy(isConnecting = false, errorMessage = e.userMessage)
            false
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            AppLog.warn("MultiCopy: failed to create Drive second copy (${e.message})")
            _state.value = _state.value.copy(
                isConnecting = false,
                errorMessage = "Couldn't create your second copy on Google Drive. Try again.",
            )
            false
        }
    }

    /** Marks the secondary destination active again after Google Drive consent completes. */
    fun markSecondaryReconnected() {
        val sec = _state.value.secondary ?: return
        val updated = sec.copy(state = CopyDestinationState.ACTIVE)
        saveSecondary(primaryKey(), updated)
        _state.value = _state.value.copy(
            secondary = updated,
            statusMessage = "Google Drive reconnected.",
            errorMessage = null,
        )
    }

    /** Disconnects the second-copy pairing without deleting any files from either cloud. */
    fun disconnectSecondary() {
        repairJob?.cancel()
        repairJob = null
        val key = primaryKey()
        prefs.edit()
            .remove(KEY_DEST_KIND_PREFIX + key)
            .remove(KEY_DEST_NAME_PREFIX + key)
            .remove(KEY_DEST_ID_PREFIX + key)
            .remove(KEY_DEST_STATE_PREFIX + key)
            .remove(KEY_LAST_AUDIT_PREFIX + key)
            .apply()
        ledgerFile(key).delete()
        _state.value = _state.value.copy(
            secondary = null,
            confirmedPartsByItem = emptyMap(),
            verifiedSecondaryItemCount = 0,
            lastAuditReport = null,
            lastCheckedAtMs = null,
            isRepairing = false,
            mirrorProgress = null,
            statusMessage = "Second copy disconnected. Existing files in both clouds were not deleted.",
            errorMessage = null,
        )
    }

    fun stopMirroring() {
        repairJob?.cancel()
        repairJob = null
        _state.value = _state.value.copy(
            isRepairing = false,
            mirrorProgress = null,
            statusMessage = "Mirroring paused.",
        )
    }

    /**
     * Runs a verification pass against the secondary `StorageProvider` via `describeAll(...)`
     * (or `title()` when no items have been mirrored yet). Never deletes or forgets items on
     * auth/network errors: marks `NEEDS_RECONNECT` instead.
     */
    suspend fun runIntegrityAudit() = withContext(Dispatchers.IO) {
        val primary = currentPrimary() ?: return@withContext
        val secondary = _state.value.secondary ?: return@withContext
        if (_state.value.isAuditing) return@withContext
        _state.value = _state.value.copy(isAuditing = true, errorMessage = null, statusMessage = null)

        val key = primary.id
        val ledger = _state.value.confirmedPartsByItem.toMutableMap()
        val secondaryProvider = resolveSecondaryProvider(secondary.location)

        if (secondaryProvider != null) {
            val allRefs = ledger.values.flatten().map { it.ref }
            try {
                if (allRefs.isEmpty()) {
                    // Verify the secondary folder is reachable and authorized before reporting ready items.
                    secondaryProvider.title()
                } else {
                    val remoteInfo = secondaryProvider.describeAll(allRefs)
                    var changed = false
                    for ((itemId, parts) in ledger.toList()) {
                        val stillValid = parts.filter { part ->
                            val info = remoteInfo[part.ref] ?: return@filter false
                            info.size == part.size
                        }
                        if (stillValid.size != parts.size) {
                            if (stillValid.isEmpty()) ledger.remove(itemId) else ledger[itemId] = stillValid
                            changed = true
                        }
                    }
                    if (changed) {
                        saveLedger(key, ledger)
                        _state.value = _state.value.copy(confirmedPartsByItem = ledger.toMap())
                    }
                }
                updateSecondaryState(CopyDestinationState.ACTIVE)
            } catch (e: StorageError) {
                if (e == StorageError.AuthExpired || e == StorageError.AuthRevoked) {
                    updateSecondaryState(CopyDestinationState.NEEDS_RECONNECT)
                    _state.value = _state.value.copy(
                        isAuditing = false,
                        errorMessage = "Google Drive access expired. Reconnect to check your second copy.",
                    )
                    return@withContext
                }
                _state.value = _state.value.copy(isAuditing = false, errorMessage = e.userMessage)
                return@withContext
            } catch (e: Exception) {
                if (e is CancellationException) throw e
                _state.value = _state.value.copy(
                    isAuditing = false,
                    errorMessage = "Couldn't reach Google Drive right now. Try again.",
                )
                return@withContext
            }
        } else {
            updateSecondaryState(CopyDestinationState.NEEDS_RECONNECT)
            _state.value = _state.value.copy(
                isAuditing = false,
                errorMessage = "Reconnect Google Drive to check your second copy.",
            )
            return@withContext
        }

        val backedUp = store.items(ItemStatus.BackedUp)
        var completeCount = 0
        val records = backedUp.map { item ->
            val mirrorPlans = MultiCopyPlan.mirrorParts(item)
            val expectedCount = maxOf(mirrorPlans.size, 1)
            val primaryIndices = (0 until expectedCount).toSet()
            // Only count secondary parts whose byte size matches the current primary part (catches edits).
            val secondaryIndices = ledger[item.id].orEmpty().mapNotNull { confirmed ->
                if (confirmed.partIndex in mirrorPlans.indices && confirmed.size == mirrorPlans[confirmed.partIndex].file.size) {
                    confirmed.partIndex
                } else null
            }.toSet()
            if (mirrorPlans.isNotEmpty() && secondaryIndices.size == mirrorPlans.size) {
                completeCount++
            }
            val map = mutableMapOf(primary.id to primaryIndices)
            if (secondaryIndices.isNotEmpty()) map[secondary.id] = secondaryIndices
            ItemCopyRecord(itemId = item.id, expectedPartCount = expectedCount, confirmedParts = map)
        }
        val report = MultiCopyPlan.audit(records, primary.id, secondary.id)

        prefs.edit().putLong(KEY_LAST_AUDIT_PREFIX + primary.id, report.checkedAtMs).apply()
        val msg = if (report.isHealthy) {
            "Both copies verified · ${"%,d".format(report.healthyItemCount)} items confirmed."
        } else {
            val n = report.repairActions.size
            "${"%,d".format(n)} ${if (n == 1) "item" else "items"} ready to copy."
        }
        _state.value = _state.value.copy(
            verifiedSecondaryItemCount = completeCount,
            lastAuditReport = report,
            lastCheckedAtMs = report.checkedAtMs,
            isAuditing = false,
            statusMessage = msg,
        )
    }

    /**
     * Transfers encrypted CGFE parts from the healthy primary `StorageProvider` to the secondary
     * `StorageProvider`, confirming every part via `StorageConfirmation.confirms(...)` before updating
     * the ledger (AGENTS.md Rule 1).
     */
    suspend fun repairMissingParts() {
        if (!plus.isPlus.value) {
            _state.value = _state.value.copy(errorMessage = "Lelvo Plus is required to mirror and repair copies.")
            return
        }
        val secondary = _state.value.secondary ?: return
        val report = _state.value.lastAuditReport ?: return
        if (report.repairActions.isEmpty() || _state.value.isRepairing) return

        val primary = primaryProvider()
        if (primary == null) {
            _state.value = _state.value.copy(errorMessage = "Primary storage is not connected.")
            return
        }
        val secondaryProvider = resolveSecondaryProvider(secondary.location)
        if (secondaryProvider == null) {
            updateSecondaryState(CopyDestinationState.NEEDS_RECONNECT)
            _state.value = _state.value.copy(errorMessage = "Reconnect Google Drive before copying.")
            return
        }

        val actions = report.repairActions.filter { it.targetDestinationKey == secondary.id }
        if (actions.isEmpty()) return

        val captionKey = library.keys?.captionKey
        if (captionKey == null) {
            _state.value = _state.value.copy(errorMessage = "Unlock your library before mirroring copies.")
            return
        }

        val total = actions.size
        val key = primaryKey()
        _state.value = _state.value.copy(
            isRepairing = true,
            mirrorProgress = 0 to total,
            errorMessage = null,
            statusMessage = null,
        )

        val job = scope.launch {
            var completed = 0
            try {
                for (action in actions) {
                    if (!isActive) break
                    val item = store.item(action.itemId) ?: continue
                    val mirrorPlans = MultiCopyPlan.mirrorParts(item, src = "android")
                    if (mirrorPlans.isEmpty()) continue

                    val itemConfirmed = _state.value.confirmedPartsByItem[item.id].orEmpty().toMutableList()
                    var itemFailed = false

                    for (idx in action.missingPartIndices) {
                        if (!isActive) break
                        if (idx >= mirrorPlans.size) continue
                        val plan = mirrorPlans[idx]
                        val part = plan.file
                        val tempFile = File(stagingDir, "mc-${UUID.randomUUID()}.cgfe")
                        try {
                            primary.download(part.ref, tempFile)
                            val (byteSize, sha256) = fileSizeAndSha256(tempFile)
                            if (byteSize != part.size) throw StorageError.IntegrityMismatch

                            // Standard Format-1 caption + opaque name so Drive Copy 2 restores natively via LibraryIndexer.
                            val encodedCaption = CaptionCodec.encode(plan.meta, captionKey)
                            val outgoing = OutgoingObject(
                                name = DriveFormat.newObjectName(),
                                file = tempFile,
                                size = byteSize,
                                meta = ObjectMeta.Caption(encodedCaption),
                                sha256 = sha256,
                            )
                            val stored = secondaryProvider.put(outgoing)
                            if (!StorageConfirmation.confirms(
                                    stored = stored,
                                    sent = outgoing,
                                    requireChecksum = secondaryProvider.limits.requiresChecksum,
                                )
                            ) {
                                throw StorageError.IntegrityMismatch
                            }
                            itemConfirmed.removeAll { it.partIndex == idx }
                            itemConfirmed += ConfirmedSecondaryPart(
                                partIndex = idx,
                                ref = stored.ref,
                                size = stored.size,
                                sha256 = stored.sha256 ?: sha256,
                            )
                            if (_state.value.secondary?.state != CopyDestinationState.ACTIVE) {
                                updateSecondaryState(CopyDestinationState.ACTIVE)
                            }
                        } catch (e: StorageError) {
                            when (e) {
                                StorageError.AuthExpired, StorageError.AuthRevoked -> {
                                    updateSecondaryState(CopyDestinationState.NEEDS_RECONNECT)
                                    _state.value = _state.value.copy(
                                        errorMessage = "Google Drive access expired. Reconnect to continue mirroring.",
                                    )
                                    return@launch
                                }
                                StorageError.QuotaExceeded -> {
                                    updateSecondaryState(CopyDestinationState.QUOTA_FULL)
                                    _state.value = _state.value.copy(
                                        errorMessage = "Google Drive is full. Free up space there to continue mirroring.",
                                    )
                                    return@launch
                                }
                                else -> {
                                    if (e is StorageError.RateLimited) {
                                        updateSecondaryState(CopyDestinationState.RATE_LIMITED)
                                    }
                                    val wait = StorageRetry.delay(e, attempt = 1, jitter = 0.25)
                                    if (wait != null) {
                                        delay((minOf(wait, 10.0) * 1000).toLong())
                                    }
                                    AppLog.warn("MultiCopy: part mirror failed (${e.userMessage})")
                                    itemFailed = true
                                    break
                                }
                            }
                        } catch (e: Exception) {
                            if (e is CancellationException) throw e
                            AppLog.warn("MultiCopy: part mirror failed (${e.message})")
                            itemFailed = true
                            break
                        } finally {
                            tempFile.delete()
                        }
                    }

                    if (itemConfirmed.isNotEmpty()) {
                        val updatedLedger = _state.value.confirmedPartsByItem.toMutableMap()
                        updatedLedger[item.id] = itemConfirmed.toList()
                        saveLedger(key, updatedLedger)
                        _state.value = _state.value.copy(confirmedPartsByItem = updatedLedger.toMap())
                    }
                    if (!itemFailed && isActive) {
                        completed++
                        _state.value = _state.value.copy(mirrorProgress = completed to total)
                    }
                }
            } finally {
                _state.value = _state.value.copy(isRepairing = false, mirrorProgress = null)
            }

            runIntegrityAudit()
            if (completed > 0) {
                _state.value = _state.value.copy(
                    statusMessage = "Verified and copied ${"%,d".format(completed)} ${if (completed == 1) "item" else "items"} to Google Drive.",
                )
            }
        }
        repairJob = job
        job.join()
    }

    private suspend fun countVerifiedCompleteItems(ledger: Map<String, List<ConfirmedSecondaryPart>>): Int {
        if (ledger.isEmpty()) return 0
        val backedUp = runCatching { store.items(ItemStatus.BackedUp) }.getOrDefault(emptyList())
        var count = 0
        for (item in backedUp) {
            val confirmed = ledger[item.id] ?: continue
            if (confirmed.isEmpty()) continue
            val byIndex = confirmed.associate { it.partIndex to it.size }
            val expectedSizes = MultiCopyPlan.mirrorParts(item).map { it.file.size }
            if (MultiCopyPlan.arePartsVerified(byIndex, expectedSizes)) count++
        }
        return count
    }

    private fun resolveSecondaryProvider(location: LibraryLocation): StorageProvider? = when (location) {
        is LibraryLocation.Drive -> if (drive.isAvailable) {
            drive.provider(location.folderId) { _state.value.confirmedPartsByItem.isNotEmpty() }
        } else null
        is LibraryLocation.S3 -> null
        is LibraryLocation.Telegram -> null
    }

    private fun updateSecondaryState(state: CopyDestinationState) {
        val sec = _state.value.secondary ?: return
        if (sec.state == state) return
        val updated = sec.copy(state = state)
        saveSecondary(primaryKey(), updated)
        _state.value = _state.value.copy(secondary = updated)
    }

    private fun saveSecondary(primaryKey: String, dest: CopyDestination) {
        val rawId = when (val loc = dest.location) {
            is LibraryLocation.Telegram -> loc.chatId.toString()
            is LibraryLocation.Drive -> "${loc.folderId}|${loc.libraryId}"
            is LibraryLocation.S3 -> "${loc.bucket}|${loc.prefix}"
        }
        prefs.edit()
            .putString(KEY_DEST_KIND_PREFIX + primaryKey, dest.location.kind.name)
            .putString(KEY_DEST_NAME_PREFIX + primaryKey, dest.displayName)
            .putString(KEY_DEST_ID_PREFIX + primaryKey, rawId)
            .putString(KEY_DEST_STATE_PREFIX + primaryKey, dest.state.name)
            .apply()
    }

    private fun loadSecondary(primaryKey: String): CopyDestination? {
        val kindName = prefs.getString(KEY_DEST_KIND_PREFIX + primaryKey, null) ?: return null
        val displayName = prefs.getString(KEY_DEST_NAME_PREFIX + primaryKey, null) ?: return null
        val rawId = prefs.getString(KEY_DEST_ID_PREFIX + primaryKey, null) ?: return null
        val stateName = prefs.getString(KEY_DEST_STATE_PREFIX + primaryKey, null)
        val state = stateName?.let { runCatching { CopyDestinationState.valueOf(it) }.getOrNull() }
            ?: CopyDestinationState.ACTIVE
        val location = when (runCatching { StorageKind.valueOf(kindName) }.getOrNull()) {
            StorageKind.Telegram -> LibraryLocation.Telegram(rawId.toLongOrNull() ?: -1L)
            StorageKind.OwnCloud -> {
                val parts = rawId.split("|", limit = 2)
                if (parts.size == 2 && parts[0] != "pending-drive-mirror") {
                    LibraryLocation.Drive(parts[0], parts[1])
                } else null
            }
            else -> null
        } ?: return null
        return CopyDestination(location, displayName, CopyRole.SECONDARY, state)
    }

    private fun ledgerFile(primaryKey: String): File {
        val safe = primaryKey.replace('/', '_').replace(':', '_')
        return File(ledgerDir, "multicopy-ledger-$safe.json")
    }

    private fun loadLedger(primaryKey: String): Map<String, List<ConfirmedSecondaryPart>> {
        val file = ledgerFile(primaryKey)
        if (!file.isFile) return emptyMap()
        val root = runCatching { Json.parseToJsonElement(file.readText(Charsets.UTF_8)) as? JsonObject }.getOrNull()
            ?: return emptyMap()
        val out = LinkedHashMap<String, List<ConfirmedSecondaryPart>>()
        for ((itemId, elem) in root) {
            val arr = elem as? JsonArray ?: continue
            val parts = arr.mapNotNull { entry ->
                val obj = entry as? JsonObject ?: return@mapNotNull null
                runCatching {
                    val partIndex = (obj["partIndex"] as? JsonPrimitive)?.intOrNull ?: return@runCatching null
                    val refObj = obj["ref"] as? JsonObject ?: return@runCatching null
                    val size = (obj["size"] as? JsonPrimitive)?.longOrNull ?: return@runCatching null
                    val sha256 = (obj["sha256"] as? JsonPrimitive)?.contentOrNull
                    ConfirmedSecondaryPart(
                        partIndex = partIndex,
                        ref = ObjectRef.fromJson(refObj),
                        size = size,
                        sha256 = sha256,
                    )
                }.getOrNull()
            }
            if (parts.isNotEmpty()) out[itemId] = parts
        }
        return out
    }

    private fun saveLedger(primaryKey: String, ledger: Map<String, List<ConfirmedSecondaryPart>>) {
        val file = ledgerFile(primaryKey)
        val entries = ledger.mapNotNull { (itemId, parts) ->
            if (parts.isEmpty()) return@mapNotNull null
            val arr = JsonArray(
                parts.map { p ->
                    val fields = LinkedHashMap<String, kotlinx.serialization.json.JsonElement>()
                    fields["partIndex"] = JsonPrimitive(p.partIndex)
                    fields["ref"] = p.ref.toJsonObject()
                    fields["size"] = JsonPrimitive(p.size)
                    p.sha256?.let { fields["sha256"] = JsonPrimitive(it) }
                    JsonObject(fields)
                },
            )
            itemId to arr
        }
        val json = JsonObject(entries.toMap()).toString()
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(json, Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            tmp.copyTo(file, overwrite = true)
            tmp.delete()
        }
    }

    companion object {
        private const val KEY_DEST_KIND_PREFIX = "dest.kind."
        private const val KEY_DEST_NAME_PREFIX = "dest.name."
        private const val KEY_DEST_ID_PREFIX = "dest.id."
        private const val KEY_DEST_STATE_PREFIX = "dest.state."
        private const val KEY_LAST_AUDIT_PREFIX = "lastAudit."

        fun primaryParts(item: LibraryItem): List<RemoteFile> {
            val out = mutableListOf<RemoteFile>()
            for (role in item.requiredRoles) {
                if (role != "t") out += item.parts[role].orEmpty()
            }
            return out
        }

        fun expectedPartCount(item: LibraryItem): Int = maxOf(primaryParts(item).size, 1)

        private fun fileSizeAndSha256(file: File): Pair<Long, String> {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(256 * 1024)
            var total = 0L
            FileInputStream(file).use { input ->
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    total += read
                    digest.update(buffer, 0, read)
                }
            }
            val hex = digest.digest().joinToString("") { "%02x".format(it) }
            return total to hex
        }
    }
}
