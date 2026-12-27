import Foundation

/// Pure thresholds, bucket rules, duration formatting, and reclaim estimates for Smart Cleanup Studio.
/// Mirrored in Kotlin (`app.lelvo.core.backup.SmartCleanupPolicy`).
public enum SmartCleanupPolicy {
    /// Videos at least this long (seconds) count as large videos.
    public static let largeVideoSeconds: Double = 90
    /// Videos at least this large (bytes) count as large videos.
    public static let largeVideoBytes: Int64 = 50_000_000
    /// Aesthetic quality ceiling below which non-utility photos count as low quality / blurry.
    public static let blurryScoreCeiling: Double = -0.25
    /// Number of items shown per page before tapping "Show more".
    public static let pageSize: Int = 40

    public static func isLargeVideo(durationSeconds: Double, bytes: Int64) -> Bool {
        let safeDuration = max(0, durationSeconds)
        let safeBytes = max(0, bytes)
        return safeDuration >= largeVideoSeconds || safeBytes >= largeVideoBytes
    }

    public static func isBlurry(aestheticScore: Double?, isUtility: Bool) -> Bool {
        guard let score = aestheticScore, !isUtility else { return false }
        return score < blurryScoreCeiling
    }

    public static func isScreenshotBucket(_ bucketName: String) -> Bool {
        let lower = bucketName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "screenshots" || lower == "screenshot"
    }

    /// Formats duration cleanly as `M:SS` or `H:MM:SS` for long recordings.
    public static func formatDuration(seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    /// Total estimated reclaimable bytes across Plus Smart Cleanup categories.
    /// Once a Plus user completes the real Similar Photos scan, uses `similarExtraBytes` instead of the rough burst heuristic.
    public static func estimatedReclaimBytes(
        screenshotsBytes: Int64,
        largeVideosBytes: Int64,
        blurryBytes: Int64,
        burstBytes: Int64,
        similarExtraBytes: Int64,
        isPlus: Bool,
        hasSimilarScan: Bool
    ) -> Int64 {
        let similarPart: Int64 = (isPlus && hasSimilarScan) ? max(0, similarExtraBytes) : max(0, burstBytes)
        return max(0, screenshotsBytes) + max(0, largeVideosBytes) + max(0, blurryBytes) + similarPart
    }
}
