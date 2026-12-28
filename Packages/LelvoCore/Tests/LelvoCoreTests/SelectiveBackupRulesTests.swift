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
        #expect(rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: ["Instagram"]))
        #expect(rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: ["LINE Photos"]))
        #expect(rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: ["Signal"]))
        #expect(!rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: ["Camera Roll", "Goa Trip"]))
        // Whole-word matching prevents false positives on everyday album names containing "line" or "signal".
        #expect(!rules.shouldSkip(isPlus: true, isScreenshot: false, isScreenRecording: false, albumOrFolderNames: ["NYC Skyline", "Timeline", "Airlines", "Online Orders"]))
        // Free users ignore Plus skip rules.
        #expect(!rules.shouldSkip(isPlus: false, isScreenshot: true, isScreenRecording: true, albumOrFolderNames: ["WhatsApp Images"]))
    }

    @Test func screenRecordingFolderMatchesOemVariantsWithoutFalsePositives() {
        #expect(SelectiveBackupRules.isScreenRecordingFolder("Screen Recordings"))
        #expect(SelectiveBackupRules.isScreenRecordingFolder("DCIM/ScreenRecorder"))
        #expect(SelectiveBackupRules.isScreenRecordingFolder("Movies/Screen_Recordings"))
        #expect(SelectiveBackupRules.isScreenRecordingFolder("Screen Capture"))
        #expect(!SelectiveBackupRules.isScreenRecordingFolder("Screenshots"))
        #expect(!SelectiveBackupRules.isScreenRecordingFolder("Green Screen"))
        #expect(!SelectiveBackupRules.isScreenRecordingFolder("Camera"))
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

        let equal = SelectiveBackupRules(quietHoursEnabled: true, quietStartHour: 10, quietEndHour: 10)
        #expect(!equal.isQuietHour(hour: 10, isPlus: true))
    }
}
