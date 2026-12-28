package app.lelvo.android.backup

import android.app.Activity
import android.content.ContentUris
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Surface
import androidx.compose.material3.TextButton
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import app.lelvo.android.media.VideoDecoders
import coil3.compose.AsyncImage
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.brand.CatchingBurst
import app.lelvo.android.brand.CatchingMark
import app.lelvo.android.brand.CatchingStatus
import app.lelvo.android.media.PhoneThumbnail
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.ui.PlusBadge
import app.lelvo.data.PlusFeature
import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore
import app.lelvo.android.ui.theme.rememberReduceMotion
import coil3.SingletonImageLoader
import coil3.request.ImageRequest
import coil3.request.SuccessResult
import coil3.toBitmap
import app.lelvo.android.shell.Messages
import app.lelvo.core.backup.FreeUpSpace
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Free up space (iOS `FreeUpSpaceView`): removes photos already safely backed up from the phone. Every item is checked
 * in Telegram first; the removal is Android's own trash prompt, so nothing goes without the user's yes, and Android
 * keeps them in its trash for 30 days. They stay in Lelvo as cloud items.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun FreeUpSpaceScreen(app: LelvoApp, onBack: () -> Unit, modifier: Modifier = Modifier) {
    BackHandler(onBack = onBack)
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val service = app.freeUpSpace
    val isPlus by app.plus.isPlus.collectAsState()
    var showPaywall by remember { mutableStateOf(false) }
    var candidates by remember { mutableStateOf<List<LibraryItem>?>(null) }
    var verified by remember { mutableStateOf<List<LibraryItem>>(emptyList()) }
    var checked by remember { mutableIntStateOf(0) }
    var checking by remember { mutableStateOf<Job?>(null) }
    var removing by remember { mutableStateOf<List<LibraryItem>>(emptyList()) }
    var freed by remember { mutableStateOf<Pair<Int, Long>?>(null) }
    // The freed space counts up while the removed photos fly into the cloud (iOS `showFreed`).
    val shownBytes = remember { Animatable(0f) }
    var burst by remember { mutableStateOf<CatchingBurst?>(null) }
    var previews by remember { mutableStateOf<Map<String, Any>>(emptyMap()) }
    val reduceMotion = rememberReduceMotion()
    var reload by remember { mutableIntStateOf(0) }
    var sortMode by remember { mutableStateOf("largest") }
    var previewItem by remember { mutableStateOf<Pair<LibraryItem, Boolean>?>(null) } // item to isPeek

    LaunchedEffect(reload) {
        val found = service.candidates()
        candidates = found
        val now = System.currentTimeMillis()
        verified = found.filter { FreeUpSpace.isFreshlyVerified(it, now) }
    }

    val trash = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
        val asked = removing
        val pictures = previews
        removing = emptyList()
        previews = emptyMap()
        if (r.resultCode != Activity.RESULT_OK) return@rememberLauncherForActivityResult
        scope.launch {
            val ids = asked.mapNotNull { it.localId }
            val still = withContext(Dispatchers.IO) { service.stillOnPhone(ids) }
            val gone = asked.filter { it.localId !in still }
            AppLog.info("Freed up space: moved ${gone.size} items to the phone's trash")
            val bytes = FreeUpSpace.bytes(gone)
            freed = gone.size to bytes
            if (gone.isNotEmpty()) haptics.performHapticFeedback(HapticFeedbackType.Confirm)
            burst = gone.mapNotNull { it.localId?.let(pictures::get) }.takeIf { it.isNotEmpty() }?.let(::CatchingBurst)
            reload++
            shownBytes.snapTo(0f)
            shownBytes.animateTo(bytes.toFloat(), tween(700, easing = { 1 - (1 - it) * (1 - it) * (1 - it) }))
        }
    }

    var removingBusy by remember { mutableStateOf(false) }

    fun remove() {
        if (removingBusy) return
        removingBusy = true
        scope.launch {
            try {
                // Slice to Android's 400-URI Binder batch limit BEFORE re-verifying against Telegram/Drive.
                val candidates = verified.take(400)
                val safe = service.safeToRemove(candidates)
                if (safe.isEmpty()) { Messages.show(Messages.Style.Info, "Nothing to remove", "Check what's safe to remove again."); return@launch }
                if (Build.VERSION.SDK_INT < 30) { Messages.show(Messages.Style.Info, "Removing needs Android 11 or later"); return@launch }
                val batch = safe
                val uris = withContext(Dispatchers.IO) { service.files(batch).map { it.uri } }
                if (uris.isEmpty()) { Messages.show(Messages.Style.Info, "Nothing to remove", "Those items are already off this phone."); reload++; return@launch }
                removing = batch
                // Small pictures of the first few, loaded now: once in the trash, the phone no longer hands them out.
                if (!reduceMotion) previews = withContext(Dispatchers.IO) {
                    val loader = SingletonImageLoader.get(context)
                    batch.take(8).mapNotNull { item ->
                        val id = item.localId ?: return@mapNotNull null
                        val uri = app.photos.uris(listOf(id)).firstOrNull() ?: return@mapNotNull null
                        val image = (loader.execute(ImageRequest.Builder(context).data(PhoneThumbnail(uri)).size(120).build()) as? SuccessResult)?.image
                        image?.let { id to it.toBitmap() }
                    }.toMap()
                }
                trash.launch(IntentSenderRequest.Builder(MediaStore.createTrashRequest(context.contentResolver, uris, true).intentSender).build())
            } catch (e: IllegalStateException) {
                Messages.show(Messages.Style.Failure, "Couldn't check your library", e.message)
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                Messages.show(Messages.Style.Failure, "Couldn't remove items", e.message)
            } finally {
                removingBusy = false
            }
        }
    }

    Scaffold(modifier, topBar = {
        TopAppBar(title = { Text("Free up space") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") } })
    }) { padding ->
        val list = candidates
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            item("intro") {
                Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    val f = freed
                    CatchingMark(if (f == null) CatchingStatus.Idle else CatchingStatus.Complete, width = 84.dp, burst = burst, modifier = Modifier.padding(top = 6.dp))
                    if (f != null) {
                        Text(
                            Formatter.formatShortFileSize(context, shownBytes.value.toLong()),
                            style = MaterialTheme.typography.headlineLarge.copy(fontWeight = FontWeight.Bold, fontFeatureSettings = "tnum"),
                            color = MaterialTheme.colorScheme.primary, textAlign = TextAlign.Center,
                            modifier = Modifier.semantics { contentDescription = "Freed ${Formatter.formatShortFileSize(context, f.second)}" },
                        )
                    } else {
                        Text("Free up space on this phone", style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
                    }
                    Text(
                        if (f != null) "Freed from ${"%,d".format(f.first)} item${if (f.first == 1) "" else "s"}. They're still in ${app.library.words.yourLibrary} and in Lelvo. Empty the trash in your gallery app to get the space back now."
                        else "Remove photos and videos from this phone that are already safely backed up, to get storage back. They stay in Lelvo, and you can save any of them back anytime.",
                        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center,
                    )
                }
            }
            item("counts") {
                HorizontalDivider()
                ValueRow("Backed up and on this phone", list?.size?.let { "%,d".format(it) } ?: "…")
                ValueRow("Checked, safe to remove", "%,d".format(verified.size))
                ValueRow("Space you can free", Formatter.formatShortFileSize(context, FreeUpSpace.bytes(verified)))
                Note("Before anything is offered, Lelvo checks in ${app.library.words.name} that every part of it is really there. Items not fully backed up, or changed after their backup, are never offered. Keep a second copy of anything you can't afford to lose: ${app.library.words.name} can suspend or close accounts under its own terms.")
            }
            item("actions") {
                Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (checking != null && list != null) {
                        LinearProgressIndicator(progress = { checked.toFloat() / maxOf(1, list.size) }, modifier = Modifier.fillMaxWidth())
                        Text("Checking $checked of ${list.size}…", style = MaterialTheme.typography.bodySmall)
                        OutlinedButton(onClick = { checking?.cancel(); checking = null }, modifier = Modifier.fillMaxWidth()) { Text("Stop") }
                    } else {
                        OutlinedButton(
                            onClick = {
                                checking = scope.launch {
                                    val all = list.orEmpty()
                                    checked = 0
                                    val now = System.currentTimeMillis()
                                    val ok = ArrayList<LibraryItem>()
                                    // Drive answers for the whole library in a few calls; Telegram is asked item by item.
                                    val known = try {
                                        service.describeParts(all)
                                    } catch (e: kotlinx.coroutines.CancellationException) {
                                        throw e
                                    } catch (e: Exception) {
                                        Messages.show(Messages.Style.Failure, "Couldn't check ${app.library.words.yourLibrary}", e.message ?: "Check your connection and try again.")
                                        checking = null
                                        return@launch
                                    }
                                    for (item in all) {
                                        // Freshly verified items were intentionally skipped by describeParts(); keep them verified.
                                        if (FreeUpSpace.isFreshlyVerified(item, now) || service.verify(item, known)) ok += item
                                        checked++
                                        verified = ok.toList()
                                    }
                                    checking = null
                                    reload++
                                }
                            },
                            enabled = !list.isNullOrEmpty() && !removingBusy, modifier = Modifier.fillMaxWidth(),
                        ) { Text("Check what's safe to remove") }
                        if (verified.isNotEmpty()) {
                            val needsPlus = PlusStore.OFFERED && PlusReleaseFlags.FREE_UP_SPACE && !isPlus
                            Button(
                                onClick = { if (needsPlus) showPaywall = true else remove() },
                                enabled = !removingBusy,
                                modifier = Modifier.fillMaxWidth(),
                                colors = if (needsPlus) {
                                    ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.primary)
                                } else {
                                    ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                                },
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Text(if (removingBusy) "Preparing…" else "Remove ${"%,d".format(verified.size)} item${if (verified.size == 1) "" else "s"} (${Formatter.formatShortFileSize(context, FreeUpSpace.bytes(verified))})")
                                    if (needsPlus) PlusBadge()
                                }
                            }
                        }
                    }
                }
                Note("Android asks you to confirm. Removed items go to the trash on this phone for 30 days; empty it to get the space back right away. They stay in Lelvo as cloud items.")
            }
            if (verified.isNotEmpty()) {
                item("safeHeader") {
                    Header("Safe to remove")
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        FilterChip(selected = sortMode == "largest", onClick = { sortMode = "largest" }, label = { Text("Largest") })
                        FilterChip(selected = sortMode == "longest", onClick = { sortMode = "longest" }, label = { Text("Longest videos") })
                        FilterChip(selected = sortMode == "newest", onClick = { sortMode = "newest" }, label = { Text("Newest") })
                    }
                }
                val displayed = when (sortMode) {
                    "longest" -> verified.filter { (it.duration ?: 0.0) > 0.0 }.sortedByDescending { it.duration ?: 0.0 }
                    "newest" -> verified.sortedByDescending { it.createdAt ?: 0L }
                    else -> verified.sortedByDescending { it.fileSize + (it.pairedVideoSize ?: 0L) }
                }
                items(displayed.take(200), key = { it.id }) { item ->
                    val isVideo = (item.duration ?: 0.0) > 0.0
                    val dur = item.duration?.takeIf { it > 0.0 }?.let { DateUtils.formatElapsedTime(Math.round(it)) }
                    val localUri = remember(item.localId, isVideo) { localContentUri(item.localId, isVideo) }
                    ListItem(
                        leadingContent = localUri?.let { uri ->
                            {
                                Box(
                                    Modifier
                                        .size(width = 56.dp, height = 44.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(MaterialTheme.colorScheme.surfaceVariant)
                                        .combinedClickable(
                                            onClick = { previewItem = item to false },
                                            onLongClick = { previewItem = item to true },
                                        )
                                        .semantics { contentDescription = if (isVideo) "Preview video" else "Preview photo" },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    AsyncImage(
                                        PhoneThumbnail(uri),
                                        contentDescription = null,
                                        contentScale = ContentScale.Crop,
                                        modifier = Modifier.fillMaxSize(),
                                    )
                                    if (isVideo) {
                                        Box(
                                            Modifier
                                                .size(22.dp)
                                                .background(Color.Black.copy(alpha = 0.55f), CircleShape),
                                            contentAlignment = Alignment.Center,
                                        ) {
                                            Icon(
                                                painterResource(R.drawable.ic_play),
                                                contentDescription = null,
                                                tint = Color.White,
                                                modifier = Modifier.size(12.dp),
                                            )
                                        }
                                    }
                                }
                            }
                        },
                        headlineContent = { Text(item.filename, maxLines = 1) },
                        supportingContent = dur?.let { { Text(it) } },
                        trailingContent = { Text(Formatter.formatShortFileSize(context, item.fileSize + (item.pairedVideoSize ?: 0))) },
                        modifier = if (localUri != null) {
                            Modifier.combinedClickable(
                                onClick = { previewItem = item to false },
                                onLongClick = { previewItem = item to true },
                            )
                        } else Modifier,
                    )
                }
                if (displayed.size > 200) item("more") { Note("…and ${displayed.size - 200} more") }
            }
        }
    }
    previewItem?.let { (item, isPeek) ->
        val isVideo = (item.duration ?: 0.0) > 0.0
        val uri = localContentUri(item.localId, isVideo)
        if (uri != null) {
            FreeUpItemPreviewDialog(
                item = item,
                uri = uri,
                isVideo = isVideo,
                isPeek = isPeek,
                onOpenFull = { previewItem = item to false },
                onDismiss = { previewItem = null },
            )
        } else {
            previewItem = null
        }
    }
    if (showPaywall) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.FreeUpSpace,
            onDismiss = { showPaywall = false },
        )
    }
}

