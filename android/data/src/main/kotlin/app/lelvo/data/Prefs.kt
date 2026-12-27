package app.lelvo.data

import android.content.Context
import android.content.SharedPreferences
import app.lelvo.core.backup.BackgroundRuns
import app.lelvo.core.backup.RunRecord
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow

/**
 * The app's settings, with the iPhone's keys and defaults (Shared/Services/Preferences.swift), so the two apps behave
 * the same out of the box. Left out on purpose: `includeHidden` (Android has no hidden photos), `encryptionEnabled`
 * (Android is end-to-end encrypted only), `chatType`/`chatTitle`/`botUsername` (the old Bot API app),
 * `secondCopyBookmark`/`secondCopyVolume` (a Storage Access Framework folder replaces them in Phase I),
 * `onboardingComplete` (the sign-in state and the library decide that on Android).
 */
class Prefs(context: Context) {
    private val p: SharedPreferences = context.applicationContext.getSharedPreferences("settings", Context.MODE_PRIVATE)

    enum class AlbumMode(val code: String, val title: String) {
        All("all", "All photos"), Include("include", "Only selected albums"), Exclude("exclude", "All except selected albums");
        companion object { fun of(code: String?) = entries.firstOrNull { it.code == code } ?: All }
    }

    enum class MediaFilter(val code: String, val title: String) {
        All("all", "Photos and videos"), Photos("photos", "Photos only"), Videos("videos", "Videos only");
        companion object { fun of(code: String?) = entries.firstOrNull { it.code == code } ?: All }
    }

    /** iOS `VideoQualityPreference`. */
    enum class VideoQuality(val code: String) {
        Automatic("automatic"), Original("original"), Fast("fast");
        companion object { fun of(code: String?) = entries.firstOrNull { it.code == code } ?: Automatic }
    }

    var wifiOnly by flag("wifiOnly", true)
    var backupVideos by flag("backupVideos", true)
    var includeScreenshots by flag("includeScreenshots", true)
    var skipScreenRecordings by flag("skipScreenRecordings", false)
    var skipMessagingFolders by flag("skipMessagingFolders", false)
    var quietHoursEnabled by flag("quietHoursEnabled", false)
    var quietHoursStartHour: Int
        get() = p.getInt("quietHoursStartHour", 23)
        set(v) = p.edit().putInt("quietHoursStartHour", v.coerceIn(0, 23)).apply()
    var quietHoursEndHour: Int
        get() = p.getInt("quietHoursEndHour", 7)
        set(v) = p.edit().putInt("quietHoursEndHour", v.coerceIn(0, 23)).apply()

    fun selectiveBackupRules(): app.lelvo.core.backup.SelectiveBackupRules =
        app.lelvo.core.backup.SelectiveBackupRules(
            skipScreenshots = !includeScreenshots,
            skipScreenRecordings = skipScreenRecordings,
            skipMessagingFolders = skipMessagingFolders,
            quietHoursEnabled = quietHoursEnabled,
            quietStartHour = quietHoursStartHour,
            quietEndHour = quietHoursEndHour,
        )
    var chargingOnly by flag("chargingOnly", false)
    var allowFreeUpSpace by flag("allowFreeUpSpace", false)
    var autoBackup by flag("autoBackup", false)
    /** The onboarding switch or the Backup tab card has been answered. The card is not shown again. */
    var autoBackupAsked by flag("autoBackupAsked", false)
    /** The force-stop note was dismissed. Cleared once the last exit is no longer a force stop. */
    var forceStopNoteDismissed by flag("forceStopNoteDismissed", false)
    var streamingCopies by flag("streamingCopies", true)
    var keepAwakeDuringBackup by flag("keepAwakeDuringBackup", true)
    var backupPaused by flag("backupPaused", false)
    /** True once the user finishes the welcome intro and enters the app (even with no storage configured). */
    var introFinished by flag("introFinished", false)
    /** The one-time "Found a bug? Tell me" note was shown, after the photos first appeared. */
    var communityNoteShown by flag("communityNoteShown", false)
    /** Android 13+: the notification permission was asked for once (the first Back up now). */
    var askedNotifications by flag("askedNotifications", false)
    /** Morning summary and the stuck reminder. Off until the person turns it on. */
    var backupNotifications by flag("backupNotifications", false)
    var nightPhotos: Int
        get() = p.getInt("nightPhotos", 0)
        set(v) = p.edit().putInt("nightPhotos", v).apply()
    var nightVideos: Int
        get() = p.getInt("nightVideos", 0)
        set(v) = p.edit().putInt("nightVideos", v).apply()
    /** The 07:30 the current night totals belong to, so an earlier night is not added to tonight. */
    var nightKey: Long
        get() = p.getLong("nightKey", 0)
        set(v) = p.edit().putLong("nightKey", v).apply()
    var remindersSent: Int
        get() = p.getInt("remindersSent", 0)
        set(v) = p.edit().putInt("remindersSent", v).apply()

