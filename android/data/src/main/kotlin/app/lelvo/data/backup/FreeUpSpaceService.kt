package app.lelvo.data.backup

import app.lelvo.core.backup.FreeUpSpace
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ObjectInfo
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.support.AppLog
import app.lelvo.core.support.StorageWords
import app.lelvo.data.LibraryScanner
import app.lelvo.data.MultiCopyService
import app.lelvo.data.index.LibraryStore
import app.lelvo.data.storage.ActiveStorage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Finds backed-up photos that are provably safe to remove from the phone (iOS `FreeUpSpaceService`). The removal
 * itself is the system's trash prompt, run by the screen; nothing here deletes a photo.
 */
class FreeUpSpaceService(
    private val store: LibraryStore,
    private val scanner: LibraryScanner,
    private val storage: ActiveStorage,
    private val phone: PhoneFiles,
    private val multiCopy: MultiCopyService? = null,
) {
    /** Backed-up items still on the phone and unchanged since their backup. */
    suspend fun candidates(): List<LibraryItem> = withContext(Dispatchers.IO) {
        val items = store.items(ItemStatus.BackedUp).filter(FreeUpSpace::isFreeUpOffer)
        val files = phone.files(items.mapNotNull { it.localId })
        items.filter { item ->
            val multiCopyOk = multiCopy?.isProtectedForFreeUpSpace(item) ?: true
            multiCopyOk && (files[item.localId]?.let { !FreeUpSpace.mayHaveChanged(item, it.size, it.modifiedAt) } ?: false)
        }
    }

    /** Checks in storage that every required part is still there with its recorded size; stamps `verifiedAt` if so. */
    suspend fun verify(item: LibraryItem, known: Map<ObjectRef, ObjectInfo>? = null): Boolean = withContext(Dispatchers.IO) {
        val provider = storage.current() ?: return@withContext false
        if (!verifyParts(provider, item, known)) return@withContext false
        store.update(item.id) { it.copy(verifiedAt = System.currentTimeMillis()) }
        true
    }

    /**
     * What storage says about every part of [items], asked in one go where that takes a few calls instead of one per
     * part (Drive lists the folder: EDGE_CASES F8); null where asking part by part is the way (Telegram). Fresh: call it
     * right before the checks it feeds, never keep it.
     */
    suspend fun describeParts(items: List<LibraryItem>, skippingFresh: Boolean = true): Map<ObjectRef, ObjectInfo>? =
        withContext(Dispatchers.IO) {
            val provider = storage.current() ?: return@withContext null
            if (provider.kind != StorageKind.OwnCloud) return@withContext null
            val now = System.currentTimeMillis()
            val refs = items.filter { !skippingFresh || !FreeUpSpace.isFreshlyVerified(it, now) }
                .flatMap { item -> item.requiredRoles.flatMap { item.parts[it].orEmpty() } }
                .filter { it.provider == provider.kind }.map { it.ref }
            if (refs.isEmpty()) emptyMap() else provider.describeAll(refs)
        }

    /**
     * What may go now: the library is read again first (it may have been deleted from the backup on another device),
     * each item's current state decides, not the state when it was listed, and each is checked in storage once more.
     * Throws when storage can't be reached.
     *
     * [requireFreshVerification] is `false` for one-shot flows like "Delete from Photos app only" right after locking,
     * where every item is verified live via [verify] and [MultiCopyService.verifySecondaryItemsLive] right here without
     * requiring a prior Free Up Space scan in the last 24 hours (mirrors iOS `FreeUpSpaceService.delete`).
     */
    suspend fun safeToRemove(
        items: List<LibraryItem>,
        requireFreshVerification: Boolean = true,
    ): List<LibraryItem> = withContext(Dispatchers.IO) {
        val words = StorageWords(storage.current()?.kind)
        try { scanner.catchUp() } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            throw IllegalStateException("Lelvo needs a connection to ${words.name} to check ${words.yourLibrary} first. Try again when you're online.")
        }
        val now = System.currentTimeMillis()
        val current = store.items(items.map { it.id })
        val files = phone.files(current.mapNotNull { it.localId })
        // Asked again right now, all at once where the storage can.
        val known = try { describeParts(current, skippingFresh = false) } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            throw IllegalStateException("Lelvo couldn't reach ${words.name} just now. Try again when you're online.")
        }
        // Live verification against the secondary cloud right before deletion (AGENTS.md Rule 1).
        val secondaryVerifiedIds = multiCopy?.verifySecondaryItemsLive(current)
        current.filter { item ->
            FreeUpSpace.isCandidate(item) && (!requireFreshVerification || FreeUpSpace.isFreshlyVerified(item, now)) &&
                (secondaryVerifiedIds == null || item.id in secondaryVerifiedIds) &&
                files[item.localId]?.let { !FreeUpSpace.mayHaveChanged(item, it.size, it.modifiedAt) } == true &&
                // Checked in storage again right now: a check from earlier today isn't enough to delete on.
                verify(item, known)
        }
    }

    /** The phone files of [items], for the system's trash prompt. */
    fun files(items: List<LibraryItem>): List<PhoneFile> = phone.files(items.mapNotNull { it.localId }).values.toList()

    /** Which of these phone ids are really gone after the prompt. */
    fun stillOnPhone(localIds: List<String>): Set<String> = phone.files(localIds).keys

    internal companion object {
        /**
         * Verifies every required part of [item] via `provider.describe(part.ref)` (bug #4).
         * A part belonging to a different provider than [provider] is never verified as safe to delete (keep the photo).
         */
        suspend fun verifyParts(provider: StorageProvider, item: LibraryItem, known: Map<ObjectRef, ObjectInfo>? = null): Boolean {
            if (!FreeUpSpace.isCandidate(item)) return false
            return try {
                for (role in item.requiredRoles) {
                    val roleParts = item.parts[role].orEmpty()
                    if (roleParts.isEmpty()) return false
                    for (part in roleParts) {
                        if (part.provider != provider.kind) {
                            AppLog.warn("Verification: part belongs to another provider; keeping photo")
                            return false
                        }
                        // [known] is what describeParts just said: a part missing from it is gone.
                        val info = if (known != null) known[part.ref] else provider.describe(part.ref)
                        if (info == null) { AppLog.warn("Verification: a part of an item is gone from the library"); return false }
                        if (info.size != part.size) { AppLog.warn("Verification: size mismatch for an item"); return false }
                    }
                }
                true
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                AppLog.warn("Verification failed: ${e::class.simpleName}")
                false
            }
        }
    }
}
