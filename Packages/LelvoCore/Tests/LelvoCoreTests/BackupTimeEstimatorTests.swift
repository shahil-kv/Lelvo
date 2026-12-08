import Foundation
import Testing
@testable import LelvoCore

struct BackupTimeEstimatorTests {
    @Test func waitsForEnoughSignalBeforeEstimating() {
        let start = Date(timeIntervalSince1970: 1_000)
        var est = BackupTimeEstimator(photos: 100, videos: 0, videoSeconds: 0, startedAt: start)

        #expect(est.estimatedSecondsLeft(at: start.addingTimeInterval(2)) == nil)

        est.recordCompletion(isVideo: false, videoDuration: nil, uploaded: true)
        #expect(est.estimatedSecondsLeft(at: start.addingTimeInterval(5)) == nil)

        // After 20s with at least 1 upload, we can estimate.
        let eta = est.estimatedSecondsLeft(at: start.addingTimeInterval(20))
        #expect(eta != nil)
        #expect(eta! >= 1_900 && eta! <= 2_100)
    }

    @Test func estimatesMixedPhotosAndVideosUsingDurationWeight() {
        let start = Date(timeIntervalSince1970: 1_000)
        var est = BackupTimeEstimator(photos: 10, videos: 2, videoSeconds: 60, startedAt: start)

        // Complete 5 photos in 10 seconds => 0.5 units/sec.
        for i in 1...5 {
            est.recordCompletion(isVideo: false, videoDuration: nil, uploaded: true, at: start.addingTimeInterval(Double(i * 2)))
        }
        // Remaining: 5 photos (5 units) + 60s video (21 units) = 26 units => 52 seconds.
        let eta = est.estimatedSecondsLeft(at: start.addingTimeInterval(10))
        #expect(eta == 52)
    }

    @Test func neverEstimatesShorterThanActiveInFlightFile() {
        let start = Date(timeIntervalSince1970: 1_000)
        var est = BackupTimeEstimator(photos: 6, videos: 1, videoSeconds: 10, startedAt: start)
        for i in 1...5 {
            est.recordCompletion(isVideo: false, videoDuration: nil, uploaded: true, at: start.addingTimeInterval(Double(i)))
        }
        let eta = est.estimatedSecondsLeft(at: start.addingTimeInterval(5), inFlightSecondsLeft: 180)
        #expect(eta == 180)
    }

    @Test func recoversQuicklyAfterSlowEarlyDngs() {
        let start = Date(timeIntervalSince1970: 1_000)
        var est = BackupTimeEstimator(photos: 100, videos: 0, videoSeconds: 0, startedAt: start)
        // First 5 items are slow 20 MB DNGs (20 s each = 100 s total).
        for i in 1...5 {
            est.recordCompletion(isVideo: false, videoDuration: nil, uploaded: true, at: start.addingTimeInterval(Double(i * 20)))
        }
        // Next 20 items are fast JPEGs (1 s each = 20 s total).
        for i in 1...20 {
            est.recordCompletion(isVideo: false, videoDuration: nil, uploaded: true, at: start.addingTimeInterval(100 + Double(i)))
        }
        // Overall rate is 25/120 = 0.21 u/s (would predict ~360 s), while recent rate is ~1 u/s.
        // Blended 70/30 rate should predict well under 150 s for the remaining 75 photos.
        let eta = est.estimatedSecondsLeft(at: start.addingTimeInterval(120))
        #expect(eta != nil && eta! < 150)
    }

    @Test func formatsCoarselyForTrustworthyDisplay() {
        #expect(BackupTimeEstimator.format(25) == "Less than a minute left")
        #expect(BackupTimeEstimator.format(7 * 60) == "About 7 min left")
        #expect(BackupTimeEstimator.format(23 * 60) == "About 25 min left")
        #expect(BackupTimeEstimator.format(59 * 60) == "About 1 hr left")
        #expect(BackupTimeEstimator.format(2 * 3600 + 20 * 60) == "About 2 hr 15 min left")
        #expect(BackupTimeEstimator.format(3 * 3600 + 2 * 60) == "About 3 hr left")
        #expect(BackupTimeEstimator.format(26 * 3600) == "More than a day left")
    }

    @Test func formatsCompactEtaForTightRowsAndDynamicIsland() {
        #expect(BackupTimeEstimator.formatShort(25) == "<1m left")
        #expect(BackupTimeEstimator.formatShort(7 * 60) == "~7m left")
        #expect(BackupTimeEstimator.formatShort(23 * 60) == "~25m left")
        #expect(BackupTimeEstimator.formatShort(59 * 60) == "~1h left")
        #expect(BackupTimeEstimator.formatShort(3 * 3600 + 44 * 60) == "~3h 45m left")
        #expect(BackupTimeEstimator.formatShort(3 * 3600 + 2 * 60) == "~3h left")
        #expect(BackupTimeEstimator.formatShort(26 * 3600) == ">1 day left")
    }
}
