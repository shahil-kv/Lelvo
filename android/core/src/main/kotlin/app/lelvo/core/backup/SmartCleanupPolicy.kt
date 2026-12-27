package app.lelvo.core.backup

import kotlin.math.roundToInt

/**
 * Pure thresholds, bucket rules, duration formatting, and reclaim estimates for Smart Cleanup Studio.
 * Mirrors Swift `LelvoCore.SmartCleanupPolicy`.
 */
object SmartCleanupPolicy {
    /** Videos at least this long (seconds) count as large videos. */
    const val LARGE_VIDEO_SECONDS: Double = 90.0
    /** Videos at least this large (bytes) count as large videos. */
    const val LARGE_VIDEO_BYTES: Long = 50_000_000L
    /** Aesthetic quality ceiling below which non-utility photos count as low quality / blurry. */
    const val BLURRY_SCORE_CEILING: Double = -0.25
    /** Number of items shown per page before tapping "Show more". */
    const val PAGE_SIZE: Int = 40

    fun isLargeVideo(durationSeconds: Double, bytes: Long): Boolean {
        val safeDuration = durationSeconds.coerceAtLeast(0.0)
        val safeBytes = bytes.coerceAtLeast(0L)
        return safeDuration >= LARGE_VIDEO_SECONDS || safeBytes >= LARGE_VIDEO_BYTES
    }

    fun isBlurry(aestheticScore: Double?, isUtility: Boolean): Boolean {
        if (aestheticScore == null || isUtility) return false
        return aestheticScore < BLURRY_SCORE_CEILING
    }

    fun isScreenshotBucket(bucketName: String?): Boolean {
        val lower = bucketName?.trim()?.lowercase() ?: return false
        return lower == "screenshots" || lower == "screenshot"
    }

    /** Formats duration cleanly as `M:SS` or `H:MM:SS` for long recordings. */
    fun formatDuration(seconds: Double): String {
        val total = seconds.roundToInt().coerceAtLeast(0)
        val hours = total / 3600
        val mins = (total % 3600) / 60
        val secs = total % 60
        return if (hours > 0) {
            "%d:%02d:%02d".format(hours, mins, secs)
        } else {
            "%d:%02d".format(mins, secs)
        }
    }

    /**
     * Total estimated reclaimable bytes across Plus Smart Cleanup categories.
     * Once a Plus user completes the real Similar Photos scan, uses [similarExtraBytes] instead of [burstBytes].
     */
    fun estimatedReclaimBytes(
        screenshotsBytes: Long,
        largeVideosBytes: Long,
        blurryBytes: Long = 0L,
        burstBytes: Long,
        similarExtraBytes: Long,
        isPlus: Boolean,
        hasSimilarScan: Boolean,
    ): Long {
        val similarPart = if (isPlus && hasSimilarScan) similarExtraBytes.coerceAtLeast(0L) else burstBytes.coerceAtLeast(0L)
        return screenshotsBytes.coerceAtLeast(0L) +
            largeVideosBytes.coerceAtLeast(0L) +
            blurryBytes.coerceAtLeast(0L) +
            similarPart
    }
}
