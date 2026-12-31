import Foundation

/// Why a whole backup run has to stop, as opposed to one file failing. Retrying the next file would fail the same way,
/// and a 40k queue would walk every item into Failed. The item that hit it goes back to waiting with no attempt used.
public enum RunStopCause: Equatable, Sendable {
    /// Telegram ended the session (signed out on another device, revoked, account deactivated).
    case sessionEnded
    /// The library channel can't be written to (deleted, left, no rights, banned).
    case channelUnavailable
    /// The device itself is out of space while exporting or encrypting a file.
    case deviceStorageFull
    /// The cloud the library lives in is full (Google Drive `storageQuotaExceeded`). Every photo stays on the device.
    case storageFull

    /// The words for a library in `kind`: each provider gets its own wording, never leaking another provider's name.
    public func message(for kind: StorageKind?) -> String {
        let words = StorageWords(kind: kind)
        switch (self, kind) {
        case (.sessionEnded, .telegram?):
            return "Telegram ended this session. Wait a few minutes before signing in again, avoid switching VPNs while signing in, and turn on Two-Step Verification in Telegram. Your backed-up photos stay safe in your Telegram library."
        case (.sessionEnded, .drive?):
            return "Lelvo no longer has access to your Google Drive. Sign in to Google again. Your photos and the waiting list are kept."
        case (.sessionEnded, .dropbox?):
            return "Lelvo no longer has access to your Dropbox. Sign in to Dropbox again. Your photos and the waiting list are kept."
        case (.sessionEnded, .onedrive?):
            return "Lelvo no longer has access to your OneDrive. Sign in to OneDrive again. Your photos and the waiting list are kept."
        case (.sessionEnded, .s3?):
            return "Your S3 server rejected the saved keys. Update your S3 credentials in Settings to keep backing up."
        case (.sessionEnded, .webdav?):
            return "Your WebDAV server rejected the saved login. Update your server credentials in Settings to keep backing up."
        case (.sessionEnded, .lelvoCloud?), (.sessionEnded, nil):
            return "Lelvo no longer has access to \(words.yourPlace). Sign in again. Your photos and the waiting list are kept."
        case (.channelUnavailable, .telegram?):
            return "Lelvo can't write to your Telegram library channel. Check that you are still in it and can post, then back up again."
        case (.channelUnavailable, .drive?):
            return "Lelvo can't add to your Google Drive library. If its folder is in Drive's trash, restore it from there, then back up again."
        case (.channelUnavailable, .dropbox?):
            return "Lelvo can't add to your Dropbox library. Check that the folder in Apps/Lelvo is still there, then back up again."
        case (.channelUnavailable, .onedrive?):
            return "Lelvo can't add to your OneDrive library. Check that the folder in Apps/Lelvo is still there, then back up again."
        case (.channelUnavailable, .s3?):
            return "Lelvo can't write to your S3 bucket. Check that the bucket exists and your keys have write access, then back up again."
        case (.channelUnavailable, .webdav?):
            return "Lelvo can't write to your WebDAV folder. Check that the server is reachable and writable, then back up again."
        case (.channelUnavailable, .lelvoCloud?), (.channelUnavailable, nil):
            return "Lelvo can't write to \(words.yourLibrary). Check your library settings, then back up again."
        case (.deviceStorageFull, _):
            return "This device is out of storage. Free some space, then back up again. Nothing was lost."
        case (.storageFull, .drive?):
            return "Your Google Drive is full. Free up space there or get more storage, then back up again. Every photo stays on this device."
        case (.storageFull, .dropbox?):
            return "Your Dropbox is full. Free up space there or get more storage, then back up again. Every photo stays on this device."
        case (.storageFull, .onedrive?):
            return "Your OneDrive is full. Free up space there or get more storage, then back up again. Every photo stays on this device."
        case (.storageFull, .s3?):
            return "Your S3 storage quota is full. Free up space or adjust bucket limits, then back up again. Every photo stays on this device."
        case (.storageFull, .webdav?):
            return "Your WebDAV server is out of space. Free up space there, then back up again. Every photo stays on this device."
        case (.storageFull, .telegram?), (.storageFull, .lelvoCloud?), (.storageFull, nil):
            return "\(words.YourLibrary) is full. Free up space there or get more storage, then back up again. Every photo stays on this device."
        }
    }

    public func actionLabel(for kind: StorageKind?) -> String? {
        switch (self, kind) {
        case (.sessionEnded, .drive?): return "Sign in to Google again"
        case (.sessionEnded, .dropbox?): return "Sign in to Dropbox again"
        case (.sessionEnded, .onedrive?): return "Sign in to OneDrive again"
        case (.sessionEnded, .s3?), (.sessionEnded, .webdav?): return "Update server settings"
        case (.sessionEnded, _): return "Sign in again"
        case (.channelUnavailable, .drive?), (.channelUnavailable, .dropbox?), (.channelUnavailable, .onedrive?),
             (.channelUnavailable, .s3?), (.channelUnavailable, .webdav?): return nil
        case (.channelUnavailable, _): return "Open library settings"
        case (.deviceStorageFull, _), (.storageFull, _): return nil
        }
    }

    public var message: String { message(for: .telegram) }

    /// Primary follow-up button for the Backup stopped card (I9). Nil when the user acts outside the app.
    public var actionLabel: String? { actionLabel(for: .telegram) }
}

public enum RunStopClassifier {
    /// Telegram errors that apply to every file, not just the one that was sent. Kept to messages that name the session
    /// or the channel: an unknown error stays a per-file failure.
    public static func cause(code: Int, message: String) -> RunStopCause? {
        let upper = message.uppercased()
        let channel = ["CHAT_WRITE_FORBIDDEN", "CHANNEL_PRIVATE", "CHAT_ADMIN_REQUIRED", "USER_BANNED_IN_CHANNEL",
                       "CHAT_RESTRICTED", "CHANNEL_INVALID"]
        if channel.contains(where: { upper.contains($0) }) { return .channelUnavailable }
        let session = ["SESSION_REVOKED", "AUTH_KEY_UNREGISTERED", "AUTH_KEY_INVALID", "USER_DEACTIVATED", "SESSION_EXPIRED"]
        if code == 401 || session.contains(where: { upper.contains($0) }) { return .sessionEnded }
        return nil
    }

    /// The reason on a file that alone doesn't fit while the device still has room.
    public static let fileDoesNotFitMessage = "Not enough space for this file."

    /// Out of space: the whole run stops only when the device is nearly full (`freeBytes` under `margin`); otherwise only
    /// that file fails, for good, so one huge file never blocks every photo behind it (I20). Unknown free space counts
    /// as room left.
    public static func diskFullStopsRun(freeBytes: Int64?, margin: Int64) -> Bool {
        guard let freeBytes else { return false }
        return freeBytes < margin
    }

    /// `NSFileWriteOutOfSpaceError` (Cocoa 640) or `ENOSPC` (POSIX 28), also when wrapped as an underlying error.
    public static func isDiskFull(domain: String, code: Int) -> Bool {
        (domain == "NSCocoaErrorDomain" && code == 640) || (domain == "NSPOSIXErrorDomain" && code == 28)
    }
}
