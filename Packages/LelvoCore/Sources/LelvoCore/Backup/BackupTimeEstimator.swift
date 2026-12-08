import Foundation

/// Estimates total remaining wall-clock time for an active backup run using photo counts and video durations already
/// known at scan time. Automatically reflects 2-lane parallelism, pacing, network speed, and Telegram throttling
/// without extra PhotoKit I/O.
public struct BackupTimeEstimator: Sendable {
    /// Minimum completed items before showing an overall estimate (unless `minimumElapsed` has passed with >= 1 item).
    public static let minimumCompleted = 5
    /// Minimum elapsed seconds before showing an estimate with fewer than `minimumCompleted` items.
    public static let minimumElapsed: TimeInterval = 20
    /// Above 90 minutes, photo backup ETAs are too volatile (mixed DNGs/videos) and demoralizing (Apple Photos / NN/g);
    /// callers hide the countdown and let the item count speak calmly.
    public static let maxDisplaySeconds: Int = 90 * 60
    /// Rolling window for recent throughput so a slow start (e.g. a batch of 20 MB DNGs) recovers quickly.
    private static let recentWindowCount = 20
    /// Default duration (seconds) assumed for a video whose duration metadata is missing.
    public static let fallbackVideoDuration: Double = 15
    /// Relative upload weight of 1 second of video compared to 1 photo (~30s video ≈ 10 photos).
    public static let videoWeightPerSecond: Double = 0.35

    private var startedAt: Date
    private var remainingPhotos: Int
    private var remainingVideos: Int
    private var remainingVideoSeconds: Double
    private var completedItems = 0
    private var completedUnits: Double = 0
    private var pausedSeconds: TimeInterval = 0
    private var recentCompletions: [(at: Date, units: Double)] = []

    public init(photos: Int, videos: Int, videoSeconds: Double, startedAt: Date = Date()) {
        self.startedAt = startedAt
        self.remainingPhotos = max(0, photos)
        self.remainingVideos = max(0, videos)
        self.remainingVideoSeconds = max(0, videoSeconds)
    }

    public var remainingItems: Int { remainingPhotos + remainingVideos }

    /// Remaining normalized work units (1 photo = 1.0, video = max(1.0, duration * 0.35)).
    public var remainingUnits: Double {
        let photoUnits = Double(remainingPhotos)
        let videoUnits = remainingVideos > 0
            ? max(Double(remainingVideos), remainingVideoSeconds * Self.videoWeightPerSecond)
            : 0
        return photoUnits + videoUnits
    }

    public mutating func addQueued(isVideo: Bool, videoDuration: Double?) {
        if isVideo {
            remainingVideos += 1
            remainingVideoSeconds += max(videoDuration ?? Self.fallbackVideoDuration, 1)
        } else {
            remainingPhotos += 1
        }
    }

    public mutating func recordCompletion(isVideo: Bool, videoDuration: Double?, uploaded: Bool, at now: Date = Date()) {
        let weight: Double
        if isVideo {
            let duration = max(videoDuration ?? Self.fallbackVideoDuration, 1)
            remainingVideos = max(0, remainingVideos - 1)
            remainingVideoSeconds = max(0, remainingVideoSeconds - duration)
            weight = max(1.0, duration * Self.videoWeightPerSecond)
        } else {
            remainingPhotos = max(0, remainingPhotos - 1)
            weight = 1.0
        }
        completedItems += 1
        // Duplicates/skips finish almost instantly; only count actual uploads toward throughput so skipped items
        // don't artificially inflate the estimated upload speed.
        if uploaded {
            completedUnits += weight
            recentCompletions.append((at: now, units: weight))
            if recentCompletions.count > Self.recentWindowCount {
                recentCompletions.removeFirst(recentCompletions.count - Self.recentWindowCount)
            }
        }
    }

    public mutating func recordPause(_ seconds: TimeInterval) {
        guard seconds > 0 else { return }
        pausedSeconds += seconds
    }

