import Foundation

/// Pure access, auto-lock, and window-privacy rules for Locked Folder and full App Lock.
/// Shared across iOS and macOS and mirrored in Kotlin (`app.lelvo.core.support.LockedFolderPolicy`).
public enum LockedFolderPolicy {
    /// Ente-compatible auto-lock grace options in milliseconds (`0` = lock immediately).
    public static let autoLockOptionsMs: [Int] = [0, 5_000, 15_000, 60_000, 300_000, 1_800_000]

    public static let defaultAutoLockMs: Int = 5_000

    /// Expiration Promise: anyone who already set up Locked Folder or still has locked items can ALWAYS
    /// unlock, view, unhide, and export them even after Lelvo Plus expires. Plus only gates first-time
    /// setup and locking new items.
    public static func canAccessVault(isPlus: Bool, isSetUp: Bool, lockedItemCount: Int) -> Bool {
        isPlus || isSetUp || lockedItemCount > 0
    }

    /// Locking *new* items into Locked Folder requires an active Lelvo Plus subscription.
    public static func canLockNewItems(isPlus: Bool) -> Bool {
        isPlus
    }

    /// True when the background grace has expired (or monotonic uptime went backwards -> fail closed).
    public static func shouldAutoLock(elapsedMs: Int64, graceMs: Int) -> Bool {
        if graceMs <= 0 { return true }
        if elapsedMs < 0 { return true }
        return elapsedMs >= Int64(graceMs)
    }

    /// True when the platform window must keep screenshot / app-switcher protection active.
    /// Leaving Locked Folder must never strip privacy protection while full App Lock is still on.
    public static func shouldKeepWindowSecure(appLockEnabled: Bool, lockedFolderUnlocked: Bool) -> Bool {
        appLockEnabled || lockedFolderUnlocked
    }

    /// Plain-English label for an auto-lock timeout in milliseconds.
    public static func autoLockLabel(ms: Int) -> String {
        switch ms {
        case ...0: return "Immediately"
        case 5_000: return "After 5 seconds"
        case 15_000: return "After 15 seconds"
        case 60_000: return "After 1 minute"
        case 300_000: return "After 5 minutes"
        case 1_800_000: return "After 30 minutes"
        default:
            let seconds = max(1, ms / 1000)
            return seconds == 1 ? "After 1 second" : "After \(seconds) seconds"
        }
    }
}
