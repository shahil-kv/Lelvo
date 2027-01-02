package app.lelvo.core.support

import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.concurrent.Executors

/**
 * Small on-device log (no analytics, never leaves the phone unless the user shares it). Every line is redacted before
 * it is written. Keeps per-day log files for [RETENTION_DAYS] days (matching iOS `AppLog`), and shares all retained
 * days combined in one tap.
 *
 * Lives in `core/` (pure Kotlin) rather than `data/` so the `telegram` module can log through it too. The app calls
 * [install] once at start; lines logged before that are only echoed.
 */
object AppLog {
    enum class Level(val label: String) { INFO("INFO"), WARN("WARN"), ERROR("ERROR") }

    /** One retained day of logs, newest first in [availableDays]. */
    data class LogDay(val dateString: String, val bytes: Long)

    const val RETENTION_DAYS = 10
    private const val MAX_BYTES = 1_000_000L
    private const val DEBUG_MAX_BYTES = 3_000_000L
    private val DAY_FILE_REGEX = Regex("""^lelvo-(\d{4}-\d{2}-\d{2})(?:\.old)?\.log$""")

    // One writer thread keeps lines in order and file IO off the caller's thread.
    private val writer = Executors.newSingleThreadExecutor { r -> Thread(r, "lelvo.log").apply { isDaemon = true } }

    @Volatile private var dir: File? = null
    @Volatile private var secrets: () -> List<String> = { emptyList() }
    @Volatile private var echo: ((Level, String) -> Unit)? = null
    @Volatile private var lastPrunedDay: String? = null
    /** Enabled only in Debug builds (`BuildConfig.DEBUG`); verbose `[DBG]` breadcrumbs are no-ops in Release. */
    @Volatile var debugEnabled: Boolean = false

    /**
     * [secrets]: values known to this install that must never appear (api_hash and the like).
     * [echo]: debug builds pass logcat here, like iOS prints to the device console in Debug.
     */
    fun install(dir: File, secrets: () -> List<String>, echo: ((Level, String) -> Unit)? = null) {
        dir.mkdirs()
        this.secrets = secrets
        this.echo = echo
        this.dir = dir
        writer.execute { pruneExpiredLocked(dir, todayString()) }
        // Marks a relaunch, so Scripts/check-log.py drops sends the killed process never ended.
        info("Log opened for a new app process")
    }

    val file: File? get() = dir?.let { dayFile(it, todayString()) }
    private val legacyFile: File? get() = dir?.let { File(it, "lelvo.log") }
    private val legacyOldFile: File? get() = dir?.let { File(it, "lelvo.old.log") }

    private fun todayString(): String = LocalDate.now(ZoneOffset.UTC).toString()
    private fun dayFile(base: File, day: String): File = File(base, "lelvo-$day.log")
    private fun dayOldFile(base: File, day: String): File = File(base, "lelvo-$day.old.log")

    private fun pruneExpiredLocked(base: File, today: String) {
        if (lastPrunedDay == today) return
        lastPrunedDay = today
        val cutoff = runCatching { LocalDate.parse(today).minusDays(RETENTION_DAYS.toLong() - 1) }.getOrNull() ?: return
        base.listFiles()?.forEach { f ->
            val match = DAY_FILE_REGEX.matchEntire(f.name) ?: return@forEach
            val parsed = runCatching { LocalDate.parse(match.groupValues[1]) }.getOrNull() ?: return@forEach
            if (parsed.isBefore(cutoff)) runCatching { f.delete() }
        }
    }

    fun log(message: String, level: Level = Level.INFO) {
        val clean = Redactor.redact(message, safeSecrets())
        echo?.invoke(level, clean)
        val now = Instant.now()
        val day = now.atZone(ZoneOffset.UTC).toLocalDate().toString()
        val line = "$now [${level.label}] $clean\n"
        val base = dir ?: return
        val limit = if (debugEnabled) DEBUG_MAX_BYTES else MAX_BYTES
        writer.execute {
            runCatching {
                pruneExpiredLocked(base, day)
                val target = dayFile(base, day)
                val old = dayOldFile(base, day)
                if (target.length() > limit) {
                    old.delete()
                    target.renameTo(old)
                }
                target.appendText(line)
            }
        }
    }

