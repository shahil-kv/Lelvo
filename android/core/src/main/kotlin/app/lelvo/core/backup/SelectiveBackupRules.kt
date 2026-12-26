package app.lelvo.core.backup

/**
 * Cross-platform Step 9 selective backup rules & quiet hours (Lelvo Plus).
 * Mirrors Swift `SelectiveBackupRules`.
 */
data class SelectiveBackupRules(
    val skipScreenshots: Boolean = false,
    val skipScreenRecordings: Boolean = false,
    val skipMessagingFolders: Boolean = false,
    val quietHoursEnabled: Boolean = false,
    val quietStartHour: Int = 23,
    val quietEndHour: Int = 7,
) {
    fun shouldSkip(
        isPlus: Boolean,
        isScreenshot: Boolean,
        isScreenRecording: Boolean,
        albumOrFolderNames: List<String>,
    ): Boolean {
        if (!isPlus) return false
        if (skipScreenshots && isScreenshot) return true
        if (skipScreenRecordings && isScreenRecording) return true
        if (skipMessagingFolders) {
            for (name in albumOrFolderNames) {
                val lower = name.lowercase()
                if (MESSAGING_TOKENS.any { lower.contains(it) }) return true
            }
        }
        return false
    }

    fun isQuietHour(hour: Int, isPlus: Boolean): Boolean {
        if (!isPlus || !quietHoursEnabled) return false
        val start = quietStartHour.coerceIn(0, 23)
        val end = quietEndHour.coerceIn(0, 23)
        if (start == end) return false
        val h = ((hour % 24) + 24) % 24
        return if (start < end) h in start until end else (h >= start || h < end)
    }

    companion object {
        private val MESSAGING_TOKENS = setOf(
            "whatsapp", "telegram", "signal", "messenger", "viber", "wechat", "line", "snapchat",
        )
    }
}
