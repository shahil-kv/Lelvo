import Foundation

/// Decides when the gallery timeline should refresh during incremental updates (such as active backups).
public enum TimelineRefreshPolicy {
    /// Delay in seconds before running the next incremental refresh, or `nil` when the refresh should be
    /// deferred until backup stops or the timeline becomes visible again.
    public static func delay(
        elapsedSinceLastFinish: TimeInterval,
        lastDuration: TimeInterval,
        entryCount: Int,
        backupActive: Bool,
        timelineVisible: Bool,
        fullReload: Bool
    ) -> TimeInterval? {
        // Initial load or explicit full reload always runs promptly.
        if fullReload { return max(0.15, 1.5 - elapsedSinceLastFinish) }
        // While backup is uploading and the user isn't viewing the timeline (e.g. on the Backup tab or in the
        // background), defer re-merging large libraries until backup finishes or the user switches tabs.
        if backupActive && !timelineVisible { return nil }
        // Space refreshes based on how long the last refresh took so slow merges in large libraries never
        // loop back-to-back and saturate CPU/RAM.
        let minInterval: TimeInterval
        if backupActive {
            let base: TimeInterval = entryCount >= 5_000 ? 4.0 : 1.5
            minInterval = min(15.0, max(base, lastDuration * 4.0))
        } else {
            minInterval = min(5.0, max(1.5, lastDuration * 2.0))
        }
        return max(0.15, minInterval - elapsedSinceLastFinish)
    }
}
