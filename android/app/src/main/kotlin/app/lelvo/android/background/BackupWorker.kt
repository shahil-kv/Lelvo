package app.lelvo.android.background

import android.content.Context
import android.content.pm.ServiceInfo
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import app.lelvo.android.LelvoApp
import app.lelvo.core.backup.BackgroundRuns
import app.lelvo.core.backup.RunRecord
import app.lelvo.core.backup.RunSource
import app.lelvo.core.support.AppLog
import app.lelvo.data.backup.BackupEngine
import app.lelvo.telegram.AuthStep
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** One background run; [KIND] says which (see [BackupScheduler]). The queue lives in the index, so a stopped run loses nothing. */
class BackupWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    private val app = context.applicationContext as LelvoApp
    private val kind = params.inputData.getString(KIND) ?: BackupScheduler.REFRESH
    private var foregroundRefused = false

    override suspend fun doWork(): Result {
        val started = System.currentTimeMillis()
        var summary: BackupEngine.Summary? = null
        var cancelled: CancellationException? = null
        var ran = false
        var handedOff = false
        var result = Result.success()
        val deadline = started + BackupEngine.BACKGROUND_BUDGET_MS
        try {
            if (app.demo.active.value) return Result.success()
            if (kind == BackupScheduler.SUMMARY) {
                postSummary()
                return Result.success()
            }
            if (kind == BackupScheduler.REMINDER) {
                postReminder()
                return Result.success()
            }
            val lib = app.library
            if (!lib.isConfigured || !lib.isUnlocked || (kind != BackupScheduler.USER && !lib.setupFinished)) {
                // No library set up yet (or locked): don't spin WorkManager in a retry loop.
                return Result.success()
            }
            // NEW_PHOTOS only inspects MediaStore, queues new items, re-arms the content trigger, and schedules AUTO_RUN.
            // It must run even when offline so photos taken in airplane mode are still queued and the trigger stays armed.
            if (kind == BackupScheduler.NEW_PHOTOS) {
                ran = true
                app.prefs.markRunStarted(mark(started))
                newPhotos()
                return Result.success()
            }
            if (!ready(kind)) {
                AppLog.info("Background $kind: Telegram isn't ready; trying later")
                result = if (kind == BackupScheduler.USER) Result.success() else Result.retry()
                return result
            }
            ran = true
            app.prefs.markRunStarted(mark(started))
            when (kind) {
                BackupScheduler.USER -> summary = userRun()
                BackupScheduler.NEW_PHOTOS -> {}
                BackupScheduler.AUTO_RUN -> {
                    summary = app.backup.run(userStarted = false, includeNew = false, deadlineMs = deadline)
                    AppLog.info("Automatic backup: ${summary.text}")
                    noteNight(summary)
                    bookNext(summary)
                    handedOff = true
                }
                BackupScheduler.SAFETY_NET -> if (app.prefs.autoBackup && !workActive(BackupScheduler.AUTO_RUN)) {
                    // Pick up any photos missed by NEW_PHOTOS (e.g. after force-stop or OEM killing the observer).
                    app.backup.enqueueNew()
                    if (app.backup.readyCount() > 0) {
                        summary = app.backup.run(userStarted = false, includeNew = false, deadlineMs = deadline)
                        AppLog.info("Safety net: ${summary.text}")
                        noteNight(summary)
                        bookNext(summary)
                        handedOff = true
                    }
                }
                BackupScheduler.OVERNIGHT -> if (app.prefs.autoBackup || app.backup.readyCount() > 0) {
                    summary = app.backup.run(userStarted = false, includeNew = false, deadlineMs = deadline)
                    AppLog.info("Overnight backup: ${summary.text}")
                    noteNight(summary)
                    if (summary.stoppedByTime) {
                        bookNext(summary)
                        handedOff = true
                    } else if (!isStopped) {
                        // The queue finished inside the budget, and the phone is on the charger: read new photos for search.
                        runCatching { app.search.index() }.onFailure { if (it is CancellationException) throw it }
                    }
                }
                BackupScheduler.REFRESH -> {
                    runCatching { app.scanner.catchUp(); app.linker.relink() }
                        .onFailure { if (it is CancellationException) throw it; AppLog.warn("Background index refresh failed", it) }
                }
            }
        } catch (e: CancellationException) {
            cancelled = e
            // Stopped by Android (its time limit, a constraint lost) or paused: the queue keeps what's left.
            AppLog.info(String.format("Background %s stopped after %.0f s%s", kind, (System.currentTimeMillis() - started) / 1000.0,
                if (isStopped) " (WorkManager stop reason $stopReason)" else ""))
        } finally {
            // Android's stop cancels this coroutine, so without NonCancellable the first suspend call below throws,
            // readyCount() reads as 0 and the next run is never booked.
            if (ran) withContext(NonCancellable) {
                if (kind == BackupScheduler.USER && summary != null) {
                    if (summary.uploaded > 0) app.prefs.remindersSent = 0
                    app.prefs.emptyChainedRuns = BackgroundRuns.emptyRunsAfter(
                        app.prefs.emptyChainedRuns, summary.uploaded, summary.partsSaved, userRun = true,
                    )
                    refreshReminder()
                }
                record(started, summary, cancelled != null)
                app.prefs.markRunEnded(mark(started))
                // Android got there first. Book the next run before this process is torn down. No network.
                if (!handedOff && isStopped && kind in HANDOFF) bookNextAfterStop()
                if (kind == BackupScheduler.USER && isStopped &&
                    (stopReason == WorkInfo.STOP_REASON_FOREGROUND_SERVICE_TIMEOUT || foregroundRefused)
                ) {
                    if (stopReason == WorkInfo.STOP_REASON_FOREGROUND_SERVICE_TIMEOUT) {
                        BackupNotifications(applicationContext).limited()
                    }
                    bookNextAfterStop(allowOnScreen = stopReason == WorkInfo.STOP_REASON_FOREGROUND_SERVICE_TIMEOUT)
                }
            }
        }
        cancelled?.let { if (isStopped) throw it }
        return result
    }

    /** One line in the log and one record, so a phone can be checked without reading a whole log. */
    private fun record(started: Long, summary: BackupEngine.Summary?, cancelled: Boolean) {
        val seconds = (System.currentTimeMillis() - started) / 1000.0
        val stop = when {
            isStopped -> "stopped by Android (reason $stopReason)"
            summary?.blockedByRule == true && summary.error?.startsWith("Paused") == true -> "paused"
            summary?.error != null -> summary.error
            summary?.stoppedByTime == true -> "out of time"
            cancelled && summary == null -> "paused"
            else -> "finished"
        }
        val record = RunRecord(
            source = sourceOf(),
            startedAt = started,
            seconds = seconds,
            uploaded = summary?.uploaded ?: 0,
            remaining = summary?.remaining ?: 0,
            stop = stop,
        )
        app.prefs.record(record)
        AppLog.info(String.format("Run (%s): %.0f s, uploaded %d, %,d waiting, %s",
            record.source, record.seconds, record.uploaded, record.remaining, record.stop ?: "finished"))
    }

    private fun mark(started: Long) = BackgroundRuns.mark(sourceOf(), started)

    private fun sourceOf(): RunSource = when (kind) {
        BackupScheduler.USER -> if (inputData.getBoolean(FROM_APP, false)) RunSource.App else RunSource.User
        BackupScheduler.NEW_PHOTOS -> RunSource.NewPhotos
        BackupScheduler.AUTO_RUN -> RunSource.AutoRun
        BackupScheduler.SAFETY_NET -> RunSource.SafetyNet
        BackupScheduler.OVERNIGHT -> RunSource.Overnight
        else -> RunSource.Refresh
    }

    /**
     * Another automatic run, 15 minutes out (or later, if Telegram asked us to wait). Not while Lelvo is open
     * or a user run is queued: that run continues without the 9-minute cap.
     */
    private suspend fun bookNext(summary: BackupEngine.Summary) {
        if (summary.uploaded > 0) app.prefs.remindersSent = 0
        val empty = BackgroundRuns.emptyRunsAfter(app.prefs.emptyChainedRuns, summary.uploaded, summary.partsSaved, userRun = false)
        app.prefs.emptyChainedRuns = empty
        refreshReminder()
        if (workActive(BackupScheduler.USER) || empty >= 3) return
        val now = System.currentTimeMillis()
        val next = BackgroundRuns.nextAutoRun(
            summary.remaining, summary.stoppedByTime, summary.blockedByRule, app.prefs.floodUntil, now,
        ) ?: return
        // Lelvo is open (new photos arrived while it was on screen): carry on as a user run, without the 9-minute cap.
        // Returning here instead left the rest waiting until Lelvo was closed and reopened.
        if (app.isOnScreen && next <= now + 15 * 60_000L) {
            BackupScheduler.startNow(applicationContext, includeNew = false, fromApp = true)
            return
        }
        BackupScheduler.startAutoRun(applicationContext, app.prefs, delayMs = (next - now).coerceAtLeast(0), ExistingWorkPolicy.APPEND_OR_REPLACE)
    }

    /** The fallback when Android cancels the worker before the 9-minute return. No network. */
    private suspend fun bookNextAfterStop(allowOnScreen: Boolean = false) {
        if ((!allowOnScreen && app.isOnScreen) || workActive(BackupScheduler.USER, excludingSelf = true) || app.prefs.emptyChainedRuns >= 3) return
        val waiting = runCatching { app.backup.readyCount() }.getOrDefault(0)
        val now = System.currentTimeMillis()
        val next = BackgroundRuns.nextAutoRun(waiting, stoppedByTime = true, blocked = false, floodUntil = app.prefs.floodUntil, now = now) ?: return
        BackupScheduler.startAutoRun(applicationContext, app.prefs, delayMs = (next - now).coerceAtLeast(0), ExistingWorkPolicy.APPEND_OR_REPLACE)
    }

    /** Overnight uploads add up to one 07:30 summary. Counts only. */
    private fun noteNight(summary: BackupEngine.Summary) {
        if (!app.prefs.backupNotifications || summary.uploaded <= 0) return
        val zone = java.time.ZoneId.systemDefault()
        val now = System.currentTimeMillis()
        if (!BackgroundRuns.isOvernight(now, zone)) return
        val morning = BackgroundRuns.morning(now, zone)
        if (app.prefs.nightKey != morning) {
            app.prefs.nightKey = morning
            app.prefs.nightPhotos = 0
            app.prefs.nightVideos = 0
        }
        val videos = summary.uploadedVideos.coerceAtMost(summary.uploaded)
        app.prefs.nightPhotos += summary.uploaded - videos
        app.prefs.nightVideos += videos
        BackupScheduler.bookSummary(applicationContext, (morning - now).coerceAtLeast(0))
    }

    private suspend fun postSummary() {
        if (!app.prefs.backupNotifications) return
        val text = BackgroundRuns.summaryText(app.prefs.nightPhotos, app.prefs.nightVideos, overnight = true) ?: return
        BackupNotifications(applicationContext).summary(text)
        app.prefs.nightPhotos = 0
        app.prefs.nightVideos = 0
    }

    private suspend fun postReminder() {
        if (!app.prefs.backupNotifications) return
        val waiting = runCatching { app.backup.readyCount() }.getOrDefault(0)
        if (waiting <= 0) return
        BackupNotifications(applicationContext).reminder(waiting)
        app.prefs.remindersSent += 1
        BackupScheduler.bookReminder(applicationContext, app.prefs, waiting)
    }

    private suspend fun refreshReminder() {
        val waiting = runCatching { app.backup.readyCount() }.getOrDefault(0)
        BackupScheduler.bookReminder(applicationContext, app.prefs, waiting)
    }

    /** [excludingSelf]: a stopped user run asks whether *another* user run is queued; it is still RUNNING itself. */
    private suspend fun workActive(name: String, excludingSelf: Boolean = false): Boolean =
        WorkManager.getInstance(applicationContext).getWorkInfosForUniqueWorkFlow(name).first()
            .any { (!excludingSelf || it.id != id) && (it.state == WorkInfo.State.ENQUEUED || it.state == WorkInfo.State.RUNNING) }

    /**
     * The content trigger is only a signal. Arm the next one first (this one already fired), then queue photos
     * even when the URI list is empty. The upload is a separate job, so Wi-Fi only and charging only never
     * hold the trigger.
     */
    private suspend fun newPhotos() {
        BackupScheduler.armNewPhotos(applicationContext, app.prefs, ExistingWorkPolicy.APPEND_OR_REPLACE)
        if (!app.prefs.autoBackup || app.prefs.backupPaused) return
        val queued = app.backup.enqueueNew()
        val waiting = app.backup.readyCount()
        AppLog.info("Looked for new photos: $queued queued, $waiting waiting")
        if (waiting > 0) BackupScheduler.startAutoRun(applicationContext, app.prefs, delayMs = 0)
    }

    /** Signed in, Telegram connected (up to 25 s after a cold start, like iOS `waitUntilReady`), and a library unlocked. */
    private suspend fun ready(kind: String): Boolean {
        val lib = app.library
        // USER runs can start from FirstBackupScreen right before setupFinished is flipped on.
        if (!lib.isConfigured || !lib.isUnlocked) return false
        if (kind != BackupScheduler.USER && !lib.setupFinished) return false
        if (!lib.usesTelegram) return true
        return withTimeoutOrNull(25_000) { app.telegram.auth.first { it == AuthStep.Ready } } != null
    }

    private suspend fun userRun(): BackupEngine.Summary = coroutineScope {
        val includeNew = inputData.getBoolean(INCLUDE_NEW, false)
        val notes = BackupNotifications(applicationContext)
        // Long runs keep going with Lelvo in the background. Android refuses a foreground service started while the
        // app isn't in front (the tile, a shortcut on some versions); then the run is an ordinary job of up to 10
        // minutes and the next run continues.
        val foreground = try {
            setForeground(foregroundInfo(notes.progress(app.backup.activity.value)))
            true
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            AppLog.warn("Backup runs without its notification (${e.javaClass.simpleName})")
            foregroundRefused = true
            false
        }
        val ticker = if (foreground) launch {
            // Progress in the notification about once a second, with the bytes of the files in flight.
            var last = ""
            while (true) {
                val n = notes.progress(app.backup.activity.value)
                val key = notes.lastKey
                if (key != last) { notes.show(BackupNotifications.PROGRESS_ID, n); last = key }
                delay(1000)
            }
        } else null
        // An automatic run is already uploading: this one follows it (chosen photos added meanwhile then go too).
        app.backup.activity.first { !it.isRunning }
        val summary: BackupEngine.Summary
        try {
            summary = app.backup.run(userStarted = true, includeNew = includeNew)
        } finally {
            ticker?.cancel()
        }
        // Lelvo on screen shows the summary itself; otherwise say how it went, as iOS's system task does.
        if (!app.isOnScreen && summary.error != BackupEngine.StopReason.AlreadyRunning.text) notes.finished(summary)
        summary
    }

    override suspend fun getForegroundInfo(): ForegroundInfo =
        foregroundInfo(BackupNotifications(applicationContext).progress(app.backup.activity.value))

    private fun foregroundInfo(n: android.app.Notification) =
        ForegroundInfo(BackupNotifications.PROGRESS_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)

    companion object {
        const val KIND = "kind"
        const val INCLUDE_NEW = "includeNew"
        /** Set when opening Lelvo started the run, so the log says App rather than User. */
        const val FROM_APP = "fromApp"
        private val HANDOFF = setOf(BackupScheduler.AUTO_RUN, BackupScheduler.SAFETY_NET, BackupScheduler.OVERNIGHT)
    }
}
