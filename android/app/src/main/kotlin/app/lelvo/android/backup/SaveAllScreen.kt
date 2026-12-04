package app.lelvo.android.backup

import android.os.StatFs
import android.text.format.Formatter
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.shell.Messages
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.session.TelegramErrors
import app.lelvo.core.storage.StorageError
import app.lelvo.core.support.AppLog
import app.lelvo.data.media.MediaException
import app.lelvo.data.media.OutOfSpaceException
import app.lelvo.data.media.PhoneSaver
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.IOException
import kotlin.math.roundToInt

/**
 * Save everything to the phone (iOS `SaveAllToPhotosView`): every item only in the Telegram library goes back to this
 * phone's photos with its date, one at a time, linked to its backup. Nothing is removed from Telegram.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SaveAllScreen(app: LelvoApp, onBack: () -> Unit, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<LibraryItem>?>(null) }
    var free by remember { mutableStateOf(Long.MAX_VALUE) }
    var job by remember { mutableStateOf<Job?>(null) }
    var done by remember { mutableIntStateOf(0) }
    var currentFilename by remember { mutableStateOf("") }
    var currentProgress by remember { mutableFloatStateOf(0f) }
    var waitMessage by remember { mutableStateOf<String?>(null) }
    var failures by remember { mutableStateOf<List<String>>(emptyList()) }
    var confirm by remember { mutableStateOf(false) }
    var confirmExit by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }

    val running = job != null
    val handleBack = { if (running) confirmExit = true else onBack() }
    BackHandler(onBack = handleBack)

    LaunchedEffect(reload) {
        items = withContext(Dispatchers.IO) {
            // Locked Folder items stay inside Lelvo and must not be dumped into the unlocked gallery.
            val all = app.store.items(ItemStatus.BackedUp).filter { it.parts["o"]?.isNotEmpty() == true && !it.locked }
            // On this phone already: its own photo, or a copy linked to it.
            val aliases = app.store.aliases()
            val onPhone = app.backup.phone.files(all.mapNotNull { it.localId } + aliases.keys).keys
            val aliased = aliases.filterKeys { it in onPhone }.values.toSet()
            free = runCatching { StatFs(context.filesDir.path).availableBytes }.getOrDefault(Long.MAX_VALUE)
            all.filter { it.id !in aliased && it.localId?.let(onPhone::contains) != true }.sortedByDescending { it.createdAt ?: 0 }
        }
    }
    val list = items.orEmpty()
    val needed = list.sumOf { it.fileSize }
    // Match PhoneSaver's working-space check: the largest item's temp download plus PhoneSaver.MARGIN.
    val workingMargin = (list.maxOfOrNull { it.fileSize } ?: 0L) + PhoneSaver.MARGIN
    val shortBy = (needed + workingMargin - free).takeIf { it > 0L && free != Long.MAX_VALUE }

    // Android may stop work soon after the screen locks; the screen staying on keeps it going, as on iOS.
    if (running) DisposableEffect(Unit) {
        val window = (context as? android.app.Activity)?.window
        KeepScreenOnHold.set(window, "saveAll", true)
        onDispose { KeepScreenOnHold.set(window, "saveAll", false) }
    }

    fun floodWaitSeconds(e: Throwable): Int? = when (e) {
        is StorageError.RateLimited -> maxOf(1, e.retryAfterSeconds)
        else -> TelegramErrors.floodWaitSeconds(e.message ?: "")?.let { maxOf(1, it) }
    }

    fun stopReasonFor(e: Throwable): String? = when (e) {
        is OutOfSpaceException -> "Not enough free space left on this phone."
        is StorageError.NetworkUnavailable -> "Lost connection to ${app.library.words.name}."
        is StorageError.AuthExpired,
        is StorageError.AuthRevoked,
        is StorageError.NoLibrary,
        is StorageError.LibraryUnavailable,
        -> e.message ?: "Couldn't reach ${app.library.words.yourLibrary}."
        is MediaException -> when {
            e === MediaException.offline -> "Lost connection to ${app.library.words.name}."
            e === MediaException.locked -> e.message
            else -> null
        }
        is IOException -> if (e.message?.contains("ENOSPC", ignoreCase = true) == true ||
            e.message?.contains("No space left", ignoreCase = true) == true
        ) "Not enough free space left on this phone." else null
        else -> null
    }

    fun run() {
        job = scope.launch {
            done = 0
            currentFilename = ""
            currentProgress = 0f
            waitMessage = null
            failures = emptyList()
            var saved = 0
            var stopReason: String? = null
            val total = list.size
            val started = System.currentTimeMillis()
            AppLog.info("Save all to the phone: $total items, ${needed shr 20} MB")
            try {
                itemLoop@ for (item in list) {
                    currentFilename = item.filename
                    currentProgress = 0f
                    waitMessage = null
                    var floodWaits = 0
                    while (true) {
                        try {
                            app.saver.save(item) { frac -> currentProgress = frac }
                            saved++
                            done++
                            break
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            val wait = floodWaitSeconds(e)
                            if (wait != null && floodWaits < 3) {
                                floodWaits++
                                app.backup.holdForFlood(wait)
                                waitMessage = "Waiting $wait s for ${app.library.words.name}…"
                                delay(wait * 1000L)
                                waitMessage = null
                                continue
                            }
                            val reason = stopReasonFor(e)
                            if (reason != null) {
                                stopReason = reason
                                break@itemLoop
                            }
                            failures = failures + "${item.filename}: ${e.message ?: "Couldn't save"}"
                            done++
                            break
                        }
                    }
                }
            } finally {
                val stopped = done < total || stopReason != null
                AppLog.info("Save all to the phone finished: $saved saved, ${failures.size} failed${if (stopped) ", stopped" else ""} in ${(System.currentTimeMillis() - started) / 1000} s")
                val (title, message) = saveAllSummary(
                    saved = saved,
                    failed = failures.size,
                    total = total,
                    stopped = stopped,
                    stopReason = stopReason,
                    libraryName = app.library.words.yourLibrary,
                )
                Messages.show(
                    if (failures.isEmpty() && stopReason == null) Messages.Style.Success else Messages.Style.Failure,
                    title,
                    message,
                )
                currentFilename = ""
                currentProgress = 0f
                waitMessage = null
                job = null
                reload++
            }
        }
    }

    Scaffold(modifier, topBar = {
        TopAppBar(title = { Text("Save all to this phone") },
            navigationIcon = { IconButton(onClick = handleBack) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") } })
    }) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            item("intro") {
                Note("Save every photo and video that's only in ${app.library.words.yourLibrary} back to this phone, with their dates. Nothing is removed from ${app.library.words.name}.")
                ValueRow("Only in ${app.library.words.yourLibrary}", items?.size?.let { "%,d".format(it) } ?: "…")
                ValueRow("Space needed", Formatter.formatShortFileSize(context, needed))
                if (free != Long.MAX_VALUE) ValueRow("Free on this phone", Formatter.formatShortFileSize(context, free))
                if (shortBy != null) Note("Not enough space: free up ${Formatter.formatShortFileSize(context, shortBy)} more first, or save a few at a time from the grid.")
            }
            item("actions") {
                Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (running) {
                        val progressValue = ((done + currentProgress) / maxOf(1, list.size)).coerceIn(0f, 1f)
                        LinearProgressIndicator(progress = { progressValue }, modifier = Modifier.fillMaxWidth())
                        Text("Saving ${minOf(done + 1, list.size)} of ${list.size}…", style = MaterialTheme.typography.bodySmall)
                        val detail = waitMessage ?: currentFilename.takeIf { it.isNotEmpty() }?.let { name ->
                            val pct = (currentProgress * 100f).roundToInt()
                            if (pct in 1..99) "$name · $pct%" else name
                        }
                        if (detail != null) {
                            Text(
                                detail,
                                style = MaterialTheme.typography.bodySmall,
                                color = if (waitMessage != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        OutlinedButton(onClick = { job?.cancel() }, modifier = Modifier.fillMaxWidth()) { Text("Stop") }
                    } else {
                        Button(onClick = { confirm = true }, enabled = list.isNotEmpty() && shortBy == null, modifier = Modifier.fillMaxWidth()) {
                            Text("Save ${"%,d".format(list.size)} to this phone")
                        }
                    }
                }
                Note("Keep Lelvo open while it saves. If it stops, tap again: what's already saved is skipped.")
            }
            if (failures.isNotEmpty()) {
                item("failedHeader") { Header("${failures.size} couldn't be saved") }
                items(failures.take(50)) { ListItem(headlineContent = { Text(it, color = MaterialTheme.colorScheme.error) }) }
                if (failures.size > 50) {
                    item("failedMore") { Note("…and ${"%,d".format(failures.size - 50)} more") }
                }
            }
        }
    }
    if (confirm) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text("Save ${"%,d".format(list.size)} items to this phone?") },
        text = { Text("They download from ${app.library.words.yourLibrary}, ${Formatter.formatShortFileSize(context, needed)} in all.") },
        confirmButton = { TextButton(onClick = { confirm = false; run() }) { Text("Save") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } },
    )
    if (confirmExit) AlertDialog(
        onDismissRequest = { confirmExit = false },
        title = { Text("Stop saving?") },
        text = { Text("What's already saved stays on this phone. You can tap Save again later to continue with the rest.") },
        confirmButton = {
            TextButton(onClick = {
                confirmExit = false
                job?.cancel()
                onBack()
            }) { Text("Stop") }
        },
        dismissButton = { TextButton(onClick = { confirmExit = false }) { Text("Keep saving") } },
    )
}

internal fun saveAllSummary(
    saved: Int,
    failed: Int,
    total: Int,
    stopped: Boolean,
    stopReason: String?,
    libraryName: String,
): Pair<String, String> {
    if (stopped) {
        val title = if (stopReason != null) "Paused" else "Stopped"
        if (stopReason != null) {
            val progress = if (saved > 0) "$saved of $total saved so far. Tap Save again to continue." else "Tap Save again when ready."
            return title to "$stopReason $progress"
        }
        if (saved == 0) return title to "Nothing was saved yet. Tap Save again to start."
        return title to "$saved of $total saved to this phone. Tap Save again to continue with the rest."
    }
    if (failed == 0) return "Saved $saved to this phone" to "They're in your photos, linked to your backup."
    if (saved == 0) {
        val noun = if (failed == 1) "this item" else "$failed items"
        return "Couldn't save $noun" to "See the list below. They're still in $libraryName."
    }
    return "Saved $saved to this phone" to "$failed couldn't be saved; see the list below. Tap Save again to retry."
}
