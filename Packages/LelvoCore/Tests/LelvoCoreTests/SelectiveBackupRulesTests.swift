import Foundation
import Testing
@testable import LelvoCore

@Suite("SelectiveBackupRules")
struct SelectiveBackupRulesTests {
    @Test func skipsScreenshotsScreenRecordingsAndMessagingFoldersWhenPlusActive() {
        let rules = SelectiveBackupRules(
            skipScreenshots: true,
            skipScreenRecordings: true,
            skipMessagingFolders: true
        )
        #expect(rules.shouldSkip(isPlus: true, isScreenshot: true, isScreenRecording: false, albumOrFolderNames: []))
        #expect(rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: true, albumOrFolderNames: []))
        #expect(rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: ["WhatsApp Images"]))
        #expect(!rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: ["Camera Roll", "Goa Trip"]))
        // Free users ignore Plus skip rules.
        #expect(!rules.shouldSkip(isPlus: false, isScreenshot: true, isScreenRecording: true, albumOrFolderNames: ["WhatsApp Images"]))
    }

    @Test func quietHoursHandlesMidnightWrapAroundAndSameDayWindows() {
        let overnight = SelectiveBackupRules(quietHoursEnabled: true, quietStartHour: 23, quietEndHour: 7)
        #expect(overnight.isQuietHour(hour: 23, isPlus: true))
        #expect(overnight.isQuietHour(hour: 2, isPlus: true))
        #expect(overnight.isQuietHour(hour: 6, isPlus: true))
        #expect(!overnight.isQuietHour(hour: 7, isPlus: true))
        #expect(!overnight.isQuietHour(hour: 14, isPlus: true))
        #expect(!overnight.isQuietHour(hour: 2, isPlus: false))

        let daytime = SelectiveBackupRules(quietHoursEnabled: true, quietStartHour: 9, quietEndHour: 17)
        #expect(daytime.isQuietHour(hour: 9, isPlus: true))
        #expect(daytime.isQuietHour(hour: 16, isPlus: true))
        #expect(!daytime.isQuietHour(hour: 17, isPlus: true))
        #expect(!daytime.isQuietHour(hour: 8, isPlus: true))
    }
}
