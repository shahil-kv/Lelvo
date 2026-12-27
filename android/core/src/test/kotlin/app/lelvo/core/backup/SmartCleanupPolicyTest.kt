package app.lelvo.core.backup

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SmartCleanupPolicyTest {
    @Test
    fun largeVideoMatchesDurationOrBytesThreshold() {
        assertFalse(SmartCleanupPolicy.isLargeVideo(durationSeconds = 89.9, bytes = 49_999_999L))
        assertTrue(SmartCleanupPolicy.isLargeVideo(durationSeconds = 90.0, bytes = 1_000_000L))
        assertTrue(SmartCleanupPolicy.isLargeVideo(durationSeconds = 5.0, bytes = 50_000_000L))
        assertFalse(SmartCleanupPolicy.isLargeVideo(durationSeconds = -10.0, bytes = -1L))
    }

    @Test
    fun blurryExcludesUtilityDocumentsAndRespectsCeiling() {
        assertTrue(SmartCleanupPolicy.isBlurry(aestheticScore = -0.26, isUtility = false))
        assertFalse(SmartCleanupPolicy.isBlurry(aestheticScore = -0.25, isUtility = false))
        assertFalse(SmartCleanupPolicy.isBlurry(aestheticScore = -0.90, isUtility = true))
        assertFalse(SmartCleanupPolicy.isBlurry(aestheticScore = null, isUtility = false))
    }

    @Test
    fun screenshotBucketMatchesCommonOemNames() {
        assertTrue(SmartCleanupPolicy.isScreenshotBucket("Screenshots"))
        assertTrue(SmartCleanupPolicy.isScreenshotBucket("screenshot"))
        assertTrue(SmartCleanupPolicy.isScreenshotBucket("  SCREENSHOTS  "))
        assertFalse(SmartCleanupPolicy.isScreenshotBucket("Camera"))
    }

    @Test
    fun formatDurationHandlesMinutesAndHours() {
        assertEquals("0:00", SmartCleanupPolicy.formatDuration(0.0))
        assertEquals("1:35", SmartCleanupPolicy.formatDuration(95.0))
        assertEquals("1:01:05", SmartCleanupPolicy.formatDuration(3665.0))
        assertEquals("0:00", SmartCleanupPolicy.formatDuration(-5.0))
    }

    @Test
    fun estimatedReclaimBytesSwitchesFromBurstHeuristicToRealSimilarAfterScan() {
        val free = SmartCleanupPolicy.estimatedReclaimBytes(
            screenshotsBytes = 100L,
            largeVideosBytes = 200L,
            blurryBytes = 50L,
            burstBytes = 500L,
            similarExtraBytes = 300L,
            isPlus = false,
            hasSimilarScan = true,
        )
        assertEquals(850L, free)

        val plusBeforeScan = SmartCleanupPolicy.estimatedReclaimBytes(
            screenshotsBytes = 100L,
            largeVideosBytes = 200L,
            blurryBytes = 50L,
            burstBytes = 500L,
            similarExtraBytes = 0L,
            isPlus = true,
            hasSimilarScan = false,
        )
        assertEquals(850L, plusBeforeScan)

        val plusAfterScan = SmartCleanupPolicy.estimatedReclaimBytes(
            screenshotsBytes = 100L,
            largeVideosBytes = 200L,
            blurryBytes = 50L,
            burstBytes = 500L,
            similarExtraBytes = 300L,
            isPlus = true,
            hasSimilarScan = true,
        )
        assertEquals(650L, plusAfterScan)
    }
}