    /// Estimated seconds remaining for the entire run, or nil when not enough data yet or nothing remains.
    public func estimatedSecondsLeft(at now: Date, inFlightSecondsLeft: Int = 0) -> Int? {
        guard remainingItems > 0 else { return nil }
        let elapsed = max(0, now.timeIntervalSince(startedAt) - pausedSeconds)

        // If only 1–2 items remain and we already have a live per-file byte-rate ETA, use it directly.
        if remainingItems <= 2, inFlightSecondsLeft > 0, completedUnits == 0 {
            return inFlightSecondsLeft
        }

        let hasEnoughSignal = completedItems >= Self.minimumCompleted || (completedItems >= 1 && elapsed >= Self.minimumElapsed)
        guard hasEnoughSignal, completedUnits > 0, elapsed >= 2 else {
            return inFlightSecondsLeft > 0 && remainingItems <= 2 ? inFlightSecondsLeft : nil
        }

        let overallRate = completedUnits / elapsed
        let unitsPerSecond: Double
        if recentCompletions.count >= Self.minimumCompleted,
           let first = recentCompletions.first,
           let last = recentCompletions.last {
            let span = max(0, last.at.timeIntervalSince(first.at))
            let recentUnits = recentCompletions.dropFirst().reduce(0.0) { $0 + $1.units }
            if span >= 2, recentUnits > 0 {
                // Blend 70% recent window + 30% overall so the ETA smooths jitter while recovering fast after big DNGs.
                unitsPerSecond = (recentUnits / span) * 0.7 + overallRate * 0.3
            } else {
                unitsPerSecond = overallRate
            }
        } else {
            unitsPerSecond = overallRate
        }
        guard unitsPerSecond > 0 else { return nil }

        let estimate = Int((remainingUnits / unitsPerSecond).rounded(.up))
        return max(estimate, inFlightSecondsLeft)
    }

    /// Coarse, trustworthy human-readable label (e.g. "About 15 min left", "About 2 hr 30 min left").
    public static func format(_ seconds: Int) -> String {
        guard seconds > 0 else { return "Less than a minute left" }
        if seconds < 60 { return "Less than a minute left" }

        let totalMinutes = Int((Double(seconds) / 60.0).rounded())
        if totalMinutes < 15 {
            return "About \(max(1, totalMinutes)) min left"
        }
        if totalMinutes < 60 {
            let rounded = Int((Double(totalMinutes) / 5.0).rounded()) * 5
            if rounded >= 60 { return "About 1 hr left" }
            return "About \(rounded) min left"
        }
        if totalMinutes < 24 * 60 {
            let roundedQuarterHours = Int((Double(totalMinutes) / 15.0).rounded()) * 15
            if roundedQuarterHours >= 24 * 60 { return "More than a day left" }
            let hours = roundedQuarterHours / 60
            let mins = roundedQuarterHours % 60
            return mins == 0 ? "About \(hours) hr left" : "About \(hours) hr \(mins) min left"
        }
        return "More than a day left"
    }

    /// Compact ETA for tight rows and Live Activities (e.g. "~15m left", "~3h 45m left").
    public static func formatShort(_ seconds: Int) -> String {
        guard seconds > 0 else { return "<1m left" }
        if seconds < 60 { return "<1m left" }

        let totalMinutes = Int((Double(seconds) / 60.0).rounded())
        if totalMinutes < 15 {
            return "~\(max(1, totalMinutes))m left"
        }
        if totalMinutes < 60 {
            let rounded = Int((Double(totalMinutes) / 5.0).rounded()) * 5
            if rounded >= 60 { return "~1h left" }
            return "~\(rounded)m left"
        }
        if totalMinutes < 24 * 60 {
            let roundedQuarterHours = Int((Double(totalMinutes) / 15.0).rounded()) * 15
            if roundedQuarterHours >= 24 * 60 { return ">1 day left" }
            let hours = roundedQuarterHours / 60
            let mins = roundedQuarterHours % 60
            return mins == 0 ? "~\(hours)h left" : "~\(hours)h \(mins)m left"
        }
        return ">1 day left"
    }
}
