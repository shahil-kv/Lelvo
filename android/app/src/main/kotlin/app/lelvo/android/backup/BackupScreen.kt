package app.lelvo.android.backup

import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore
import app.lelvo.android.background.BackupScheduler
import app.lelvo.android.settings.BackgroundIssueCard
import app.lelvo.android.settings.BackgroundStatus
import app.lelvo.core.backup.BackgroundIssue
import app.lelvo.android.timeline.throttled

import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import app.lelvo.android.brand.CatchingMark
import app.lelvo.android.brand.CatchingStatus
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.Surface
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.TextButton
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.core.support.AppLog
import app.lelvo.android.R
import app.lelvo.android.shell.LelvoTopBar
import app.lelvo.android.shell.Messages
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.android.ui.theme.LelvoSpacing
import app.lelvo.core.backup.BackupCounts
import app.lelvo.core.backup.RunStopCause
import app.lelvo.core.onboarding.OnboardingCopy
import app.lelvo.core.index.LibraryItem
import app.lelvo.data.backup.BackupActivity
import app.lelvo.data.index.IgnoredAssetRow
import app.lelvo.data.media.PhotoAccess
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.DateFormat

/** What the Backup tab counts (iOS `BackupStats`). */
private data class Stats(
    val onPhone: Int = 0, val backedUp: Int = 0, val cloudOnly: Int = 0, val counts: BackupCounts = BackupCounts(),
    val failedItems: List<LibraryItem> = emptyList(), val removed: Int = 0, val skipped: Int = 0, val ready: Boolean = false,
) {
    /** Failed only because their messages are gone from Telegram (D2). */
    val missingFromCloud: Int = failedItems.count { BackupCounts.isMissingFromCloud(it) }
}

/**
 * The Backup tab (iOS `BackupDashboardView`), laid out like Google Photos' backup page: one status line with what's
 * left, one main button, a progress row per upload, then the library's counts. Failed items open their own list.
 */