    var albumMode: AlbumMode
        get() = AlbumMode.of(p.getString("albumMode", null))
        set(v) = p.edit().putString("albumMode", v.code).apply()
    var albumIds: Set<String>
        get() = p.getStringSet("albumIds", null)?.toSet() ?: emptySet()
        set(v) = p.edit().putStringSet("albumIds", v).apply()
    var mediaFilter: MediaFilter
        get() = MediaFilter.of(p.getString("mediaFilter", null))
        set(v) = p.edit().putString("mediaFilter", v.code).apply()
    var videoQuality: VideoQuality
        get() = VideoQuality.of(p.getString("videoQuality", null))
        set(v) = p.edit().putString("videoQuality", v.code).apply()

    /** Start a video again when it ends. Off by default; only this phone's preference. */
    var loopVideos: Boolean
        get() = p.getBoolean("loopVideos", false)
        set(v) = p.edit().putBoolean("loopVideos", v).apply()

    /** Back up only items taken on or after this day (epoch ms), when set. */
    var dateFrom: Long?
        get() = p.getLong("dateFrom", 0).takeIf { it > 0 }
        set(v) = p.edit().apply { if (v == null) remove("dateFrom") else putLong("dateFrom", v) }.apply()
    var lastBackupAt: Long?
        get() = p.getLong("lastBackupAt", 0).takeIf { it > 0 }
        set(v) = p.edit().apply { if (v == null) remove("lastBackupAt") else putLong("lastBackupAt", v) }.apply()

    /** Automatic runs in a row that uploaded nothing and saved no part. Three stops the chain. */
    var emptyChainedRuns: Int
        get() = p.getInt("emptyChainedRuns", 0)
        set(v) = p.edit().putInt("emptyChainedRuns", v).apply()

    /** Provider rate-limit pause (Telegram FLOOD_WAIT or Drive daily cap), epoch ms. Committed synchronously so a kill doesn't lose it. */
    var floodUntil: Long
        get() = p.getLong("floodUntil", 0)
        set(v) { p.edit().putLong("floodUntil", v).commit() }

    fun floodUntilFor(kind: String): Long = p.getLong("floodUntil_$kind", 0)
    fun setFloodUntilFor(kind: String, ms: Long) { p.edit().putLong("floodUntil_$kind", ms).commit() }

    /** True once the user taps × on the "Turn on backup" banner on the Photos tab. */
    var backupCardDismissed: Boolean
        get() = p.getBoolean("backupCardDismissed", false)
        set(v) = p.edit().putBoolean("backupCardDismissed", v).apply()

    /** The newest backup runs, counts only. Not library data, so it stays out of the index. */
    var runRecords: List<RunRecord>
        get() = BackgroundRuns.decode(p.getString("runRecords", null))
        set(v) = p.edit().putString("runRecords", BackgroundRuns.encode(v)).apply()

    fun record(r: RunRecord) {
        runRecords = BackgroundRuns.appending(r, runRecords)
    }

    /** Runs started and not yet ended in this process (see [BackgroundRuns.killedRuns]). */
    private val runMarks: Set<String> get() = p.getStringSet("runMarks", null).orEmpty()

