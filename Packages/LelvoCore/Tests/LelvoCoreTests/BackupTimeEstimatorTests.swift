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

        // After 15s with at least 1 upload, we can estimate.
        let eta = est.estimatedSecondsLeft(at: start.addingTimeInterval(15))
        #expect(eta != nil)
        #expect(eta! >= 1_400 && eta! <= 1_550)
    }

    @Test func estimatesMixedPhotosAndVideosUsingDurationWeight() {
        let start = Date(timeIntervalSince1970: 1_000)
        var est = BackupTimeEstimator(photos: 10, videos: 2, videoSeconds: 60, startedAt: start)

        // Complete 3 photos in 6 seconds => 0.5 units/sec.
        for _ in 0..<3 {
            est.recordCompletion(isVideo: false, videoDuration: nil, uploaded: true)
        }
        // Remaining: 7 photos (7 units) + 60s video (21 units) = 28 units => 56 seconds.
        let eta = est.estimatedSecondsLeft(at: start.addingTimeInterval(6))
        #expect(eta == 56)
    }

    @Test func neverEstimatesShorterThanActiveInFlightFile() {
        let start = Date(timeIntervalSince1970: 1_000)
        var est = BackupTimeEstimator(photos: 4, videos: 1, videoSeconds: 10, startedAt: start)
        for _ in 0..<3 {
            est.recordCompletion(isVideo: false, videoDuration: nil, uploaded: true)
        }
        let eta = est.estimatedSecondsLeft(at: start.addingTimeInterval(3), inFlightSecondsLeft: 180)
        #expect(eta == 180)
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
