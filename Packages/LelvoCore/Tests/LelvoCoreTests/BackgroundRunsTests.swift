import Foundation
import Testing
@testable import LelvoCore

@Suite struct BackgroundRunsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func run(_ s: RunSource, daysAgo: Double = 0, uploaded: Int = 0) -> RunRecord {
        RunRecord(source: s, startedAt: now.addingTimeInterval(-daysAgo * 86_400), seconds: 5, uploaded: uploaded, remaining: 0)
    }

    @Test func keepsTheNewestRecords() {
        var list: [RunRecord] = []
        for i in 0..<5 { list = BackgroundRuns.appending(run(.app, uploaded: i), to: list, limit: 3) }
        #expect(list.map(\.uploaded) == [2, 3, 4])
    }

    @Test func notSetUpWithoutShortcutRuns() {
        #expect(BackgroundRuns.automationHealth([run(.app), run(.refresh)], newestPhotoDate: now, now: now) == .notSetUp)
        #expect(BackgroundRuns.automationHealth([], newestPhotoDate: nil, now: now) == .notSetUp)
    }

    @Test func workingWhenRecent() {
        let r = run(.shortcut, daysAgo: 1)
        #expect(BackgroundRuns.automationHealth([r], newestPhotoDate: now, now: now) == .working(lastRun: r.startedAt))
    }

    @Test func noPhotoSinceLastRunCountsAsWorking() {
        let r = run(.shortcut, daysAgo: 30)
        let old = r.startedAt.addingTimeInterval(-60)
        #expect(BackgroundRuns.automationHealth([r], newestPhotoDate: old, now: now) == .working(lastRun: r.startedAt))
        #expect(BackgroundRuns.automationHealth([r], newestPhotoDate: nil, now: now) == .working(lastRun: r.startedAt))
    }

    @Test func seemsOffWhenPhotosWereTakenAfterAStaleRun() {
        let r = run(.shortcut, daysAgo: 10)
        #expect(BackgroundRuns.automationHealth([r], newestPhotoDate: now, now: now) == .seemsOff(lastRun: r.startedAt))
    }

    @Test func usesTheNewestShortcutRun() {
        let list = [run(.shortcut, daysAgo: 20), run(.shortcut, daysAgo: 1), run(.app)]
        #expect(BackgroundRuns.automationHealth(list, newestPhotoDate: now, now: now) == .working(lastRun: list[1].startedAt))
    }

    @Test func reminderBacksOffTwoFourEightEight() {
        let last = now
        func days(_ sent: Int) -> Double {
            BackgroundRuns.nextReminder(lastUpload: last, waiting: 5, remindersSent: sent, now: now)!.timeIntervalSince(last) / 86_400
        }
        #expect(days(0) == 2)
        #expect(days(1) == 6)
        #expect(days(2) == 14)
        #expect(days(3) == 22)
    }

    @Test func noReminderWhenNothingWaits() {
        #expect(BackgroundRuns.nextReminder(lastUpload: now, waiting: 0, remindersSent: 0, now: now) == nil)
    }

    @Test func reminderWithoutAnyUploadCountsFromNow() {
        #expect(BackgroundRuns.nextReminder(lastUpload: nil, waiting: 3, remindersSent: 0, now: now) == now.addingTimeInterval(2 * 86_400))
    }

    @Test func summaryText() {
        #expect(BackgroundRuns.summaryText(photos: 312, videos: 4, overnight: true) == "312 photos and 4 videos backed up overnight.")
        #expect(BackgroundRuns.summaryText(photos: 1, videos: 1, overnight: true) == "1 photo and 1 video backed up overnight.")
        #expect(BackgroundRuns.summaryText(photos: 2, videos: 0, overnight: false) == "2 photos backed up.")
        #expect(BackgroundRuns.summaryText(photos: 0, videos: 3, overnight: true) == "3 videos backed up overnight.")
        #expect(BackgroundRuns.summaryText(photos: 0, videos: 0, overnight: true) == nil)
    }

    @Test func reminderIsNeverSoonerThanADay() {
        #expect(BackgroundRuns.reminderFireDate(due: now.addingTimeInterval(-86_400 * 5), now: now) == now.addingTimeInterval(86_400))
        #expect(BackgroundRuns.reminderFireDate(due: now.addingTimeInterval(86_400 * 3), now: now) == now.addingTimeInterval(86_400 * 3))
    }

    @Test func morningAfterTheNight() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))! }
        #expect(BackgroundRuns.morning(after: at(14, 23), calendar: cal) == at(15, 7, 30))
        #expect(BackgroundRuns.morning(after: at(15, 3), calendar: cal) == at(15, 7, 30))
        #expect(BackgroundRuns.morning(after: at(14, 22), calendar: cal) == BackgroundRuns.morning(after: at(15, 6), calendar: cal))
    }

    @Test func overnightHours() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func at(_ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: h))! }
        #expect(BackgroundRuns.isOvernight(at(23), calendar: cal))
        #expect(BackgroundRuns.isOvernight(at(3), calendar: cal))
        #expect(!BackgroundRuns.isOvernight(at(7), calendar: cal))
        #expect(!BackgroundRuns.isOvernight(at(15), calendar: cal))
        #expect(BackgroundRuns.isOvernight(at(22), calendar: cal))
    }

    @Test func autoBackupNudgeShowsTwiceAtMost() {
        func nudge(auto: Bool = false, shown: Int, daysAgo: Double? = nil) -> Bool {
            BackgroundRuns.shouldNudgeAutoBackup(autoBackup: auto, timesShown: shown,
                                                 lastShown: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }, now: now)
        }
        #expect(nudge(shown: 0))
        #expect(!nudge(auto: true, shown: 0))
        #expect(!nudge(shown: 1, daysAgo: 3))
        #expect(nudge(shown: 1, daysAgo: 14))
        #expect(!nudge(shown: 2, daysAgo: 60))
    }

    @Test func offerRules() {
        func offer(auto: Bool = true, done: Bool = true, health: AutomationHealth = .notSetUp,
                   snooze: Date? = nil, dismissals: Int = 0) -> Bool {
            BackgroundRuns.shouldOfferAutomation(autoBackup: auto, firstFullBackupDone: done, health: health,
                                                 snoozedUntil: snooze, dismissals: dismissals, now: now)
        }
        #expect(offer())
        #expect(!offer(auto: false))
        #expect(!offer(done: false))
        #expect(!offer(health: .working(lastRun: now)))
        #expect(!offer(snooze: now.addingTimeInterval(60)))
        #expect(offer(snooze: now.addingTimeInterval(-60)))
        #expect(!offer(dismissals: 3))
        #expect(offer(dismissals: 2))
    }

    @Test func nightTotalsAddUp() {
        var t = NightTotals()
        #expect(t.isEmpty)
        t.add(uploaded: 10, videos: 2)
        t.add(uploaded: 5, videos: 0)
        #expect(t == NightTotals(photos: 13, videos: 2))
    }

    @Test func marksLeftByAKilledProcessBecomeRecords() {
        let marks = [
            BackgroundRuns.mark(.processing, startedAt: Date(timeIntervalSince1970: 2_000)),
            BackgroundRuns.mark(.shortcut, startedAt: Date(timeIntervalSince1970: 1_000)),
            "nonsense:12", "refresh:", "broken",
        ]
        let killed = BackgroundRuns.killedRuns(marks: marks)
        #expect(killed.map(\.source) == [.shortcut, .processing])
        #expect(killed.map(\.startedAt.timeIntervalSince1970) == [1_000, 2_000])
        #expect(killed.allSatisfy { $0.stop == BackgroundRuns.killed && $0.uploaded == 0 })
        #expect(BackgroundRuns.killedRuns(marks: []).isEmpty)
    }

    @Test func recordsSavedBeforeStopExistedStillDecode() throws {
        let old = #"[{"source":"refresh","startedAt":0,"seconds":3,"uploaded":1,"remaining":2}]"#
        let list = try JSONDecoder().decode([RunRecord].self, from: Data(old.utf8))
        #expect(list.first?.stop == nil && list.first?.uploaded == 1)
    }

    /// EDGE_CASES P1: with Background App Refresh off, automatic backup never runs while Lelvo is closed. Say so.
    @Test func backgroundRefreshOffIsExplained() {
        #expect(BackgroundRuns.backgroundRefreshNotice(autoBackup: true, refresh: .denied) == .turnOn)
        #expect(BackgroundRuns.backgroundRefreshNotice(autoBackup: true, refresh: .restricted) == .restricted)
        #expect(BackgroundRuns.backgroundRefreshNotice(autoBackup: true, refresh: .available) == nil)
        // Automatic backup off: nothing would run in the background anyway.
        #expect(BackgroundRuns.backgroundRefreshNotice(autoBackup: false, refresh: .denied) == nil)
    }
}