    @Synchronized fun markRunStarted(mark: String) {
        p.edit().putStringSet("runMarks", runMarks + mark).apply()
    }

    @Synchronized fun markRunEnded(mark: String) {
        p.edit().putStringSet("runMarks", runMarks - mark).apply()
    }

    /** Call once per process, before any run starts: turns marks left by a killed process into records. */
    @Synchronized fun recordKilledRuns(): Int {
        val killed = BackgroundRuns.killedRuns(runMarks)
        if (killed.isNotEmpty()) runRecords = killed.fold(runRecords) { list, r -> BackgroundRuns.appending(r, list) }
        p.edit().remove("runMarks").apply()
        return killed.size
    }

    /** Settings → Storage limits in MB, iOS keys and defaults. */
    var cacheCapMB: Int
        get() = p.getInt("cacheCapMB", 1000)
        set(v) = p.edit().putInt("cacheCapMB", v).apply()
    var thumbnailCacheMB: Int
        get() = p.getInt("thumbnailCacheMB", 300)
        set(v) = p.edit().putInt("thumbnailCacheMB", v).apply()

    /** Same floors as iOS: at least 100 MB of media cache and 50 MB of thumbnails. */
    val mediaCacheBytes: Long get() = maxOf(100, cacheCapMB).toLong() shl 20
    val thumbnailCacheBytes: Long get() = maxOf(50, thumbnailCacheMB).toLong() shl 20

    /** Columns in the Photos grid, kept across launches like iOS `gridColumns`; 3 is the day view. */
    var gridColumns: Int
        get() = p.getInt("gridColumns", 3)
        set(v) = p.edit().putInt("gridColumns", v).apply()

    /** The memory types turned on (iOS `MemoriesSettingsView`, same keys): all by default. */
    val memoryKinds: Set<app.lelvo.core.memories.Memories.KindFilter>
        get() = app.lelvo.core.memories.Memories.KindFilter.entries.filterTo(HashSet()) { p.getBoolean("memories.${it.key}", true) }

    fun setMemoryKind(kind: app.lelvo.core.memories.Memories.KindFilter, on: Boolean) = p.edit().putBoolean("memories.${kind.key}", on).apply()

    /** What was searched before, newest first, at most 20 (iOS `recentSearches`). Kept on this phone only. */
    var recentSearches: List<String>
        get() = runCatching { org.json.JSONArray(p.getString("recentSearches", "[]")).let { a -> List(a.length()) { a.getString(it) } } }.getOrDefault(emptyList())
        set(v) = p.edit().apply { if (v.isEmpty()) remove("recentSearches") else putString("recentSearches", org.json.JSONArray(v.take(20)).toString()) }.apply()

    /** Keeps a search that found something, so it's offered next time. */
    fun rememberSearch(text: String) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        recentSearches = listOf(clean) + recentSearches.filterNot { it.equals(clean, ignoreCase = true) }
    }

    /** Full-app lock & stealth Locked Folder settings (iOS `Prefs.Key.appLockEnabled` / `hideLockedFolderEntry`). */
    var appLockEnabled: Boolean by flag("appLockEnabled", false)
    var hideLockedFolderEntry: Boolean by flag("hideLockedFolderEntry", false)
    /** Offline Travel Mode: keep favorite cloud photos cached locally. */
    var pinFavoritesOffline: Boolean by flag("travel.pinFavorites", false)

    /** Sign out: every setting back to its default, like a fresh install. */
    fun reset() = p.edit().clear().apply()

    /** Emits the key of each change, for screens that show a setting. */
    fun changes(): Flow<String> = callbackFlow {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, key -> if (key != null) trySend(key) }
        p.registerOnSharedPreferenceChangeListener(listener)
        awaitClose { p.unregisterOnSharedPreferenceChangeListener(listener) }
    }

    private fun flag(key: String, default: Boolean) = object : kotlin.properties.ReadWriteProperty<Any?, Boolean> {
        override fun getValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>) = p.getBoolean(key, default)
        override fun setValue(thisRef: Any?, property: kotlin.reflect.KProperty<*>, value: Boolean) = p.edit().putBoolean(key, value).apply()
    }
}