    fun info(message: String) = log(message, Level.INFO)
    fun warn(message: String) = log(message, Level.WARN)
    fun error(message: String) = log(message, Level.ERROR)
    /** Verbose diagnostic breadcrumb active only when [debugEnabled] is true (Debug builds only). */
    inline fun debug(message: () -> String) { if (debugEnabled) log("[DBG] ${message()}", Level.INFO) }

    /** A failure's kind and message, never its stack: messages from libraries can carry ids. Redacted like any line. */
    fun warn(message: String, error: Throwable) = log("$message: ${describe(error)}", Level.WARN)
    fun error(message: String, error: Throwable) = log("$message: ${describe(error)}", Level.ERROR)

    /** Available log days, sorted newest first. Waits for pending writes. */
    fun availableDays(): List<LogDay> = writer.submit<List<LogDay>> {
        val base = dir ?: return@submit emptyList()
        pruneExpiredLocked(base, todayString())
        val totals = linkedMapOf<String, Long>()
        base.listFiles()?.forEach { f ->
            val match = DAY_FILE_REGEX.matchEntire(f.name) ?: return@forEach
            val size = f.length()
            if (size > 0) totals[match.groupValues[1]] = (totals[match.groupValues[1]] ?: 0L) + size
        }
        totals.entries
            .sortedByDescending { it.key }
            .map { LogDay(it.key, it.value) }
    }.get()

    /**
     * Log text for [day] (`"YYYY-MM-DD"`), or all retained days combined chronologically when [day] is null.
     * Redacted again in case secrets changed since lines were written. Waits for pending lines.
     */
    fun contents(day: String? = null): String = writer.submit<String> {
        val base = dir ?: return@submit ""
        if (day != null) {
            return@submit readDayLocked(base, day)
        }
        val days = base.listFiles()
            ?.mapNotNull { DAY_FILE_REGEX.matchEntire(it.name)?.groupValues?.get(1) }
            ?.distinct()
            ?.sorted()
            .orEmpty()
        val parts = mutableListOf<String>()
        val legacy = listOfNotNull(legacyOldFile, legacyFile)
            .filter { it.exists() && it.length() > 0 }
            .joinToString("") { runCatching { it.readText() }.getOrDefault("") }
        if (legacy.isNotEmpty()) parts.add(legacy)
        for (d in days) {
            val text = readDayLocked(base, d)
            if (text.isNotEmpty()) {
                if (days.size > 1 || legacy.isNotEmpty()) parts.add("=== $d ===\n$text") else parts.add(text)
            }
        }
        parts.joinToString("\n")
    }.get().let { Redactor.redact(it, safeSecrets()) }

    private fun readDayLocked(base: File, day: String): String =
        listOf(dayOldFile(base, day), dayFile(base, day))
            .filter { it.exists() }
            .joinToString("") { runCatching { it.readText() }.getOrDefault("") }

    /** Writes the shareable copy (all retained days by default) to [target]; null when it couldn't be written. */
    fun export(target: File, day: String? = null): File? = runCatching { target.writeText(contents(day)); target }.getOrNull()

    /** Waits (up to [ms]) for lines still being written: a crash handler calls it before the process dies. */
    fun flush(ms: Long = 1_000) {
        runCatching { writer.submit {}.get(ms, java.util.concurrent.TimeUnit.MILLISECONDS) }
    }

    fun clear() {
        writer.submit {
            val base = dir ?: return@submit
            legacyFile?.delete()
            legacyOldFile?.delete()
            base.listFiles()?.forEach { f ->
                if (DAY_FILE_REGEX.matches(f.name)) runCatching { f.delete() }
            }
        }.get()
    }

    private fun safeSecrets(): List<String> = runCatching { secrets() }.getOrDefault(emptyList())

    private fun describe(e: Throwable): String = listOfNotNull(e.javaClass.simpleName, e.message).joinToString(" ")
}
