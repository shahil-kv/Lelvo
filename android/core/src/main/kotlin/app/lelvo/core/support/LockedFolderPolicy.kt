package app.lelvo.core.support

/**
 * Pure access, auto-lock, and window-privacy rules for Locked Folder and full App Lock.
 * Mirrors Swift `LelvoCore.LockedFolderPolicy`.
 */
object LockedFolderPolicy {
    /** Ente-compatible auto-lock grace options in milliseconds (`0` = lock immediately). */
    val AUTO_LOCK_OPTIONS_MS: List<Int> = listOf(0, 5_000, 15_000, 60_000, 300_000, 1_800_000)

    const val DEFAULT_AUTO_LOCK_MS: Int = 5_000

    /**
     * Expiration Promise: anyone who already set up Locked Folder or still has locked items can ALWAYS
     * unlock, view, unhide, and export them even after Lelvo Plus expires. Plus only gates first-time
     * setup and locking new items.
     */
    fun canAccessVault(isPlus: Boolean, isSetUp: Boolean, lockedItemCount: Int): Boolean =
        isPlus || isSetUp || lockedItemCount > 0

    /** Locking *new* items into Locked Folder requires an active Lelvo Plus subscription. */
    fun canLockNewItems(isPlus: Boolean): Boolean = isPlus

    /** True when the background grace has expired (or monotonic elapsed time went backwards -> fail closed). */
    fun shouldAutoLock(elapsedMs: Long, graceMs: Int): Boolean {
        if (graceMs <= 0) return true
        if (elapsedMs < 0L) return true
        return elapsedMs >= graceMs.toLong()
    }

    /**
     * True when the window must keep `FLAG_SECURE` / screenshot protection active.
     * Leaving Locked Folder must never clear `FLAG_SECURE` while full App Lock is enabled.
     */
    fun shouldKeepWindowSecure(appLockEnabled: Boolean, lockedFolderUnlocked: Boolean): Boolean =
        appLockEnabled || lockedFolderUnlocked

    /** Plain-English label for an auto-lock timeout in milliseconds. */
    fun autoLockLabel(ms: Int): String = when {
        ms <= 0 -> "Immediately"
        ms == 5_000 -> "After 5 seconds"
        ms == 15_000 -> "After 15 seconds"
        ms == 60_000 -> "After 1 minute"
        ms == 300_000 -> "After 5 minutes"
        ms == 1_800_000 -> "After 30 minutes"
        else -> {
            val seconds = maxOf(1, ms / 1000)
            if (seconds == 1) "After 1 second" else "After $seconds seconds"
        }
    }
}
