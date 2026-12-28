package app.lelvo.core.backup

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SelectiveBackupRulesTest {
    @Test
    fun skipsScreenshotsScreenRecordingsAndMessagingFoldersWhenPlusActive() {
        val rules = SelectiveBackupRules(
            skipScreenshots = true,
            skipScreenRecordings = true,
            skipMessagingFolders = true,
        )
        assertTrue(rules.shouldSkip(isPlus = true, isScreenshot = true, isScreenRecording = false, albumOrFolderNames = emptyList()))
        assertTrue(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = true, albumOrFolderNames = emptyList()))
        assertTrue(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = false, albumOrFolderNames = listOf("WhatsApp Images")))
        assertTrue(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = false, albumOrFolderNames = listOf("Instagram")))
        assertTrue(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = false, albumOrFolderNames = listOf("LINE Photos")))
        assertTrue(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = false, albumOrFolderNames = listOf("Signal")))
        assertFalse(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = false, albumOrFolderNames = listOf("Camera", "Goa")))
        // Whole-word matching avoids false positives on everyday album names containing "line".
        assertFalse(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = false, albumOrFolderNames = listOf("NYC Skyline", "Timeline", "Airlines")))
        assertFalse(rules.shouldSkip(isPlus = false, isScreenshot = true, isScreenRecording = true, albumOrFolderNames = listOf("WhatsApp Images")))
    }

    @Test
    fun screenRecordingFolderMatchesOemVariantsWithoutFalsePositives() {
        assertTrue(SelectiveBackupRules.isScreenRecordingFolder("Screen Recordings"))
        assertTrue(SelectiveBackupRules.isScreenRecordingFolder("DCIM/ScreenRecorder"))
        assertTrue(SelectiveBackupRules.isScreenRecordingFolder("Movies/Screen_Recordings"))
        assertTrue(SelectiveBackupRules.isScreenRecordingFolder("Screen Capture"))
        assertFalse(SelectiveBackupRules.isScreenRecordingFolder("Screenshots"))
        assertFalse(SelectiveBackupRules.isScreenRecordingFolder("Green Screen"))
        assertFalse(SelectiveBackupRules.isScreenRecordingFolder("Camera"))
    }

    @Test
    fun quietHoursHandlesMidnightWrapAroundAndSameDayWindows() {
        val overnight = SelectiveBackupRules(quietHoursEnabled = true, quietStartHour = 23, quietEndHour = 7)
        assertTrue(overnight.isQuietHour(23, isPlus = true))
        assertTrue(overnight.isQuietHour(2, isPlus = true))
        assertTrue(overnight.isQuietHour(6, isPlus = true))
        assertFalse(overnight.isQuietHour(7, isPlus = true))
        assertFalse(overnight.isQuietHour(14, isPlus = true))
        assertFalse(overnight.isQuietHour(2, isPlus = false))

        val daytime = SelectiveBackupRules(quietHoursEnabled = true, quietStartHour = 9, quietEndHour = 17)
        assertTrue(daytime.isQuietHour(9, isPlus = true))
        assertTrue(daytime.isQuietHour(16, isPlus = true))
        assertFalse(daytime.isQuietHour(17, isPlus = true))
        assertFalse(daytime.isQuietHour(8, isPlus = true))

        val equal = SelectiveBackupRules(quietHoursEnabled = true, quietStartHour = 10, quietEndHour = 10)
        assertFalse(equal.isQuietHour(10, isPlus = true))
    }
}
