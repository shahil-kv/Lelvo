import Testing
@testable import LelvoCore

@Suite("SmartCleanupPolicy")
struct SmartCleanupPolicyTests {
    @Test func largeVideoMatchesDurationOrBytesThreshold() {
        #expect(!SmartCleanupPolicy.isLargeVideo(durationSeconds: 89.9, bytes: 49_999_999))
        #expect(SmartCleanupPolicy.isLargeVideo(durationSeconds: 90.0, bytes: 1_000_000))
        #expect(SmartCleanupPolicy.isLargeVideo(durationSeconds: 5.0, bytes: 50_000_000))
        #expect(!SmartCleanupPolicy.isLargeVideo(durationSeconds: -10, bytes: -1))
    }

    @Test func blurryExcludesUtilityDocumentsAndRespectsCeiling() {
        #expect(SmartCleanupPolicy.isBlurry(aestheticScore: -0.26, isUtility: false))
        #expect(!SmartCleanupPolicy.isBlurry(aestheticScore: -0.25, isUtility: false))
        #expect(!SmartCleanupPolicy.isBlurry(aestheticScore: -0.90, isUtility: true))
        #expect(!SmartCleanupPolicy.isBlurry(aestheticScore: nil, isUtility: false))
    }

    @Test func screenshotBucketMatchesCommonOemNames() {
        #expect(SmartCleanupPolicy.isScreenshotBucket("Screenshots"))
        #expect(SmartCleanupPolicy.isScreenshotBucket("screenshot"))
        #expect(SmartCleanupPolicy.isScreenshotBucket("  SCREENSHOTS  "))
        #expect(!SmartCleanupPolicy.isScreenshotBucket("Camera"))
    }

    @Test func formatDurationHandlesMinutesAndHours() {
        #expect(SmartCleanupPolicy.formatDuration(seconds: 0) == "0:00")
        #expect(SmartCleanupPolicy.formatDuration(seconds: 95) == "1:35")
        #expect(SmartCleanupPolicy.formatDuration(seconds: 3665) == "1:01:05")
        #expect(SmartCleanupPolicy.formatDuration(seconds: -5) == "0:00")
    }

    @Test func estimatedReclaimBytesSwitchesFromBurstHeuristicToRealSimilarAfterScan() {
        let free = SmartCleanupPolicy.estimatedReclaimBytes(
            screenshotsBytes: 100,
            largeVideosBytes: 200,
            blurryBytes: 50,
            burstBytes: 500,
            similarExtraBytes: 300,
            isPlus: false,
            hasSimilarScan: true
        )
        #expect(free == 850)

        let plusBeforeScan = SmartCleanupPolicy.estimatedReclaimBytes(
            screenshotsBytes: 100,
            largeVideosBytes: 200,
            blurryBytes: 50,
            burstBytes: 500,
            similarExtraBytes: 0,
            isPlus: true,
            hasSimilarScan: false
        )
        #expect(plusBeforeScan == 850)

        let plusAfterScan = SmartCleanupPolicy.estimatedReclaimBytes(
            screenshotsBytes: 100,
            largeVideosBytes: 200,
            blurryBytes: 50,
            burstBytes: 500,
            similarExtraBytes: 300,
            isPlus: true,
            hasSimilarScan: true
        )
        #expect(plusAfterScan == 650)
    }
}