private fun localContentUri(localId: String?, isVideo: Boolean): Uri? {
    val id = localId?.toLongOrNull() ?: return null
    val base = if (isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
    return ContentUris.withAppendedId(base, id)
}

@Composable
private fun FreeUpItemPreviewDialog(
    item: LibraryItem,
    uri: Uri,
    isVideo: Boolean,
    isPeek: Boolean,
    onOpenFull: () -> Unit,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val player = if (isVideo) {
        remember(item.id, isPeek) {
            ExoPlayer.Builder(context, VideoDecoders.renderers(context))
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(C.USAGE_MEDIA)
                        .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                        .build(),
                    !isPeek,
                )
                .setHandleAudioBecomingNoisy(true)
                .build()
                .apply {
                    setMediaItem(MediaItem.fromUri(uri))
                    repeatMode = if (isPeek) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
                    volume = if (isPeek) 0f else 1f
                    playWhenReady = true
                    prepare()
                }
        }
    } else null

    if (player != null) {
        val lifecycle = LocalLifecycleOwner.current.lifecycle
        DisposableEffect(player, lifecycle) {
            val observer = LifecycleEventObserver { _, e ->
                if (e == Lifecycle.Event.ON_STOP) player.pause()
            }
            lifecycle.addObserver(observer)
            onDispose {
                lifecycle.removeObserver(observer)
                player.release()
            }
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = isPeek),
    ) {
        if (isPeek) {
            Surface(
                shape = RoundedCornerShape(20.dp),
                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                tonalElevation = 6.dp,
            ) {
                Column(Modifier.fillMaxWidth()) {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .aspectRatio(16f / 10f)
                            .background(Color.Black),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (player != null) {
                            AndroidView(
                                factory = { ctx ->
                                    PlayerView(ctx).apply {
                                        useController = false
                                        this.player = player
                                    }
                                },
                                modifier = Modifier.fillMaxSize(),
                            )
                        } else {
                            AsyncImage(
                                uri,
                                contentDescription = item.filename,
                                contentScale = ContentScale.Fit,
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                    Text(
                        "${item.filename} · ${Formatter.formatShortFileSize(context, item.fileSize + (item.pairedVideoSize ?: 0))}",
                        style = MaterialTheme.typography.bodyMedium,
                        maxLines = 1,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                    )
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp),
                        horizontalArrangement = Arrangement.End,
                    ) {
                        TextButton(onClick = onOpenFull) { Text(if (isVideo) "Play" else "Open") }
                        TextButton(onClick = onDismiss) { Text("Close") }
                    }
                }
            }
        } else {
            Surface(modifier = Modifier.fillMaxSize(), color = Color.Black) {
                Column(Modifier.fillMaxSize()) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        IconButton(onClick = onDismiss) {
                            Icon(painterResource(R.drawable.ic_close), "Close", tint = Color.White)
                        }
                        Text(item.filename, style = MaterialTheme.typography.titleSmall, color = Color.White, maxLines = 1)
                        Text(
                            Formatter.formatShortFileSize(context, item.fileSize + (item.pairedVideoSize ?: 0)),
                            style = MaterialTheme.typography.labelMedium,
                            color = Color.LightGray,
                        )
                    }
                    Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                        if (player != null) {
                            AndroidView(
                                factory = { ctx ->
                                    PlayerView(ctx).apply {
                                        useController = true
                                        this.player = player
                                    }
                                },
                                modifier = Modifier.fillMaxSize(),
                            )
                        } else {
                            AsyncImage(
                                uri,
                                contentDescription = item.filename,
                                contentScale = ContentScale.Fit,
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun ValueRow(title: String, value: String) {
    ListItem(headlineContent = { Text(title) }, trailingContent = { Text(value, style = MaterialTheme.typography.bodyLarge) })
}

@Composable
internal fun Note(text: String) {
    Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
}

@Composable
internal fun Header(text: String) {
    Text(text, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp))
}