private var lastToastedSummary: app.lelvo.data.backup.BackupEngine.Summary? = null

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BackupScreen(
    app: LelvoApp,
    onSettings: () -> Unit,
    modifier: Modifier = Modifier,
    onLibrary: () -> Unit = onSettings,
    onboardingCopy: OnboardingCopy = OnboardingCopy.release,
    onTurnOnBackup: (() -> Unit)? = null,
) {
    val isDemo by app.demo.active.collectAsState()
    if (!isDemo && onTurnOnBackup != null) {
        Scaffold(modifier, topBar = { LelvoTopBar("Backup", app.demo, onSettings) }) { padding ->
            Column(
                Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .padding(horizontal = 32.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(
                    painterResource(R.drawable.ic_cloud_upload),
                    contentDescription = null,
                    modifier = Modifier.size(44.dp),
                    tint = Lelvo.colors.accent,
                )
                Text(
                    onboardingCopy.backupCardTitle,
                    style = MaterialTheme.typography.headlineSmall,
                    textAlign = TextAlign.Center,
                )
                Text(
                    onboardingCopy.backupCardBody,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                )
                Button(onClick = onTurnOnBackup, modifier = Modifier.padding(top = 8.dp)) {
                    Text(onboardingCopy.backupCardButton)
                }
            }
        }
        return
    }
    val engine = app.backup
    val activity by engine.activity.collectAsState()
    val scope = rememberCoroutineScope()
    var page by rememberSaveable { mutableStateOf(Page.Main) }
    // The Free up space shortcut opens that page.
    LaunchedEffect(Unit) { app.model.openFreeUpSpace.collect { if (it) { page = Page.FreeUp; app.model.openFreeUpSpace.value = false } } }
    // Android 13+: asked once, the first time a backup is started, so its progress can show while Lelvo is closed.
    val notificationAsk = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.RequestPermission()) { }
    val askNotifications = {
        if (android.os.Build.VERSION.SDK_INT >= 33 && !app.prefs.askedNotifications) {
            app.prefs.askedNotifications = true
            notificationAsk.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    val demoRun by app.demo.backup.collectAsState()
    val stats by produceState(Stats(), isDemo) {
        // The index or the phone's photos changed. Counts are SQL and a light scan, at most every 2 s.
        combine(app.store.changes(), app.photos.changes()) { _, _ -> }.throttled(2_000).collectLatest {
            value = withContext(Dispatchers.IO) {
                try {
                    // Demo: the sample items waiting for "Back up now" stand in for this phone's photos.
                    if (isDemo) app.demo.counts().let { d ->
                        Stats(d.onPhone, d.backedUp, d.cloudOnly, BackupCounts(notQueued = app.demo.pendingItems().size), ready = true)
                    }
                    else engine.snapshot().let { s ->
                        Stats(s.onPhone, s.backedUp, s.cloudOnly, s.counts, s.failedItems, s.removed, s.skipped, ready = true)
                    }
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    // A failed count must not close the app or claim the library is done.
                    AppLog.error("Backup counts failed: ${e.javaClass.simpleName}")
                    value
                }
            }
        }
    }
    LaunchedEffect(activity.lastSummary) {
        val s = activity.lastSummary ?: return@LaunchedEffect
        if (s === lastToastedSummary) return@LaunchedEffect
        lastToastedSummary = s
        when {
            s.error != null -> Messages.show(Messages.Style.Info, s.text, seconds = 5.0)
            s.uploaded == 0 && s.alreadyBackedUp == 0 && s.failed == 0 && s.remaining == 0 -> Messages.show(Messages.Style.Success, "Everything is backed up")
            else -> Messages.show(if (s.failed > 0) Messages.Style.Failure else Messages.Style.Success, s.text)
        }
    }

    val back = { page = Page.Main }
    when (page) {
        Page.Failed -> return FailedScreen(app, stats.failedItems, onBack = back, onRetry = {
            scope.launch { if (engine.retryFailed() > 0) app.startBackup(includeNew = false) }
        }, modifier = modifier)
        Page.Skipped -> return SkippedScreen(app, onBack = back, modifier = modifier)
        Page.FreeUp -> return FreeUpSpaceScreen(app, back, modifier)
        Page.SaveAll -> return SaveAllScreen(app, back, modifier)
        Page.Removed -> return RemovedScreen(app, back, modifier)
        Page.Duplicates -> return DuplicatesScreen(app, back, modifier)
        Page.SecondCopy -> return SecondCopyScreen(app, back, modifier)
        Page.Main -> Unit
    }
    val context = androidx.compose.ui.platform.LocalContext.current
    var keepAwake by remember { mutableStateOf(app.prefs.keepAwakeDuringBackup) }
    val access = remember(stats) { app.photos.status() }
    var offerAuto by remember { mutableStateOf(!isDemo && !app.prefs.autoBackup && !app.prefs.autoBackupAsked) }

    // The App Review demo "uploads" its sample items with real progress and no network.
    val shown = demoRun?.takeIf { isDemo }?.let { d ->
        BackupActivity(isRunning = d.running, done = d.done, total = d.total, uploaded = d.done,
            lanes = d.current.withIndex().associate { (i, n) -> "$i" to BackupActivity.Lane(n, 0, 0) })
    } ?: activity
    val waiting = stats.counts.pending(app.prefs.autoBackup)
    // Keyed on "anything waiting", not the count: the count changes with every upload during a backup.
    val anyWaiting = waiting > 0
    val backgroundIssue by produceState(BackgroundIssue.None, anyWaiting) {
        value = withContext(Dispatchers.IO) { BackgroundStatus.issue(app, if (anyWaiting) 1 else 0) }
    }
    var hideForceStop by remember { mutableStateOf(app.prefs.forceStopNoteDismissed) }
    Scaffold(modifier, topBar = { LelvoTopBar("Backup", app.demo, onSettings) }) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            item("header") { StatusHeader(shown, stats, app.prefs.lastBackupAt, app.library.words, autoBackup = app.prefs.autoBackup, photoUri = { app.photos.uris(listOf(it)).firstOrNull() }) }
            if (backgroundIssue != BackgroundIssue.None &&
                !(backgroundIssue == BackgroundIssue.ForceStopped && hideForceStop)
            ) item("blocked") {
                BackgroundIssueCard(backgroundIssue, onDismissForceStop = {
                    app.prefs.forceStopNoteDismissed = true
                    hideForceStop = true
                })
            }
            if (offerAuto) item("auto") {
                AutomaticBackupOffer(onTurnOn = {
                    app.prefs.autoBackup = true
                    app.prefs.autoBackupAsked = true
                    offerAuto = false
                    BackupScheduler.schedule(app, app.prefs)
                    askNotifications()
                    app.startBackup(includeNew = true)
                    Messages.show(Messages.Style.Success, "Automatic backup is on")
                }, onNotNow = {
                    app.prefs.autoBackupAsked = true
                    offerAuto = false
                })
            }
            item("buttons") {
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    val stopCause = activity.lastSummary?.stopCause?.takeIf { !activity.isRunning }
                    val stopAction = stopCause?.actionLabel(app.library.location?.kind)
                    if (stopCause != null && stopAction != null) {
                        Button(
                            onClick = {
                                when (stopCause) {
                                    RunStopCause.SessionEnded -> app.model.reset(keepingChoices = true)
                                    RunStopCause.ChannelUnavailable -> onLibrary()
                                    RunStopCause.DeviceStorageFull, RunStopCause.StorageFull -> Unit
                                }
                            },
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(stopAction)
                        }
                    }
                    if (activity.isRunning) {
                        OutlinedButton(onClick = { Messages.show(Messages.Style.Info, "Pausing the backup"); app.pauseBackup() }, modifier = Modifier.fillMaxWidth()) {
                            Icon(painterResource(R.drawable.ic_pause), contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp)); Text("Pause backup")
                        }
                    } else if (stats.counts.activeQueue > 0 || stats.counts.notQueued > 0 || app.prefs.backupPaused) {
                        // Only when something is waiting or not in the cloud yet, as on iOS: a finished backup has
                        // nothing for the button to do (new photos show up in the counts and bring it back).
                        val startBackup = {
                            if (isDemo) { scope.launch { app.demo.runBackup() }; Unit }
                            else { askNotifications(); app.startBackup(includeNew = stats.counts.activeQueue == 0) }
                        }
                        if (stopAction != null) {
                            OutlinedButton(onClick = startBackup, modifier = Modifier.fillMaxWidth()) {
                                Icon(painterResource(R.drawable.ic_cloud_upload), contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp)); Text(if (app.prefs.backupPaused) "Resume backup" else "Back up now")
                            }
                        } else {
                            Button(onClick = startBackup, modifier = Modifier.fillMaxWidth()) {
                                Icon(painterResource(R.drawable.ic_cloud_upload), contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp)); Text(if (app.prefs.backupPaused) "Resume backup" else "Back up now")
                            }
                        }
                        if (app.prefs.backupPaused) {
                            Text("Paused. Automatic backups won't run until you resume.", style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
                        }
                    }
                    if (!activity.isRunning && stats.counts.retryable > 0) {
                        OutlinedButton(onClick = {
                            Messages.show(Messages.Style.Info, "Retrying ${stats.counts.retryable} failed")
                            scope.launch { engine.retryFailed(); app.startBackup(includeNew = false) }
                        }, modifier = Modifier.fillMaxWidth()) {
                            Icon(painterResource(R.drawable.ic_sync), contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(8.dp)); Text(BackupCounts.retryLabel(stats.counts.retryable, stats.counts.failed, stats.missingFromCloud))
                        }
                    }
                }
            }
            if (shown.isRunning) item("progress") { RunProgress(shown, automaticBackup = app.prefs.autoBackup) }
            val rules = listOfNotNull(if (app.prefs.wifiOnly) "Wi-Fi only" else null, if (app.prefs.chargingOnly) "charging only" else null)
            // Only while something is going up or waiting, as on iOS: under "Backup complete" it read like a problem.
            val busy = shown.isRunning || stats.counts.activeQueue > 0 || stats.counts.notQueued > 0
            if (rules.isNotEmpty() && busy) item("rules") {
                Text(rules.joinToString(", ").replaceFirstChar { it.uppercase() },
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
            }
            item("library") {
                HorizontalDivider(
                    Modifier.padding(horizontal = LelvoSpacing.md, vertical = LelvoSpacing.xs),
                    color = MaterialTheme.colorScheme.outlineVariant,
                )
                Text(
                    "Library",
                    style = MaterialTheme.typography.titleSmall,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(start = LelvoSpacing.md, top = LelvoSpacing.sm, bottom = LelvoSpacing.sm).semantics { heading() },
                )
                val pendingCount = stats.counts.pending(app.prefs.autoBackup)
                Surface(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = LelvoSpacing.md, vertical = 4.dp),
                    shape = RoundedCornerShape(16.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow,
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(vertical = 14.dp, horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        SummaryStatColumn(
                            title = "On phone",
                            count = if (stats.ready) stats.onPhone else 0,
                            modifier = Modifier.weight(1f),
                        )
                        SummaryStatColumn(
                            title = "Backed up",
                            count = if (stats.ready) stats.backedUp else 0,
                            tint = Lelvo.colors.green,
                            modifier = Modifier.weight(1f),
                        )
                        SummaryStatColumn(
                            title = "Cloud only",
                            count = if (stats.ready) stats.cloudOnly else 0,
                            modifier = Modifier.weight(1f),
                        )
                        if (pendingCount > 0) {
                            SummaryStatColumn(
                                title = "Waiting",
                                count = if (stats.ready) pendingCount else 0,
                                tint = Lelvo.colors.orange,
                                modifier = Modifier.weight(1f),
                            )
                        }
                    }
                }
                // Always shown, as on iOS: "Failed 0" is the reassurance people look for.
                StatRow("Failed", stats.counts.failed, R.drawable.ic_error,
                    if (stats.counts.failed > 0) Lelvo.colors.red else MaterialTheme.colorScheme.onSurfaceVariant,
                    onClick = { page = Page.Failed }, ready = stats.ready)
                if (stats.skipped > 0) StatRow("Skipped photos", stats.skipped, R.drawable.ic_visibility_off, MaterialTheme.colorScheme.onSurfaceVariant,
                    onClick = { page = Page.Skipped })
                if (stats.removed > 0) StatRow("Removed from backup", stats.removed, R.drawable.ic_cloud_off, MaterialTheme.colorScheme.onSurfaceVariant,
                    onClick = { page = Page.Removed })
            }
            item("awake") {
                // Only while there is something to back up, as on iOS: under "Backup complete" it has nothing to do.
                if (busy) {
                    HorizontalDivider(Modifier.padding(top = 8.dp))
                    ListItem(
                        headlineContent = { Text("Keep the screen on") },
                        supportingContent = {
                            Text(if (keepAwake) "Only while Lelvo is open and backing up." else "Your phone may lock and pause the backup.",
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        },
                        trailingContent = { androidx.compose.material3.Switch(keepAwake, { keepAwake = it; app.prefs.keepAwakeDuringBackup = it }) },
                    )
                }
                if (access == PhotoAccess.Status.Partial) {
                    ListItem(
                        leadingContent = { Icon(painterResource(R.drawable.ic_warning), null, tint = Lelvo.colors.orange) },
                        headlineContent = { Text("Limited photo access: only photos you selected are backed up.") },
                        supportingContent = { Text("Allow full access in Settings", color = MaterialTheme.colorScheme.primary) },
                        modifier = Modifier.clickable {
                            context.startActivity(android.content.Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                android.net.Uri.fromParts("package", context.packageName, null)))
                        },
                    )
                }
            }
            if (PlusStore.OFFERED && PlusReleaseFlags.MULTI_COPY) {
                item("destinations") {
                    HorizontalDivider(Modifier.padding(top = 8.dp))
                    MultiCopySection(app = app, backedUpCount = stats.backedUp)
                }
            }
            item("tools") {
                HorizontalDivider(Modifier.padding(top = 8.dp))
                Text("Tools", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp).semantics { heading() })
                val isPlus by app.plus.isPlus.collectAsState()
                ToolRow(
                    "Free up space",
                    "Remove backed-up photos from this phone",
                    R.drawable.ic_phone,
                    plus = PlusStore.OFFERED && PlusReleaseFlags.FREE_UP_SPACE && !isPlus,
                ) { page = Page.FreeUp }
                ToolRow("Save all to this phone", "Download ${app.library.words.yourLibrary} here", R.drawable.ic_download) { page = Page.SaveAll }
                if (PlusStore.OFFERED && PlusReleaseFlags.SMART_CLEANUP) {
                    ToolRow("Smart Cleanup", "Similar shots, screenshots, large videos and duplicates", R.drawable.ic_auto_awesome) { page = Page.Duplicates }
                }
                if (PlusStore.OFFERED && PlusReleaseFlags.MULTI_COPY) {
                    ToolRow("Second copy to a folder", "Keep another copy on a drive you choose", R.drawable.ic_folder) { page = Page.SecondCopy }
                }
                var rescanning by remember { mutableStateOf(false) }
                ToolRow(
                    if (rescanning) "Re-scanning…" else "Re-scan ${app.library.words.theLibrary}",
                    "Rebuild this list from ${app.library.words.yourLibrary}",
                    R.drawable.ic_sync,
                ) {
                    if (rescanning) return@ToolRow
                    rescanning = true
                    scope.launch {
                        Messages.progress("Re-scanning…")
                        try {
                            val r = app.model.rescan()
                            Messages.show(Messages.Style.Success, "Library re-scanned", if (r.items == 1) "1 item" else "${"%,d".format(r.items)} items")
                        } catch (e: kotlinx.coroutines.CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            Messages.show(Messages.Style.Failure, "Couldn't re-scan", e.message)
                        } finally {
                            rescanning = false
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StatusHeader(
    activity: BackupActivity,
    stats: Stats,
    lastBackupAt: Long?,
    words: app.lelvo.core.support.StorageWords,
    autoBackup: Boolean = false,
    photoUri: suspend (String) -> android.net.Uri?,
) {
    val c = stats.counts
    val pending = c.pending(autoBackup = autoBackup).coerceAtLeast(c.activeQueue)
    // A run that is still listing its photos has no total yet: show the waiting queue, or all unbacked-up items when starting from scratch.
    val left = when {
        activity.isRunning && activity.total > 0 -> activity.remaining
        activity.isRunning -> if (pending > 0) pending else c.notQueued
        else -> pending
    }
    // A run that hit an error every file would hit (signed out, channel gone, disk full) says why, not "complete".
    val stopReason = activity.lastSummary?.error?.takeIf { !activity.isRunning }
    val emptyPhone = stats.ready && stats.onPhone == 0
    val (icon, tint, title) = when {
        !stats.ready -> Triple(R.drawable.ic_cloud_upload, Lelvo.colors.accent, "Checking this phone…")
        stopReason != null -> Triple(R.drawable.ic_error, Lelvo.colors.orange, "Backup stopped")
        activity.isRunning || pending > 0 -> Triple(R.drawable.ic_cloud_upload, Lelvo.colors.accent, "${"%,d".format(left)} item${if (left == 1) "" else "s"} left to back up")
        c.notQueued > 0 -> Triple(R.drawable.ic_cloud_off, MaterialTheme.colorScheme.onSurfaceVariant, "${"%,d".format(c.notQueued)} item${if (c.notQueued == 1) "" else "s"} not in the cloud")
        c.failed > 0 -> Triple(R.drawable.ic_error, Lelvo.colors.orange, BackupCounts.failedHeadline(c.failed, stats.missingFromCloud, words))
        emptyPhone -> Triple(R.drawable.ic_photo_library, MaterialTheme.colorScheme.onSurfaceVariant, "No photos on this phone")
        else -> Triple(R.drawable.ic_cloud_done, Lelvo.colors.green, "Backup complete")
    }
    val subtitle = when {
        !stats.ready -> "Counting photos. A large library takes a moment."
        stopReason != null -> stopReason
        activity.isRunning || pending > 0 -> "To ${words.yourLibrary}"
        c.notQueued > 0 -> "Back up now uploads them all, or choose photos in Photos and tap Back up."
        emptyPhone -> "New photos and videos go to ${words.yourLibrary} as you add them."
        // Photos deleted from the library on another device stay here and aren't sent again. Say so: "Everything else"
        // alone read like a bug next to their crossed-out cloud badges in the grid.
        stats.removed > 0 -> {
            val n = stats.removed
            "Everything else on this phone is backed up. ${"%,d".format(n)} ${if (n == 1) "photo" else "photos"} deleted from " +
                "${words.yourLibrary} ${if (n == 1) "stays" else "stay"} on this phone and ${if (n == 1) "isn't" else "aren't"} backed up again. See Removed from backup."
        }
        else -> "Everything on this phone is backed up"
    }
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        // The mark catches each photo as it lands, like the iPhone (iOS `CatchingMark`); the icon beside the title
        // only marks the states that need a look.
        val mark = when {
            !stats.ready || activity.isRunning -> CatchingStatus.Working
            stopReason != null -> CatchingStatus.Attention
            pending > 0 || c.notQueued > 0 -> CatchingStatus.Idle
            c.failed > 0 -> CatchingStatus.Attention
            else -> CatchingStatus.Complete
        }
        CatchingMark(mark, activity.landed, photoUri, modifier = Modifier.padding(top = 8.dp, bottom = 4.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (mark == CatchingStatus.Attention || (!activity.isRunning && pending == 0 && c.notQueued > 0)) {
                Icon(painterResource(icon), contentDescription = null, tint = tint, modifier = Modifier.size(22.dp).padding(end = 6.dp))
            }
            AnimatedContent(title, label = "backup title") { Text(it, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center) }
        }
        Text(subtitle, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        activity.notice?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Lelvo.colors.orange, textAlign = TextAlign.Center) }
        if (activity.isRunning) activity.message?.takeIf { it.startsWith("Waiting") || it.startsWith("No internet") }?.let {
            Text(it, style = MaterialTheme.typography.bodySmall, color = Lelvo.colors.orange, textAlign = TextAlign.Center)
        }
        if (!activity.isRunning) lastBackupAt?.let {
            val now = System.currentTimeMillis()
            // Under a minute, Android's wording is "0 minutes ago".
            val ago = if (now - it < DateUtils.MINUTE_IN_MILLIS) "just now" else DateUtils.getRelativeTimeSpanString(it, now, DateUtils.MINUTE_IN_MILLIS)
            Text("Last upload $ago",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun RunProgress(a: BackupActivity, automaticBackup: Boolean) {
    val context = LocalContext.current
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (a.total > 0) {
            LinearProgressIndicator(progress = { a.done.toFloat() / a.total }, modifier = Modifier.fillMaxWidth())
            val tail = if (a.remaining >= 100) {
                if (automaticBackup) "Continues while charging" else "Keep Lelvo open"
            } else {
                "${a.remaining} left"
            }
            Text("${a.done} of ${a.total} done · $tail", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            LinearProgressIndicator(Modifier.fillMaxWidth())
            a.message?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        if (a.failed > 0) Text("${a.failed} failed in this run (see Failed below)", style = MaterialTheme.typography.bodySmall, color = Lelvo.colors.red)
        var pinnedKey by remember { mutableStateOf<String?>(null) }
        val nowMs = System.currentTimeMillis()
        val pinned = pinnedKey?.let { key -> a.lanes[key]?.let { key to it } }
            ?.takeIf { (_, lane) -> lane.total > 0 && lane.sent > 0 && lane.sent < lane.total && (nowMs - lane.updatedAtMs) <= 6_000L }
        val lead = pinned ?: a.lanes.entries.sortedWith(
            compareByDescending<Map.Entry<String, BackupActivity.Lane>> { it.value.total > 0 && it.value.sent < it.value.total }
                .thenByDescending { it.value.sent > 0 }
                .thenByDescending { it.value.updatedAtMs }
                .thenBy { it.key },
        ).firstOrNull()?.let { it.key to it.value }
        if (lead != null) {
            val (key, lane) = lead
            if (pinnedKey != key) pinnedKey = key
            val others = a.lanes.size - 1
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(lane.name, style = MaterialTheme.typography.bodyMedium, maxLines = 1)
                LinearProgressIndicator(
                    progress = { if (lane.total > 0) (lane.sent.toFloat() / lane.total).coerceIn(0f, 1f) else 0f },
                    modifier = Modifier.fillMaxWidth(),
                )
                val status = if (lane.total > 0) {
                    val left = a.secondsLeft[key]?.let { s -> " · about ${if (s < 60) "$s s" else "${(s + 59) / 60} min"} left" } ?: ""
                    "${Formatter.formatShortFileSize(context, lane.sent)} of ${Formatter.formatShortFileSize(context, lane.total)}$left"
                } else {
                    "Preparing…"
                }
                val suffix = if (others > 0) " · +$others more uploading" else ""
                Text(status + suffix, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

private enum class Page { Main, Failed, Skipped, FreeUp, SaveAll, Removed, Duplicates, SecondCopy }

@Composable
private fun ToolRow(title: String, detail: String, icon: Int, plus: Boolean = false, onClick: () -> Unit) {
    // A tonal circle behind the icon and one line on what it does, like Google Photos' tool lists.
    ListItem(
        headlineContent = {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(title)
                if (plus) app.lelvo.android.ui.PlusBadge()
            }
        },
        supportingContent = { Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant) },
        leadingContent = {
            Box(Modifier.size(40.dp).background(Lelvo.colors.accentSoft, CircleShape), contentAlignment = Alignment.Center) {
                Icon(painterResource(icon), null, tint = Lelvo.colors.accent, modifier = Modifier.size(22.dp))
            }
        },
        modifier = Modifier.clickable(onClick = onClick),
    )
}

@Composable
private fun StatRow(title: String, value: Int, icon: Int, tint: Color, onClick: (() -> Unit)? = null, ready: Boolean = true) {
    ListItem(
        headlineContent = { Text(title) },
        leadingContent = { Icon(painterResource(icon), contentDescription = null, tint = tint) },
        trailingContent = { Text(if (ready) "%,d".format(value) else "…", style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) },
        modifier = if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier,
    )
}

/** Failed uploads with their reason (iOS `FailedUploadsView`). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FailedScreen(app: LelvoApp, items: List<LibraryItem>, onBack: () -> Unit, onRetry: () -> Unit, modifier: Modifier) {
    BackHandler(onBack = onBack)
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pendingDelete by remember { mutableStateOf<LibraryItem?>(null) }
    val trash = androidx.activity.compose.rememberLauncherForActivityResult(androidx.activity.result.contract.ActivityResultContracts.StartIntentSenderForResult()) { r ->
        val item = pendingDelete
        pendingDelete = null
        if (r.resultCode == android.app.Activity.RESULT_OK) {
            if (item != null) scope.launch {
                withContext(Dispatchers.IO) {
                    // Drop the row only when nothing was uploaded yet; otherwise unlink localId so partial cloud parts can be cleaned up.
                    if (item.hasCloudParts) app.store.upsert(listOf(item.copy(localId = null))) else app.store.delete(item.id)
                }
            }
            Messages.show(Messages.Style.Success, "Moved to the phone's trash")
        }
    }
    val stranded = items.filter { it.isStrandedInCloud }
    var confirmStranded by remember { mutableStateOf(false) }
    val libraryName = app.library.words.yourLibrary
    if (confirmStranded) AlertDialog(
        onDismissRequest = { confirmStranded = false },
        title = { Text("Clean up ${stranded.size} incomplete ${if (stranded.size == 1) "copy" else "copies"} in $libraryName?") },
        text = { Text("Moves only the unfinished copies to Recently Deleted in $libraryName for 30 days. Nothing on this phone is deleted.") },
        confirmButton = {
            TextButton(onClick = {
                confirmStranded = false
                val targets = stranded
                scope.launch {
                    try {
                        withContext(Dispatchers.IO) { app.sync.deleteFromCloud(targets) }
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        Messages.show(Messages.Style.Failure, "Couldn't clean up", e.message ?: "Try again.", seconds = 5.0)
                    }
                }
            }) { Text("Clean up from $libraryName", color = Lelvo.colors.red) }
        },
        dismissButton = { TextButton(onClick = { confirmStranded = false }) { Text("Cancel") } },
    )
    var showSpaceInfo by remember { mutableStateOf(false) }
    if (showSpaceInfo) AlertDialog(
        onDismissRequest = { showSpaceInfo = false },
        title = { Text("Why this needs temporary phone space") },
        text = {
            Text(
                "Your phone is low on storage — not $libraryName.\n\n" +
                    "Before uploading, Lelvo makes a temporary encrypted copy on this phone (and for videos, a smaller fast-streaming copy) so your unencrypted original never leaves your phone. " +
                    "Lelvo has no servers and never keeps a copy: the temporary files are deleted automatically the moment the upload finishes.\n\n" +
                    "Free up space on this phone (or use Free up space for items already backed up), then tap Retry.",
            )
        },
        confirmButton = { TextButton(onClick = { showSpaceInfo = false }) { Text("OK") } },
    )
    val format = remember { DateFormat.getDateInstance(DateFormat.MEDIUM) }
    Scaffold(modifier, topBar = {
        TopAppBar(
            title = { Text("Failed uploads") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), contentDescription = "Back") } },
        )
    }) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            if (items.any { !it.isStrandedInCloud && it.localId != null }) item("retry") {
                OutlinedButton(onClick = onRetry, modifier = Modifier.fillMaxWidth().padding(16.dp)) { Text("Retry all failed") }
            }
            if (stranded.isNotEmpty()) item("stranded") {
                Note("Only removes unfinished copies from $libraryName. Your photos on this phone aren't touched and will back up again automatically.")
                TextButton(onClick = { confirmStranded = true }, modifier = Modifier.padding(horizontal = 8.dp)) {
                    Text("Clean up ${stranded.size} incomplete cloud ${if (stranded.size == 1) "copy" else "copies"}", color = Lelvo.colors.red)
                }
            }
            if (items.isEmpty()) item("empty") {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("Nothing failed", style = MaterialTheme.typography.titleMedium)
                    Text("Every attempted upload went through.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            items(items, key = { it.id }) { item ->
                ListItem(
                    headlineContent = { Text(item.filename, maxLines = 1) },
                    supportingContent = {
                        val date = item.createdAt?.let { format.format(java.util.Date(it)) } ?: "No date"
                        val meta = when {
                            item.isStrandedInCloud -> date
                            item.attempts > 0 -> "$date · ${if (item.attempts == 1) "1 try" else "${item.attempts} tries"}"
                            else -> date
                        }
                        Column {
                            Text(
                                if (item.isStrandedInCloud) "Incomplete copy in $libraryName" else item.lastError ?: "Upload failed",
                                color = if (item.isStrandedInCloud) Lelvo.colors.orange else Lelvo.colors.red,
                            )
                            Text(meta, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    },
                    trailingContent = {
                        val isLowSpace = !item.isStrandedInCloud && item.lastError?.startsWith("Not enough free space") == true
                        val canDelete = item.localId != null && android.os.Build.VERSION.SDK_INT >= 30
                        if (isLowSpace || canDelete) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                if (isLowSpace) {
                                    IconButton(onClick = { showSpaceInfo = true }) {
                                        Icon(painterResource(R.drawable.ic_info), contentDescription = "Why backup needs temporary space")
                                    }
                                }
                                if (canDelete) {
                                    val id = item.localId!!
                                    IconButton(onClick = {
                                        scope.launch {
                                            val uri = withContext(Dispatchers.IO) { app.backup.phone.file(id)?.uri } ?: return@launch
                                            pendingDelete = item
                                            val pi = android.provider.MediaStore.createTrashRequest(context.contentResolver, listOf(uri), true)
                                            trash.launch(androidx.activity.result.IntentSenderRequest.Builder(pi.intentSender).build())
                                        }
                                    }) { Icon(painterResource(R.drawable.ic_delete), contentDescription = "Delete from this phone") }
                                }
                            }
                        }
                    },
                )
            }
        }
    }
}

/** Photos set aside as unreadable (iOS `SkippedPhotosView`). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SkippedScreen(app: LelvoApp, onBack: () -> Unit, modifier: Modifier) {
    BackHandler(onBack = onBack)
    val scope = rememberCoroutineScope()
    var rows by remember { mutableStateOf<List<IgnoredAssetRow>>(emptyList()) }
    var loaded by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    val format = remember { DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT) }
    LaunchedEffect(Unit) {
        rows = withContext(Dispatchers.IO) { app.store.ignoredAssets() }
        loaded = true
    }
    fun tryAgain(chosen: List<IgnoredAssetRow>) {
        busy = true
        scope.launch {
            val ids = chosen.map { it.localId }
            withContext(Dispatchers.IO) {
                ids.forEach { app.store.unignoreAsset(it) }
                app.backup.enqueue(ids)
            }
            app.startBackup(includeNew = false)
            Messages.show(Messages.Style.Info, "Trying ${ids.size} photo${if (ids.size == 1) "" else "s"} again", "Progress is on the Backup page.")
            rows = withContext(Dispatchers.IO) { app.store.ignoredAssets() }
            busy = false
        }
    }
    Scaffold(modifier, topBar = {
        TopAppBar(
            title = { Text("Skipped photos") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), contentDescription = "Back") } },
        )
    }) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            if (rows.isNotEmpty()) item("retry") {
                OutlinedButton(onClick = { tryAgain(rows) }, enabled = !busy, modifier = Modifier.fillMaxWidth().padding(16.dp)) {
                    Text("Try all again")
                }
                Text(
                    "These photos couldn't be read, so automatic backup and Retry skip them until they change. Try again if you fixed the file.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                )
            }
            if (loaded && rows.isEmpty()) item("empty") {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("Nothing skipped", style = MaterialTheme.typography.titleMedium)
                    Text("When a photo on this phone can't be read, Lelvo sets it aside here instead of failing forever.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                }
            }
            items(rows, key = { it.localId }) { row ->
                ListItem(
                    headlineContent = { Text(row.reason) },
                    supportingContent = {
                        Text(format.format(java.util.Date(row.ignoredAt * 1000)), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    },
                    trailingContent = {
                        TextButton(onClick = { tryAgain(listOf(row)) }, enabled = !busy) { Text("Try again") }
                    },
                )
            }
        }
    }
}

@Composable
private fun AutomaticBackupOffer(onTurnOn: () -> Unit, onNotNow: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
        Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surfaceVariant) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Back up new photos automatically", style = MaterialTheme.typography.titleMedium)
                Text("Lelvo can back up new photos soon after you take them.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(onClick = onTurnOn) { Text("Turn on") }
                    TextButton(onClick = onNotNow) { Text("Not now") }
                }
            }
        }
    }
}

@Composable
private fun SummaryStatColumn(
    title: String,
    count: Int,
    modifier: Modifier = Modifier,
    tint: Color = MaterialTheme.colorScheme.onSurface,
) {
    Column(
        modifier = modifier,
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(
            text = count.toString(),
            style = MaterialTheme.typography.titleMedium,
            color = tint,
            maxLines = 1,
        )
        Text(
            text = title,
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
        )
    }
}

/** Named screen-awake holds so Backup, Save All and Second Copy never clear each other's FLAG_KEEP_SCREEN_ON. */
internal object KeepScreenOnHold {
    private val owners = mutableSetOf<String>()
    fun set(window: android.view.Window?, owner: String, on: Boolean) {
        if (on) owners.add(owner) else owners.remove(owner)
        if (owners.isNotEmpty()) {
            window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window?.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }
}
