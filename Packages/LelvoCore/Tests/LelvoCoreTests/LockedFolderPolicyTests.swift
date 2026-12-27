import Testing
@testable import LelvoCore

@Suite("LockedFolderPolicy")
struct LockedFolderPolicyTests {
    @Test func expirationPromiseAlwaysAllowsExistingVaultAccess() {
        #expect(!LockedFolderPolicy.canAccessVault(isPlus: false, isSetUp: false, lockedItemCount: 0))
        #expect(LockedFolderPolicy.canAccessVault(isPlus: true, isSetUp: false, lockedItemCount: 0))
        // Expired Plus: already set up or has synced locked items from another device -> still accessible.
        #expect(LockedFolderPolicy.canAccessVault(isPlus: false, isSetUp: true, lockedItemCount: 0))
        #expect(LockedFolderPolicy.canAccessVault(isPlus: false, isSetUp: false, lockedItemCount: 1))
        #expect(LockedFolderPolicy.canAccessVault(isPlus: false, isSetUp: true, lockedItemCount: 42))
        // Locking NEW items always requires Plus.
        #expect(!LockedFolderPolicy.canLockNewItems(isPlus: false))
        #expect(LockedFolderPolicy.canLockNewItems(isPlus: true))
    }

    @Test func autoLockRespectsGraceAndFailsClosedOnNegativeElapsed() {
        #expect(LockedFolderPolicy.shouldAutoLock(elapsedMs: 0, graceMs: 0))
        #expect(LockedFolderPolicy.shouldAutoLock(elapsedMs: 1, graceMs: 0))
        #expect(LockedFolderPolicy.shouldAutoLock(elapsedMs: -500, graceMs: 5_000))
        #expect(!LockedFolderPolicy.shouldAutoLock(elapsedMs: 0, graceMs: 5_000))
        #expect(!LockedFolderPolicy.shouldAutoLock(elapsedMs: 4_999, graceMs: 5_000))
        #expect(LockedFolderPolicy.shouldAutoLock(elapsedMs: 5_000, graceMs: 5_000))
        #expect(LockedFolderPolicy.shouldAutoLock(elapsedMs: 60_000, graceMs: 15_000))
    }

    @Test func windowSecureNeverDropsWhileAppLockIsOn() {
        #expect(!LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled: false, lockedFolderUnlocked: false))
        #expect(LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled: false, lockedFolderUnlocked: true))
        #expect(LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled: true, lockedFolderUnlocked: false))
        #expect(LockedFolderPolicy.shouldKeepWindowSecure(appLockEnabled: true, lockedFolderUnlocked: true))
    }

    @Test func autoLockLabelsCoverAllOptions() {
        #expect(LockedFolderPolicy.autoLockLabel(ms: 0) == "Immediately")
        #expect(LockedFolderPolicy.autoLockLabel(ms: 5_000) == "After 5 seconds")
        #expect(LockedFolderPolicy.autoLockLabel(ms: 15_000) == "After 15 seconds")
        #expect(LockedFolderPolicy.autoLockLabel(ms: 60_000) == "After 1 minute")
        #expect(LockedFolderPolicy.autoLockLabel(ms: 300_000) == "After 5 minutes")
        #expect(LockedFolderPolicy.autoLockLabel(ms: 1_800_000) == "After 30 minutes")
    }
}
