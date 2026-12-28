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
            if (albumOrFolderNames.any { isMessagingFolder(it) }) return true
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
        private val MESSAGING_PREFIXES = setOf(
            "whatsapp", "telegram", "instagram", "messenger", "viber", "wechat", "snapchat",
        )
        private val MESSAGING_EXACT_WORDS = setOf(
            "signal", "line",
        )
        private val NON_ALNUM = Regex("[^a-z0-9]+")

        /** True when a folder or album name looks like a messaging/social app save folder (zero false positives on "Skyline", "Timeline", etc.). */
        fun isMessagingFolder(name: String?): Boolean {
            if (name.isNullOrBlank()) return false
            val words = name.lowercase().split(NON_ALNUM).filter { it.isNotEmpty() }
            for (word in words) {
                if (word in MESSAGING_EXACT_WORDS) return true
                if (MESSAGING_PREFIXES.any { word.startsWith(it) }) return true
            }
            return false
        }

        /** True when a folder name looks like a screen-recording container (without matching "Green Screen" or "Screenshots"). */
        fun isScreenRecordingFolder(name: String?): Boolean {
            if (name.isNullOrBlank()) return false
            val compact = name.lowercase().filter { it.isLetterOrDigit() }
            return compact.contains("screenrecord") ||
                compact.contains("screenrec") ||
                compact.contains("screencapture")
        }
    }
}
