package app.lelvo.core.backup

import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.support.StorageWords

/**
 * Why a whole backup run has to stop, as opposed to one file failing (iOS `RunStopCause`). Retrying the next file would
 * fail the same way, and a 40k queue would walk every item into Failed. The item that hit it goes back to waiting with no
 * attempt used.
 */
enum class RunStopCause(val message: String, val actionLabel: String?) {
    /** Storage provider ended the session (signed out on another device, revoked, account deactivated). */
    SessionEnded(
        "Telegram ended this session. Wait a few minutes before signing in again, avoid switching VPNs while signing in, and turn on Two-Step Verification in Telegram. Your backed-up photos stay safe in your Telegram library.",
        "Sign in again",
    ),

    /** The library destination can't be written to (deleted, left, no rights, banned). */
    ChannelUnavailable("Lelvo can't write to your Telegram library channel. Check that you are still in it and can post, then back up again.", "Open library settings"),

    /** The device itself is out of space while reading or encrypting a file. */
    DeviceStorageFull("This device is out of storage. Free some space, then back up again. Nothing was lost.", null),

    /** The cloud storage account is full (Google Drive quota exceeded). Nothing on this device is touched. */
    StorageFull("Your cloud storage is full. Free up space there, then back up again. Nothing on this device was touched.", null);

    /** Provider-aware wording so a Drive or Lelvo Cloud library never reads "Telegram". */
    fun message(kind: StorageKind?): String {
        val words = StorageWords(kind)
        return when (this) {
            SessionEnded -> when (kind) {
                StorageKind.Telegram -> message
                StorageKind.OwnCloud -> "Lelvo no longer has access to your Google Drive. Sign in to Google again. Your photos and the waiting list are kept."
                StorageKind.S3 -> "Your S3 credentials were rejected. Check your keys in Settings and back up again. Your photos and the waiting list are kept."
                StorageKind.WebDAV -> "Your server rejected the login. Check your server username and password in Settings, then back up again."
                StorageKind.LelvoCloud, null -> "Lelvo no longer has access to ${words.yourPlace}. Sign in again. Your photos and the waiting list are kept."
            }
            ChannelUnavailable -> when (kind) {
                StorageKind.Telegram -> message
                StorageKind.OwnCloud -> "Lelvo can't add to your Google Drive library. If its folder is in Drive's trash, restore it from there, then back up again."
                StorageKind.S3 -> "Lelvo can't reach your S3 bucket. Check the bucket name and permissions in Settings, then back up again."
                StorageKind.WebDAV -> "Lelvo can't reach your server folder. Check your server address and connection, then back up again."
                StorageKind.LelvoCloud, null -> "Lelvo can't write to ${words.yourLibrary}. Check your library settings, then back up again."
            }
            DeviceStorageFull -> message
            StorageFull -> when (kind) {
                StorageKind.OwnCloud -> "Your Google Drive is full. Free up space there or get more storage, then back up again. Every photo stays on this device."
                StorageKind.Telegram, StorageKind.S3, StorageKind.WebDAV, StorageKind.LelvoCloud, null ->
                    "${words.YourLibrary} is full. Free up space there or get more storage, then back up again. Every photo stays on this device."
            }
        }
    }

    fun actionLabel(kind: StorageKind?): String? = when (this) {
        SessionEnded -> if (kind == StorageKind.OwnCloud) "Sign in to Google again" else "Sign in again"
        ChannelUnavailable -> if (kind == StorageKind.OwnCloud) null else "Open library settings"
        DeviceStorageFull, StorageFull -> null
    }
}

object RunStopClassifier {
    private val channel = listOf(
        "CHAT_WRITE_FORBIDDEN", "CHANNEL_PRIVATE", "CHAT_ADMIN_REQUIRED", "USER_BANNED_IN_CHANNEL", "CHAT_RESTRICTED", "CHANNEL_INVALID",
    )
    private val session = listOf("SESSION_REVOKED", "AUTH_KEY_UNREGISTERED", "AUTH_KEY_INVALID", "USER_DEACTIVATED", "SESSION_EXPIRED")

    /** Telegram errors that apply to every file. An unknown error stays a per-file failure. */
    fun cause(code: Int, message: String): RunStopCause? {
        val upper = message.uppercase()
        if (channel.any { upper.contains(it) }) return RunStopCause.ChannelUnavailable
        if (code == 401 || session.any { upper.contains(it) }) return RunStopCause.SessionEnded
        return null
    }

    /** The reason on a file that alone doesn't fit while the device still has room (iOS `fileDoesNotFitMessage`). */
    const val FILE_DOES_NOT_FIT = "Not enough space for this file."

    /**
     * Out of space: the whole run stops only when the device is nearly full ([freeBytes] under [margin]); otherwise only
     * that file fails, for good, so one huge file never blocks every photo behind it (I20, the iPhone rule). Unknown
     * free space counts as room left.
     */
    fun diskFullStopsRun(freeBytes: Long?, margin: Long): Boolean = freeBytes != null && freeBytes < margin

    /** POSIX `ENOSPC`. */
    const val ENOSPC = 28

    /** `ErrnoException.errno == ENOSPC`, or the JVM's text for it ("No space left on device"). */
    fun isDiskFull(errno: Int?, message: String?): Boolean =
        errno == ENOSPC || message?.contains("No space left on device", ignoreCase = true) == true ||
            message?.contains("ENOSPC") == true
}
