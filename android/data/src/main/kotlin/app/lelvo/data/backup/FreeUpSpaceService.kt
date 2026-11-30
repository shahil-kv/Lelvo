package app.lelvo.data.backup

import app.lelvo.core.backup.FreeUpSpace
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.storage.StorageProvider
import app.lelvo.core.support.AppLog
import app.lelvo.core.support.StorageWords
import app.lelvo.data.LibraryScanner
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
) {
    /** Backed-up items still on the phone and unchanged since their backup. */
    suspend fun candidates(): List<LibraryItem> = withContext(Dispatchers.IO) {
        val items = store.items(ItemStatus.BackedUp).filter(FreeUpSpace::isFreeUpOffer)
        val files = phone.files(items.mapNotNull { it.localId })
        items.filter { item -> files[item.localId]?.let { !FreeUpSpace.mayHaveChanged(item, it.size, it.modifiedAt) } ?: false }
    }

    /** Checks in storage that every required part is still there with its recorded size; stamps `verifiedAt` if so. */
    suspend fun verify(item: LibraryItem): Boolean = withContext(Dispatchers.IO) {
        val provider = storage.current() ?: return@withContext false
        if (!verifyParts(provider, item)) return@withContext false
        store.update(item.id) { it.copy(verifiedAt = System.currentTimeMillis()) }
        true
    }

    /**
     * What may go now: the library is read again first (it may have been deleted from the backup on another device),
     * each item's current state decides, not the state when it was listed, and each is checked in storage once more.
     * Throws when storage can't be reached.
     */
    suspend fun safeToRemove(items: List<LibraryItem>): List<LibraryItem> = withContext(Dispatchers.IO) {
        val words = StorageWords(storage.current()?.kind)
        try { scanner.catchUp() } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            throw IllegalStateException("Lelvo needs a connection to ${words.name} to check ${words.yourLibrary} first. Try again when you're online.")
        }
        val now = System.currentTimeMillis()
        val current = store.items(items.map { it.id })
        val files = phone.files(current.mapNotNull { it.localId })
        current.filter { item ->
            FreeUpSpace.isCandidate(item) && FreeUpSpace.isFreshlyVerified(item, now) &&
                files[item.localId]?.let { !FreeUpSpace.mayHaveChanged(item, it.size, it.modifiedAt) } == true &&
                // Checked in storage again right now: a check from earlier today isn't enough to delete on.
                verify(item)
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
        suspend fun verifyParts(provider: StorageProvider, item: LibraryItem): Boolean {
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
                        val info = provider.describe(part.ref)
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
