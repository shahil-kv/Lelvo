import Foundation

/// Where a backup run came from.
public enum RunSource: String, Codable, Sendable { case app, continued, refresh, processing, shortcut }

/// One finished backup run. Counts only: no names, ids or places.
public struct RunRecord: Codable, Equatable, Sendable {
    public var source: RunSource
    public var startedAt: Date
    public var seconds: Double
    /// Items Telegram confirmed in this run.
    public var uploaded: Int
    /// Items still waiting when it ended.
    public var remaining: Int
    /// Why it ended, when not on its own. Optional, so records saved before it existed still decode.
    public var stop: String?

    public init(source: RunSource, startedAt: Date, seconds: Double, uploaded: Int, remaining: Int, stop: String? = nil) {
        self.source = source
        self.startedAt = startedAt
        self.seconds = seconds
        self.uploaded = uploaded
        self.remaining = remaining
        self.stop = stop
    }
}

/// What Settings shows for the Camera automation.
public enum AutomationHealth: Equatable, Sendable {
    case notSetUp
    case working(lastRun: Date)
    case seemsOff(lastRun: Date)
}

/// What overnight runs uploaded, added up so one morning notification covers the whole night.
public struct NightTotals: Codable, Equatable, Sendable {
    public var photos = 0
    public var videos = 0
    public init(photos: Int = 0, videos: Int = 0) { self.photos = photos; self.videos = videos }
    public var isEmpty: Bool { photos + videos == 0 }
    public mutating func add(uploaded: Int, videos v: Int) {
        videos += v
        photos += max(uploaded - v, 0)
    }
}

/// iOS's Background App Refresh setting for Lelvo (`UIApplication.backgroundRefreshStatus`), without UIKit.
public enum BackgroundRefresh: Sendable { case available, denied, restricted }

/// Why backups won't run while Lelvo is closed, shown on the Backup tab (EDGE_CASES P1; Immich and Ente document the
/// same requirement, and users without it get no background backup and no explanation).
public enum BackgroundRefreshNotice: Equatable, Sendable {
    /// Off for Lelvo, or for every app: the user can turn it on in Settings.
    case turnOn
    /// Blocked by Screen Time or a profile: the user can't change it here.
    case restricted
}

public enum BackgroundRuns {
    /// Only when automatic backup is on: without it nothing would run in the background anyway.
    public static func backgroundRefreshNotice(autoBackup: Bool, refresh: BackgroundRefresh) -> BackgroundRefreshNotice? {
        guard autoBackup else { return nil }
        switch refresh {
        case .available: return nil
        case .denied: return .turnOn
        case .restricted: return .restricted
        }
    }

    /// The stop text for a run whose process ended before it could write its own record.
    public static let killed = "ended with the process"

    /// A run's mark while it is going: `"source:startedAt"` (seconds since 1970).
    public static func mark(_ source: RunSource, startedAt: Date) -> String {
        "\(source.rawValue):\(Int64(startedAt.timeIntervalSince1970))"
    }

    /// Marks still set when a new process starts. A run clears its mark when it ends, so one left behind means iOS
    /// (expiry, memory) or a force quit ended the process mid-run. A damaged mark is dropped. Oldest first.
    public static func killedRuns(marks: [String]) -> [RunRecord] {
        marks.compactMap { mark -> RunRecord? in
            let parts = mark.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let source = RunSource(rawValue: parts[0]), let t = Int64(parts[1]) else { return nil }
            return RunRecord(source: source, startedAt: Date(timeIntervalSince1970: TimeInterval(t)),
                             seconds: 0, uploaded: 0, remaining: 0, stop: killed)
        }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Keeps the newest `limit` records.
    public static func appending(_ r: RunRecord, to list: [RunRecord], limit: Int = 200) -> [RunRecord] {
        let all = list + [r]
        return all.count > limit ? Array(all.suffix(limit)) : all
    }

    /// notSetUp: no `.shortcut` run ever. working: the last one is recent, or no photo was taken since it.
    /// seemsOff: otherwise.
    public static func automationHealth(_ list: [RunRecord], newestPhotoDate: Date?, now: Date,
                                        staleAfter: TimeInterval = 7 * 86_400) -> AutomationHealth {
        guard let last = list.filter({ $0.source == .shortcut }).map(\.startedAt).max() else { return .notSetUp }
        if now.timeIntervalSince(last) <= staleAfter { return .working(lastRun: last) }
        if let newest = newestPhotoDate, newest > last { return .seemsOff(lastRun: last) }
        return .working(lastRun: last)
    }

    /// Stuck reminder: nil if nothing is waiting. Otherwise the date the next reminder may fire: 2 days after the
    /// last upload, then 4, then 8 (and 8 after that). `remindersSent` resets to 0 after any run that uploaded.
    public static func nextReminder(lastUpload: Date?, waiting: Int, remindersSent: Int, now: Date) -> Date? {
        guard waiting > 0 else { return nil }
        let days = [2, 4, 8]
        // Reminders are spaced from the last upload: 2 days, then 4 more, then 8 more.
        let offset = (0...max(remindersSent, 0)).reduce(0) { $0 + days[min($1, days.count - 1)] }
        return (lastUpload ?? now).addingTimeInterval(TimeInterval(offset) * 86_400)
    }

    /// When the stuck reminder is booked: its due date, but never sooner than a day from now. It's rebooked each time
    /// Lelvo goes to the background, so someone who opens Lelvo daily never gets it (opening backs up anyway).
    public static func reminderFireDate(due: Date, now: Date) -> Date {
        max(due, now.addingTimeInterval(86_400))
    }

    /// 07:30 on the morning that ends the night `date` belongs to. It also names the night, so totals from an
    /// earlier night are never added to tonight's.
    public static func morning(after date: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.component(.hour, from: date) >= 22 ? calendar.date(byAdding: .day, value: 1, to: date) ?? date : date
        return calendar.date(bySettingHour: 7, minute: 30, second: 0, of: day) ?? date
    }

    /// Runs between 22:00 and 07:00 local time count as overnight.
    public static func isOvernight(_ date: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= 22 || hour < 7
    }

    /// "312 photos and 4 videos backed up overnight." Nil when nothing was uploaded.
    public static func summaryText(photos: Int, videos: Int, overnight: Bool) -> String? {
        var parts: [String] = []
        if photos > 0 { parts.append("\(photos) photo\(photos == 1 ? "" : "s")") }
        if videos > 0 { parts.append("\(videos) video\(videos == 1 ? "" : "s")") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " and ") + " backed up" + (overnight ? " overnight." : ".")
    }

    /// Sheet "Turn on automatic backup", after a backup the person started finished: the first time, then once more
    /// 14 days after "Not now", then never (the Settings switch stays).
    public static func shouldNudgeAutoBackup(autoBackup: Bool, timesShown: Int, lastShown: Date?, now: Date) -> Bool {
        guard !autoBackup else { return false }
        switch timesShown {
        case 0: return true
        case 1: return lastShown.map { now.timeIntervalSince($0) >= 14 * 86_400 } ?? true
        default: return false
        }
    }

    /// Card "Back up new photos within a minute": only after the first full backup, never while set up or snoozed,
    /// and not again after three "Not now" answers.
    public static func shouldOfferAutomation(autoBackup: Bool, firstFullBackupDone: Bool, health: AutomationHealth,
                                             snoozedUntil: Date?, dismissals: Int, now: Date) -> Bool {
        guard autoBackup, firstFullBackupDone, health == .notSetUp, dismissals < 3 else { return false }
        if let snoozedUntil, snoozedUntil > now { return false }
        return true
    }
}
