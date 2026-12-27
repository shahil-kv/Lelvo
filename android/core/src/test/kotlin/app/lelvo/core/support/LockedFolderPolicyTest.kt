package app.lelvo.core.support

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class LockedFolderPolicyTest {
    @Test
    fun expirationPromiseAlwaysAllowsExistingVaultAccess() {
        assertFalse(LockedFolderPolicy.canAccessVault(isPlus = false, isSetUp = false, lockedItemCount = 0))
        assertTrue(LockedFolderPolicy.canAccessVault(isPlus = true, isSetUp = false, lockedItemCount = 0))
        // Expired Plus: already set up or has synced locked items from another device -> still accessible.
        assertTrue(LockedFolderPolicy.canAccessVault(isPlus = false, isSetUp = true, lockedItemCount = 0))
        assertTrue(LockedFolderPolicy.canAccessVault(isPlus = false, isSetUp = false, lockedItemCount = 1))
        assertTrue(LockedFolderPolicy.canAccessVault(isPlus = false, isSetUp = true, lockedItemCount = 42))
        // Locking NEW items always requires Plus.
        assertFalse(LockedFolderPolicy.canLockNewItems(isPlus = false))
        assertTrue(LockedFolderPolicy.canLockNewItems(isPlus = true))
    }

    @Test
    fun autoLockRespectsGraceAndFailsClosedOnNegativeElapsed() {
        assertTrue(LockedFolderPolicy.shouldAutoLock(elapsedMs = 0L, graceMs = 0))
        assertTrue(LockedFolderPolicy.shouldAutoLock(elapsedMs = 1L, graceMs = 0))
        assertTrue(LockedFolderPolicy.shouldAutoLock(elapsedMs = -500L, graceMs = 5_000))
        assertFalse(LockedFolderPolicy.shouldAutoLock(elapsedMs = 0L, graceMs = 5_000))
        assertFalse(LockedFolderPolicy.shouldAutoLock(elapsedMs = 4_999L, graceMs = 5_000))
        assertTrue(LockedFolderPolicy.shouldAutoLock(elapsedMs = 5_000L, graceMs = 5_000))
        assertTrue(LockedFolderPolicy.shouldAutoLock(elapsedMs = 60_000L, graceMs = 15_000))
    }

    @Test
    fun windowSecureNeverDropsWhileAppLockIsOn() {
        assertFalse(LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled = false, lockedFolderUnlocked = false))
        assertTrue(LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled = false, lockedFolderUnlocked = true))
        assertTrue(LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled = true, lockedFolderUnlocked = false))
        assertTrue(LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled = true, lockedFolderUnlocked = true))
    }

    @Test
    fun autoLockLabelsCoverAllOptions() {
        assertEquals("Immediately", LockedFolderPolicy.autoLockLabel(0))
        assertEquals("After 5 seconds", LockedFolderPolicy.autoLockLabel(5_000))
        assertEquals("After 15 seconds", LockedFolderPolicy.autoLockLabel(15_000))
        assertEquals("After 1 minute", LockedFolderPolicy.autoLockLabel(60_000))
        assertEquals("After 5 minutes", LockedFolderPolicy.autoLockLabel(300_000))
        assertEquals("After 30 minutes", LockedFolderPolicy.autoLockLabel(1_800_000))
    }
}
