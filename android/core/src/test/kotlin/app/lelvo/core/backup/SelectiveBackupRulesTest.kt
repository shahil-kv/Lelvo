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
        assertFalse(rules.shouldSkip(isPlus = true, isScreenshot = false, isScreenRecording = false, albumOrFolderNames = listOf("Camera", "Goa")))
        assertFalse(rules.shouldSkip(isPlus = false, isScreenshot = true, isScreenRecording = true, albumOrFolderNames = listOf("WhatsApp Images")))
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
    }
}
