import Foundation

/// Cross-platform Step 9 selective backup rules & quiet hours (Lelvo Plus).
/// Pure, deterministic, zero-IO policy evaluated before queueing a photo for upload.
public struct SelectiveBackupRules: Codable, Equatable, Sendable {
    public var skipScreenshots: Bool
    public var skipScreenRecordings: Bool
    public var skipMessagingFolders: Bool
    public var quietHoursEnabled: Bool
    /// Hour of day in 0...23 (local device time). Supports midnight wrap-around (e.g. 23 -> 7).
    public var quietStartHour: Int
    public var quietEndHour: Int

    public init(
        skipScreenshots: Bool = false,
        skipScreenRecordings: Bool = false,
        skipMessagingFolders: Bool = false,
        quietHoursEnabled: Bool = false,
        quietStartHour: Int = 23,
        quietEndHour: Int = 7
    ) {
        self.skipScreenshots = skipScreenshots
        self.skipScreenRecordings = skipScreenRecordings
        self.skipMessagingFolders = skipMessagingFolders
        self.quietHoursEnabled = quietHoursEnabled
        self.quietStartHour = max(0, min(23, quietStartHour))
        self.quietEndHour = max(0, min(23, quietEndHour))
    }

    public static let `default` = SelectiveBackupRules()

    private static let messagingTokens: Set<String> = [
        "whatsapp", "telegram", "signal", "messenger", "viber", "wechat", "line", "snapchat"
    ]

    /// Returns `true` if the item should be skipped based on Plus selective backup rules.
    /// When `isPlus` is false, selective rules never skip anything (Free default backs up all photos).
    public func shouldSkip(
        isPlus: Bool,
        isScreenshot: Bool,
        isScreenRecording: Bool,
        albumOrFolderNames: [String]
    ) -> Bool {
        guard isPlus else { return false }
        if skipScreenshots && isScreenshot { return true }
        if skipScreenRecordings && isScreenRecording { return true }
        if skipMessagingFolders {
            for name in albumOrFolderNames {
                let lower = name.lowercased()
                if Self.messagingTokens.contains(where: { lower.contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    /// Returns `true` when automatic background backup should pause for quiet hours at `hour` (0...23).
    public func isQuietHour(hour: Int, isPlus: Bool) -> Bool {
        guard isPlus, quietHoursEnabled else { return false }
        let h = ((hour % 24) + 24) % 24
        if quietStartHour == quietEndHour { return false }
        if quietStartHour < quietEndHour {
            return h >= quietStartHour && h < quietEndHour
        } else {
            // Wraps across midnight (e.g. 23 -> 7)
            return h >= quietStartHour || h < quietEndHour
        }
    }
}
