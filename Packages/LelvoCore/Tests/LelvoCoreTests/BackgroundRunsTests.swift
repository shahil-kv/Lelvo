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

    @Test func continuedProgressAdvancesDuringSlowVideoAndPrep() {
        var tracker = ContinuedTaskProgress()
        // Preparing before items are counted: creeps forward every tick so iOS doesn't treat it as stalled.
        let t1 = tracker.advance(done: 0, total: 0, inFlightFraction: 0, active: true)
        let t2 = tracker.advance(done: 0, total: 0, inFlightFraction: 0, active: true)
        #expect(t1.total == 10_000)
        #expect(t2.completed > t1.completed)

        // Large 2 GB video uploading at 1 MB/s (~0.0005 per second): moves every second at 10,000 units/item.
        let v1 = tracker.advance(done: 0, total: 5, inFlightFraction: 0.0010, active: true)
        let v2 = tracker.advance(done: 0, total: 5, inFlightFraction: 0.0015, active: true)
        #expect(v1.total == 50_000)
        #expect(v1.completed == 10)
        #expect(v2.completed == 15)

        // Prep creep stops at the 5% budget (500 units above raw) and never reaches total before completion.
        for _ in 0..<1_000 { _ = tracker.advance(done: 0, total: 5, inFlightFraction: 0.0015, active: true) }
        #expect(tracker.completed == 15 + ContinuedTaskProgress.maxPrepCreep)

        // Finishing all items caps at total - 1 until setTaskCompleted runs.
        let end = tracker.advance(done: 5, total: 5, inFlightFraction: 0, active: true)
        #expect(end.completed == end.total - 1)
    }

    @Test func continuedProgressDoesNotCreepWhenInactive() {
        var tracker = ContinuedTaskProgress()
        let a = tracker.advance(done: 1, total: 4, inFlightFraction: 0, active: false)
        let b = tracker.advance(done: 1, total: 4, inFlightFraction: 0, active: false)
        #expect(a.completed == 10_000)
        #expect(b.completed == 10_000)
    }

    @Test func continuedSubtitlePrioritisesNoticeThenFailuresThenEta() {
        #expect(ContinuedTaskProgress.runningSubtitle(done: 9, total: 320, failed: 0, shortTimeLeft: nil, notice: nil)
                == "9 of 320 items")
        #expect(ContinuedTaskProgress.runningSubtitle(done: 1, total: 1, failed: 0, shortTimeLeft: nil, notice: nil)
                == "1 of 1 item")
        #expect(ContinuedTaskProgress.runningSubtitle(done: 9, total: 320, failed: 0, shortTimeLeft: "~3h 45m left", notice: nil)
                == "9 of 320 · ~3h 45m left")
        #expect(ContinuedTaskProgress.runningSubtitle(done: 9, total: 320, failed: 3, shortTimeLeft: "~3h 45m left", notice: nil)
                == "9 of 320 · 3 failed")
        #expect(ContinuedTaskProgress.runningSubtitle(done: 9, total: 320, failed: 3, shortTimeLeft: "~3h 45m left", notice: "Waiting for Telegram · 30 s")
                == "Waiting for Telegram · 30 s")
    }

    @Test func continuedFinishedBannerSurfacesFailures() {
        let ok = ContinuedTaskProgress.finishedBanner(uploaded: 10, failed: 0, cancelled: false, fallbackSummary: "10 items backed up.")
        #expect(ok.title == "Backup finished" && ok.subtitle == "10 items backed up.")

        let partial = ContinuedTaskProgress.finishedBanner(uploaded: 8, failed: 2, cancelled: false, fallbackSummary: "8 backed up, 2 failed")
        #expect(partial.title == "Backup finished with issues" && partial.subtitle == "8 backed up · 2 failed")

        let allFailed = ContinuedTaskProgress.finishedBanner(uploaded: 0, failed: 3, cancelled: false, fallbackSummary: "3 failed")
        #expect(allFailed.title == "Backup couldn't finish" && allFailed.subtitle == "3 failed · Open Lelvo to retry")

        let paused = ContinuedTaskProgress.finishedBanner(uploaded: 4, failed: 1, cancelled: true, fallbackSummary: "")
        #expect(paused.title == "Backup paused" && paused.subtitle == "Open Lelvo to continue")
    }
}
