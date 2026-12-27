package app.lelvo.android.backup

import android.app.Activity
import android.os.Build
import android.provider.MediaStore
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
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
import app.lelvo.android.BuildConfig
import app.lelvo.android.LelvoApp
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.data.PlusFeature
import app.lelvo.android.R
import app.lelvo.android.media.CloudThumbnail
import app.lelvo.android.media.PhoneThumbnail
import app.lelvo.android.media.VideoDecoders
import app.lelvo.android.shell.Messages
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.tabular
import app.lelvo.core.backup.CloudDuplicateGroup
import app.lelvo.core.backup.SmartCleanupPolicy
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.support.AppLog
import app.lelvo.core.index.ItemStatus
import app.lelvo.data.backup.SimilarPhotosService
import app.lelvo.data.backup.SmartCleanupService
import app.lelvo.data.backup.Duplicates
import coil3.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Smart cleanup (iOS `DuplicatesView`): exact duplicates free; similar / screenshots / large videos need Plus.
 * Nothing is removed without a tap; one copy of everything always stays.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun DuplicatesScreen(app: LelvoApp, onBack: () -> Unit, modifier: Modifier = Modifier) {
    BackHandler(onBack = onBack)
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val service = app.duplicates
    var messages by remember { mutableStateOf<List<Long>>(emptyList()) }
    var cloud by remember { mutableStateOf<List<CloudDuplicateGroup>>(emptyList()) }
    var phone by remember { mutableStateOf<List<Duplicates.PhoneGroup>>(emptyList()) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    var loading by remember { mutableStateOf(true) }
    var busy by remember { mutableStateOf(false) }
    var confirmCloud by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }
    var asked by remember { mutableStateOf<List<String>>(emptyList()) }
    var similar by remember { mutableStateOf<List<SimilarPhotosService.Group>>(emptyList()) }
    var similarExtraBytes by remember { mutableStateOf(0L) }
    var similarProgress by remember { mutableStateOf<Pair<Int, Int>?>(0 to 0) }
    var similarPass by remember { mutableIntStateOf(0) }
    var chosenSimilar by remember { mutableStateOf(setOf<String>()) }
    var confirmSimilar by remember { mutableStateOf(false) }
    var smart by remember { mutableStateOf(SmartCleanupService.Report()) }
    var selectedSmart by remember { mutableStateOf(setOf<String>()) }
    var confirmSmart by remember { mutableStateOf<List<SmartCleanupService.Item>?>(null) }
    var pendingSmartDelete by remember { mutableStateOf<List<SmartCleanupService.Item>>(emptyList()) }
    var previewVideo by remember { mutableStateOf<SmartCleanupService.Item?>(null) }
    var peekVideo by remember { mutableStateOf<SmartCleanupService.Item?>(null) }
    var previewPhoto by remember { mutableStateOf<SmartCleanupService.Item?>(null) }
    var screenshotLimit by remember { mutableIntStateOf(SmartCleanupPolicy.PAGE_SIZE) }
    var videoLimit by remember { mutableIntStateOf(SmartCleanupPolicy.PAGE_SIZE) }
    val isPlus by app.plus.isPlus.collectAsState()
    var openPlus by remember { mutableStateOf(false) }

    // Similar photos need Lelvo Plus (exact duplicates above stay free).
    LaunchedEffect(similarPass, isPlus) {
        if (!isPlus) {
            similar = emptyList()
            similarExtraBytes = 0L
            similarProgress = null
            return@LaunchedEffect
        }
        similarProgress = 0 to 0
        val found = app.similar.find(excludingLocalIds = app.lockedFolder.pendingLocalIds.value) { done, total ->
            similarProgress = done to total
        }
        similar = found
        similarExtraBytes = withContext(Dispatchers.IO) {
            val extras = found.flatMap { g -> g.entries.filter { it.id != g.best } }
            val phoneSizes = app.backup.phone.files(extras.mapNotNull { it.asset?.localId })
            extras.sumOf { e ->
                e.asset?.localId?.let { phoneSizes[it]?.size } ?: e.item?.fileSize ?: 0L
            }
        }
        chosenSimilar = chosenSimilar intersect found.flatMap { g -> g.entries.map { it.id } }.toSet()
        similarProgress = null
    }
    // Photos on this phone go to its trash first; if the prompt is cancelled, nothing is deleted anywhere.
    fun deleteCloudOnly(chosen: List<GalleryEntry>, onPhone: Int) = scope.launch {
        val cloudOnly = chosen.filter { it.asset == null }.mapNotNull { it.item }
        try {
            if (cloudOnly.isNotEmpty()) withContext(Dispatchers.IO) { app.sync.deleteFromCloud(cloudOnly) }
            Messages.show(Messages.Style.Success, "Deleted ${chosen.size} similar photo${if (chosen.size == 1) "" else "s"}",
                if (cloudOnly.isNotEmpty()) "You can get backups back from Collections › Recently Deleted for 30 days." else null)
            AppLog.info("Deleted $onPhone similar photos from this phone and moved ${cloudOnly.size} to Recently Deleted")
            chosenSimilar = emptySet()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Messages.show(Messages.Style.Failure, "Couldn't delete", e.message ?: "Check your connection and try again.")
        }
        similarPass++
    }
    var pendingSimilar by remember { mutableStateOf<List<GalleryEntry>>(emptyList()) }
    val trashSimilar = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
        val chosen = pendingSimilar
        pendingSimilar = emptyList()
        if (r.resultCode == Activity.RESULT_OK) deleteCloudOnly(chosen, chosen.count { it.asset != null })
    }

    LaunchedEffect(reload) {
        val lockedLocal = app.lockedFolder.pendingLocalIds.value + app.store.lockedLocalIds()
        messages = service.messageDuplicates()
        cloud = service.cloudGroups(excludingLocalIds = lockedLocal)
        phone = service.phoneGroups(excludingLocalIds = lockedLocal)
        selected = selected intersect phone.flatMap { g -> g.copies.map { it.localId } }.toSet()
        // Locked Folder photos never show in the cleanup lists: they'd be seen there without unlocking, and could be deleted.
        smart = app.smartCleanup.scan(excluding = lockedLocal)
        val smartIds = (smart.screenshots + smart.largeVideos).map { it.localId }.toSet()
        selectedSmart = selectedSmart intersect smartIds
        loading = false
    }
    val telegramExtra = cloud.sumOf { it.wastedBytes }
    val plusEstimate = SmartCleanupPolicy.estimatedReclaimBytes(
        screenshotsBytes = smart.screenshotsBytes,
        largeVideosBytes = smart.largeVideosBytes,
        burstBytes = smart.burstBytes,
        similarExtraBytes = similarExtraBytes,
        isPlus = isPlus,
        hasSimilarScan = similar.isNotEmpty(),
    )
    val trash = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
        val ids = asked
        if (r.resultCode == Activity.RESULT_OK) scope.launch {
            val n = service.forgetDeletedCopies(ids)
            Messages.show(Messages.Style.Success, "Moved $n cop${if (n == 1) "y" else "ies"} to the phone's trash")
            selected = emptySet()
            reload++
        }
    }

    Scaffold(modifier, topBar = {
        TopAppBar(title = { Text("Smart Cleanup") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") } })
    }) { padding ->
        LazyColumn(
            modifier = Modifier.fillMaxSize().padding(padding),
            contentPadding = PaddingValues(bottom = 24.dp),
        ) {
            if (loading) item("loading") {
                Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            } else if (messages.isEmpty() && cloud.isEmpty() && phone.isEmpty() && similar.isEmpty() && similarProgress == null && smart.isEmpty) item("empty") {
                Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("Looking good", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "No extra copies, screenshot clutter, or large videos found.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            if (telegramExtra > 0 || phone.isNotEmpty() || plusEstimate > 0) item("estimate") {
                Header("Space you can free")
                if (telegramExtra > 0) ListItem(
                    headlineContent = { Text("Extra copies in ${app.library.words.name}") },
                    trailingContent = { Text(Formatter.formatShortFileSize(context, telegramExtra), style = MaterialTheme.typography.bodyMedium.tabular()) },
                )
                if (phone.isNotEmpty()) ListItem(
                    headlineContent = { Text("Identical copies on this phone") },
                    trailingContent = { Text("${phone.sumOf { it.copies.size }}", style = MaterialTheme.typography.bodyMedium.tabular()) },
                )
                if (plusEstimate > 0) ListItem(
                    headlineContent = { Text(if (isPlus) "Smart cleanup" else "About this much with Plus") },
                    trailingContent = { Text(Formatter.formatShortFileSize(context, plusEstimate), style = MaterialTheme.typography.bodyMedium.tabular()) },
                )
                val selectedSmartBytes = (smart.screenshots + smart.largeVideos)
                    .filter { it.localId in selectedSmart }
                    .sumOf { it.bytes }
                if (isPlus && selectedSmartBytes > 0L) ListItem(
                    headlineContent = { Text("Selected to reclaim", color = MaterialTheme.colorScheme.primary) },
                    trailingContent = {
                        Text(
                            Formatter.formatShortFileSize(context, selectedSmartBytes),
                            style = MaterialTheme.typography.bodyMedium.tabular(),
                            color = MaterialTheme.colorScheme.primary,
                        )
                    },
                )
                if (!isPlus && plusEstimate > 0) ListItem(
                    headlineContent = { Text("Unlock Smart Cleanup") },
                    modifier = Modifier.clickable { openPlus = true },
                )
                Note(
                    if (isPlus) "Exact copies are free. Similar shots, screenshots and large videos are included with Lelvo Plus."
                    else "Exact copies are free. The estimate includes similar bursts, screenshots and large videos. Unlock with Lelvo Plus to review and delete.",
                )
            }
            if (!isPlus) item("plusSimilar") {
                HorizontalDivider()
                CleanupSectionHeader("Similar photos", showPlus = true)
                if (smart.burstExtras > 0) ListItem(
                    headlineContent = { Text("Possible burst extras") },
                    trailingContent = { Text("${smart.burstExtras} · ${Formatter.formatShortFileSize(context, smart.burstBytes)}", style = MaterialTheme.typography.bodyMedium.tabular()) },
                )
                ListItem(
                    headlineContent = { Text("Review similar photos with Plus") },
                    supportingContent = { Text("Bursts and near-duplicates. Exact copies above stay free.") },
                    modifier = Modifier.clickable { openPlus = true },
                )
            }
            if (smart.screenshots.isNotEmpty()) item("screenshots") {
                HorizontalDivider()
                CleanupSectionHeader("Screenshots", showPlus = !isPlus)
                ListItem(
                    headlineContent = { Text(if (smart.screenshots.size == 1) "1 item" else "${smart.screenshots.size} items") },
                    trailingContent = { Text(Formatter.formatShortFileSize(context, smart.screenshotsBytes), style = MaterialTheme.typography.bodyMedium.tabular()) },
                )
                if (!isPlus) ListItem(
                    headlineContent = { Text("Review with Plus") },
                    modifier = Modifier.clickable { openPlus = true },
                ) else {
                    val shownScreenshots = smart.screenshots.take(screenshotLimit)
                    shownScreenshots.forEach { item ->
                        val on = item.localId in selectedSmart
                        ListItem(
                            leadingContent = {
                                AsyncImage(
                                    PhoneThumbnail(item.uri),
                                    contentDescription = "Preview screenshot",
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier
                                        .size(48.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(MaterialTheme.colorScheme.surfaceVariant)
                                        .clickable { previewPhoto = item },
                                )
                            },
                            headlineContent = { Text(item.subtitle, style = MaterialTheme.typography.bodyLarge.tabular()) },
                            trailingContent = {
                                Icon(
                                    painterResource(if (on) R.drawable.ic_check_circle else R.drawable.ic_circle_outline),
                                    null, tint = if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            },
                            modifier = Modifier.clickable {
                                haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                                selectedSmart = if (on) selectedSmart - item.localId else selectedSmart + item.localId
                            },
                        )
                    }
                    if (smart.screenshots.size > shownScreenshots.size) {
                        TextButton(
                            onClick = { screenshotLimit += SmartCleanupPolicy.PAGE_SIZE },
                            modifier = Modifier.padding(horizontal = 16.dp),
                        ) {
                            Text("Show more (${smart.screenshots.size - shownScreenshots.size} left)")
                        }
                    }
                    val shownIds = shownScreenshots.map { it.localId }.toSet()
                    val allScreenshotsSelected = shownIds.isNotEmpty() && shownIds.all { it in selectedSmart }
                    val chosenScreenshots = smart.screenshots.filter { it.localId in selectedSmart }
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextButton(onClick = {
                            haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                            selectedSmart = if (allScreenshotsSelected) {
                                selectedSmart - smart.screenshots.map { it.localId }.toSet()
                            } else {
                                selectedSmart + shownIds
                            }
                        }) {
                            Text(
                                when {
                                    allScreenshotsSelected -> "Deselect all"
                                    smart.screenshots.size > shownScreenshots.size -> "Select ${shownScreenshots.size} shown"
                                    else -> "Select all"
                                },
                            )
                        }
                        TextButton(
                            onClick = { confirmSmart = chosenScreenshots },
                            enabled = chosenScreenshots.isNotEmpty(),
                        ) {
                            Text(
                                "Delete ${chosenScreenshots.size}",
                                color = if (chosenScreenshots.isEmpty()) Color.Unspecified else MaterialTheme.colorScheme.error,
                            )
                        }
                    }
                }
            }
            if (smart.largeVideos.isNotEmpty()) item("largeVideos") {
                HorizontalDivider()
                CleanupSectionHeader("Large videos", showPlus = !isPlus)
                ListItem(
                    headlineContent = { Text(if (smart.largeVideos.size == 1) "1 item" else "${smart.largeVideos.size} items") },
                    trailingContent = { Text(Formatter.formatShortFileSize(context, smart.largeVideosBytes), style = MaterialTheme.typography.bodyMedium.tabular()) },
                )
                if (!isPlus) ListItem(
                    headlineContent = { Text("Review with Plus") },
                    modifier = Modifier.clickable { openPlus = true },
                ) else {
                    val shownVideos = smart.largeVideos.take(videoLimit)
                    shownVideos.forEach { item ->
                        val on = item.localId in selectedSmart
                        ListItem(
                            leadingContent = {
                                Box(
                                    Modifier
                                        .size(width = 64.dp, height = 46.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(MaterialTheme.colorScheme.surfaceVariant)
                                        .combinedClickable(
                                            onClick = { previewVideo = item },
                                            onLongClick = { peekVideo = item },
                                        )
                                        .semantics { contentDescription = "Preview video" },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    AsyncImage(
                                        PhoneThumbnail(item.uri),
                                        contentDescription = null,
                                        contentScale = ContentScale.Crop,
                                        modifier = Modifier.fillMaxSize(),
                                    )
                                    Box(
                                        Modifier
                                            .size(24.dp)
                                            .background(Color.Black.copy(alpha = 0.55f), CircleShape),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Icon(
                                            painterResource(R.drawable.ic_play),
                                            contentDescription = null,
                                            tint = Color.White,
                                            modifier = Modifier.size(14.dp),
                                        )
                                    }
                                }
                            },
                            headlineContent = { Text(item.subtitle, style = MaterialTheme.typography.bodyLarge.tabular()) },
                            trailingContent = {
                                Icon(
                                    painterResource(if (on) R.drawable.ic_check_circle else R.drawable.ic_circle_outline),
                                    null, tint = if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            },
                            modifier = Modifier.clickable {
                                haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                                selectedSmart = if (on) selectedSmart - item.localId else selectedSmart + item.localId
                            },
                        )
                    }
                    if (smart.largeVideos.size > shownVideos.size) {
                        TextButton(
                            onClick = { videoLimit += SmartCleanupPolicy.PAGE_SIZE },
                            modifier = Modifier.padding(horizontal = 16.dp),
                        ) {
                            Text("Show more (${smart.largeVideos.size - shownVideos.size} left)")
                        }
                    }
                    val shownIds = shownVideos.map { it.localId }.toSet()
                    val allVideosSelected = shownIds.isNotEmpty() && shownIds.all { it in selectedSmart }
                    val chosenVideos = smart.largeVideos.filter { it.localId in selectedSmart }
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextButton(onClick = {
                            haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                            selectedSmart = if (allVideosSelected) {
                                selectedSmart - smart.largeVideos.map { it.localId }.toSet()
                            } else {
                                selectedSmart + shownIds
                            }
                        }) {
                            Text(
                                when {
                                    allVideosSelected -> "Deselect all"
                                    smart.largeVideos.size > shownVideos.size -> "Select ${shownVideos.size} shown"
                                    else -> "Select all"
                                },
                            )
                        }
                        TextButton(
                            onClick = { confirmSmart = chosenVideos },
                            enabled = chosenVideos.isNotEmpty(),
                        ) {
                            Text(
                                "Delete ${chosenVideos.size}",
                                color = if (chosenVideos.isEmpty()) Color.Unspecified else MaterialTheme.colorScheme.error,
                            )
                        }
                    }
                }
            }
            if (messages.isNotEmpty() || cloud.isNotEmpty()) {
                item("cloudHeader") { Header("In ${app.library.words.yourLibrary}") }
                if (messages.isNotEmpty()) item("messages") {
                    ListItem(headlineContent = { Text("${messages.size} extra upload${if (messages.size == 1) "" else "s"} of files that are already stored") })
                }
                items(cloud, key = { it.keep.id }) { g ->
                    ListItem(
                        headlineContent = { Text(g.keep.filename, maxLines = 1) },
                        supportingContent = { Text("Stored ${g.extras.size + 1} times · ${Formatter.formatShortFileSize(context, g.wastedBytes)} extra") },
                    )
                }
                item("cloudAction") {
                    Button(
                        onClick = { confirmCloud = true }, enabled = !busy,
                        colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                    ) { Text("Remove extra copies from ${app.library.words.name}") }
                    Note("One copy of each always stays, and photos on this phone stay linked to it.")
                }
            }
            if (phone.isNotEmpty()) {
                item("phoneHeader") { HorizontalDivider(); Header("On this phone") }
                items(phone, key = { it.item.id }) { g ->
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(g.item.filename, style = MaterialTheme.typography.bodyMedium)
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            g.original?.let { o -> item(o.localId) { Tile(o.uri, label = "Kept", selected = false, onClick = null) } }
                            items(g.copies, key = { it.localId }) { c ->
                                val on = c.localId in selected
                                Tile(c.uri, label = null, selected = on) { selected = if (on) selected - c.localId else selected + c.localId }
                            }
                        }
                    }
                }
                item("phoneActions") {
                    val allPhoneCopies = phone.flatMap { g -> g.copies.map { it.localId } }.toSet()
                    val allPhoneSelected = allPhoneCopies.isNotEmpty() && allPhoneCopies.all { it in selected }
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        TextButton(onClick = {
                            haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                            selected = if (allPhoneSelected) emptySet() else allPhoneCopies
                        }) { Text(if (allPhoneSelected) "Deselect all" else "Select all copies") }
                        TextButton(
                            enabled = selected.isNotEmpty() && Build.VERSION.SDK_INT >= 30,
                            onClick = {
                                val uris = phone.flatMap { it.copies }.filter { it.localId in selected }
                                asked = uris.map { it.localId }
                                app.lockedFolder.suppressNextBackgroundLock()
                                val pi = MediaStore.createTrashRequest(context.contentResolver, uris.map { it.uri }, true)
                                trash.launch(IntentSenderRequest.Builder(pi.intentSender).build())
                            },
                        ) { Text("Delete ${selected.size} from this phone", color = MaterialTheme.colorScheme.error) }
                    }
                    Note("Identical copies of photos that are already backed up. Deleting a copy moves it to the phone's trash; the backup isn't affected.")
                }
            }
            similarProgress?.let { (done, total) ->
                if (!loading) item("similarProgress") {
                    HorizontalDivider(); Header("Similar photos")
                    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text("Comparing photos taken close together…", style = MaterialTheme.typography.bodyMedium)
                        if (total > 0) {
                            LinearProgressIndicator(progress = { done / total.toFloat() }, modifier = Modifier.fillMaxWidth())
                            Text("$done of $total", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        } else {
                            LinearProgressIndicator(Modifier.fillMaxWidth())
                        }
                    }
                }
            }
            if (similarProgress == null && similar.isNotEmpty()) {
                item("similarHeader") { HorizontalDivider(); Header("Similar photos") }
                items(similar, key = { "s_" + it.id }) { g ->
                    LazyRow(Modifier.padding(vertical = 6.dp), contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 16.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        items(g.entries, key = { it.id }) { e ->
                            val on = e.id in chosenSimilar
                            SimilarTile(app, e, isBest = e.id == g.best, selected = on) {
                                chosenSimilar = if (on) chosenSimilar - e.id else chosenSimilar + e.id
                            }
                        }
                    }
                }
                item("similarActions") {
                    val safeExtras = similar.flatMap { g -> g.entries.filter { it.id != g.best && !it.notBackedUp }.map { it.id } }.toSet()
                    val allExtrasSelected = safeExtras.isNotEmpty() && safeExtras.all { it in chosenSimilar }
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        // Photos not backed up are never chosen for you: select them one by one if you mean it.
                        TextButton(
                            enabled = safeExtras.isNotEmpty() || chosenSimilar.isNotEmpty(),
                            onClick = {
                                haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                                chosenSimilar = if (allExtrasSelected) emptySet() else safeExtras
                            },
                        ) { Text(if (allExtrasSelected) "Deselect all" else "Select extras to delete") }
                        TextButton(enabled = chosenSimilar.isNotEmpty(), onClick = { confirmSimilar = true }) {
                            Text("Delete ${chosenSimilar.size}", color = if (chosenSimilar.isEmpty()) androidx.compose.ui.graphics.Color.Unspecified else MaterialTheme.colorScheme.error)
                        }
                    }
                    Note("Photos taken moments apart that look almost the same. The suggested one to keep is marked Best. " +
                        "Photos on this phone go to the phone's trash; photos only in ${app.library.words.yourLibrary} go to Recently Deleted in Lelvo.")
                }
            }
        }
    }
    previewPhoto?.let { item ->
        val selectedNow = item.localId in selectedSmart
        Dialog(
            onDismissRequest = { previewPhoto = null },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Surface(
                modifier = Modifier.fillMaxSize(),
                color = Color.Black,
            ) {
                Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        TextButton(onClick = { previewPhoto = null }) { Text("Done", color = Color.White) }
                        TextButton(onClick = {
                            haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                            selectedSmart = if (selectedNow) selectedSmart - item.localId else selectedSmart + item.localId
                            previewPhoto = null
                        }) {
                            Text(if (selectedNow) "Keep" else "Select to delete", color = Color.White)
                        }
                    }
                    Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                        AsyncImage(
                            model = item.uri,
                            contentDescription = item.subtitle,
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
    }
    if (openPlus) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.SmartCleanup,
            onDismiss = { openPlus = false },
        )
    }
    if (confirmSimilar) {
        val chosen = similar.flatMap { it.entries }.filter { it.id in chosenSimilar }
        val unsafe = chosen.count { it.notBackedUp }
        AlertDialog(
            onDismissRequest = { confirmSimilar = false },
            title = { Text("Delete ${chosen.size} similar photo${if (chosen.size == 1) "" else "s"}?") },
            text = {
                Text(if (unsafe > 0) "$unsafe of these ${if (unsafe == 1) "is" else "are"} not backed up yet and ${if (unsafe == 1) "is" else "are"} lost once the phone's trash is emptied."
                else "Photos on this phone go to the phone's trash; photos only in ${app.library.words.yourLibrary} go to Recently Deleted in Lelvo.")
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmSimilar = false
                    val onPhone = chosen.filter { it.asset != null }
                    when {
                        onPhone.isEmpty() -> deleteCloudOnly(chosen, 0)
                        Build.VERSION.SDK_INT < 30 -> Messages.show(Messages.Style.Info, "Deleting needs Android 11 or later")
                        else -> {
                            pendingSimilar = chosen
                            app.lockedFolder.suppressNextBackgroundLock()
                            val pi = MediaStore.createTrashRequest(context.contentResolver, onPhone.map { app.photos.uri(it.asset!!) }, true)
                            trashSimilar.launch(IntentSenderRequest.Builder(pi.intentSender).build())
                        }
                    }
                }) { Text("Delete", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmSimilar = false }) { Text("Cancel") } },
        )
    }
    val trashSmart = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { r ->
        val items = pendingSmartDelete
        pendingSmartDelete = emptyList()
        if (r.resultCode == Activity.RESULT_OK && items.isNotEmpty()) {
            val label = if (items.size == 1) "1 item" else "${items.size} items"
            Messages.show(Messages.Style.Success, "Moved $label to the phone's trash")
            selectedSmart = selectedSmart - items.map { it.localId }.toSet()
            reload++
        }
    }
    peekVideo?.let { item ->
        val isSel = item.localId in selectedSmart
        LargeVideoPreviewDialog(
            item = item,
            selected = isSel,
            isPeek = true,
            onToggleSelect = {
                selectedSmart = if (isSel) selectedSmart - item.localId else selectedSmart + item.localId
            },
            onOpenFull = {
                peekVideo = null
                previewVideo = item
            },
            onDismiss = { peekVideo = null },
        )
    }
    previewVideo?.let { item ->
        val isSel = item.localId in selectedSmart
        LargeVideoPreviewDialog(
            item = item,
            selected = isSel,
            isPeek = false,
            onToggleSelect = {
                selectedSmart = if (isSel) selectedSmart - item.localId else selectedSmart + item.localId
            },
            onOpenFull = {},
            onDismiss = { previewVideo = null },
        )
    }
    confirmSmart?.let { items ->
        val label = if (items.size == 1) "1 item" else "${items.size} items"
        AlertDialog(
            onDismissRequest = { confirmSmart = null },
            title = { Text("Delete $label from Photos?") },
            text = { Text("They move to the phone's trash. ${app.library.words.YourLibrary} is not changed.") },
            confirmButton = {
                TextButton(onClick = {
                    confirmSmart = null
                    if (Build.VERSION.SDK_INT < 30) {
                        Messages.show(Messages.Style.Info, "Deleting needs Android 11 or later")
                    } else {
                        pendingSmartDelete = items
                        app.lockedFolder.suppressNextBackgroundLock()
                        val pi = MediaStore.createTrashRequest(context.contentResolver, items.map { it.uri }, true)
                        trashSmart.launch(IntentSenderRequest.Builder(pi.intentSender).build())
                    }
                }) { Text("Delete from Photos", color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = { TextButton(onClick = { confirmSmart = null }) { Text("Cancel") } },
        )
    }
    if (confirmCloud) AlertDialog(
        onDismissRequest = { confirmCloud = false },
        title = { Text("Remove extra copies?") },
        text = { Text("Deletes only the duplicate messages. One copy of every photo and video stays in your library.") },
        confirmButton = {
            TextButton(onClick = {
                confirmCloud = false
                busy = true
                scope.launch {
                    try {
                        if (messages.isNotEmpty()) service.removeMessageDuplicates()
                        val n = service.removeCloudDuplicates(cloud)
                        Messages.show(Messages.Style.Success, "Removed extra copies", if (n > 0) "$n duplicate item${if (n == 1) "" else "s"}" else null)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        Messages.show(Messages.Style.Failure, "Couldn't remove them", e.message)
                    } finally {
                        busy = false
                        reload++
                    }
                }
            }) { Text("Remove", color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton(onClick = { confirmCloud = false }) { Text("Cancel") } },
    )
}

@Composable
private fun Tile(uri: android.net.Uri, label: String?, selected: Boolean, onClick: (() -> Unit)?) {
    Box(
        Modifier.size(88.dp).clip(RoundedCornerShape(8.dp))
            .then(if (selected) Modifier.border(3.dp, MaterialTheme.colorScheme.error, RoundedCornerShape(8.dp)) else Modifier)
            .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
            // A selected copy is one to delete, so it says so.
            .semantics { contentDescription = (label ?: "Copy") + if (selected) ", will be deleted" else "" },
    ) {
        AsyncImage(PhoneThumbnail(uri), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        label?.let {
            Text(it, style = MaterialTheme.typography.labelSmall, color = androidx.compose.ui.graphics.Color.White,
                modifier = Modifier.align(Alignment.BottomStart).padding(4.dp))
        }
        if (selected) Icon(painterResource(R.drawable.ic_delete), null, tint = MaterialTheme.colorScheme.error,
            modifier = Modifier.align(Alignment.TopEnd).padding(4.dp).size(18.dp))
    }
}

/** On this phone and not safely in the library: never picked for deleting automatically. */
private val GalleryEntry.notBackedUp: Boolean get() = asset != null && item?.status != ItemStatus.BackedUp

@Composable
private fun SimilarTile(app: LelvoApp, entry: GalleryEntry, isBest: Boolean, selected: Boolean, onClick: () -> Unit) {
    val model: Any? = entry.asset?.let { PhoneThumbnail(app.photos.uri(it)) } ?: entry.item?.let { CloudThumbnail(it) }
    val description = buildString {
        append(if (isBest) "Best photo" else "Photo")
        if (entry.notBackedUp) append(", not backed up")
        if (entry.asset == null) append(", only in the cloud")
        if (selected) append(", will be deleted")
    }
    Box(
        Modifier.size(88.dp).clip(RoundedCornerShape(8.dp))
            .then(if (selected) Modifier.border(3.dp, MaterialTheme.colorScheme.error, RoundedCornerShape(8.dp)) else Modifier)
            .clickable(onClick = onClick)
            .semantics { contentDescription = description },
    ) {
        AsyncImage(model, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        val chip = Modifier.align(Alignment.BottomStart).padding(4.dp)
            .background(androidx.compose.ui.graphics.Color.Black.copy(alpha = 0.6f), RoundedCornerShape(50)).padding(horizontal = 6.dp, vertical = 2.dp)
        when {
            isBest -> Text("Best", style = MaterialTheme.typography.labelSmall, color = androidx.compose.ui.graphics.Color.White, modifier = chip)
            entry.notBackedUp -> Icon(painterResource(R.drawable.ic_cloud_off), null, tint = androidx.compose.ui.graphics.Color.White, modifier = chip.size(14.dp))
            entry.asset == null -> Icon(painterResource(R.drawable.ic_cloud), null, tint = androidx.compose.ui.graphics.Color.White, modifier = chip.size(14.dp))
        }
        // A selected photo here is one to delete, so it says so: a tick next to "Best" would read as "keep these".
        if (selected) Icon(painterResource(R.drawable.ic_delete), null, tint = MaterialTheme.colorScheme.error,
            modifier = Modifier.align(Alignment.TopEnd).padding(4.dp).size(18.dp))
    }
}

@Composable
private fun LargeVideoPreviewDialog(
    item: SmartCleanupService.Item,
    selected: Boolean,
    isPeek: Boolean,
    onToggleSelect: () -> Unit,
    onOpenFull: () -> Unit,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val player = remember(item.localId, isPeek) {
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
                setMediaItem(MediaItem.fromUri(item.uri))
                repeatMode = if (isPeek) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
                volume = if (isPeek) 0f else 1f
                playWhenReady = true
                prepare()
            }
    }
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
                    ) {
                        AndroidView(
                            factory = { ctx ->
                                PlayerView(ctx).apply {
                                    useController = false
                                    this.player = player
                                }
                            },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                    Text(
                        item.subtitle,
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                    )
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                        horizontalArrangement = Arrangement.End,
                    ) {
                        TextButton(onClick = onOpenFull) { Text("Play") }
                        TextButton(onClick = {
                            onToggleSelect()
                            onDismiss()
                        }) {
                            Text(
                                if (selected) "Deselect" else "Select to Delete",
                                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error,
                            )
                        }
                        TextButton(onClick = onDismiss) { Text("Close") }
                    }
                }
            }
        } else {
            Surface(
                modifier = Modifier.fillMaxSize(),
                color = Color.Black,
            ) {
                Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        IconButton(onClick = onDismiss) {
                            Icon(painterResource(R.drawable.ic_close), "Close", tint = Color.White)
                        }
                        Text(item.subtitle, style = MaterialTheme.typography.titleSmall.tabular(), color = Color.White)
                        TextButton(onClick = onToggleSelect) {
                            Text(
                                if (selected) "Selected" else "Select",
                                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error,
                            )
                        }
                    }
                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        AndroidView(
                            factory = { ctx ->
                                PlayerView(ctx).apply {
                                    useController = true
                                    this.player = player
                                }
                            },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 64.dp)
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.End,
                    ) {
                        Button(
                            onClick = onToggleSelect,
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (selected) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.error,
                                contentColor = if (selected) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onError,
                            ),
                        ) {
                            Text(if (selected) "Selected for Deletion" else "Select to Delete")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun CleanupSectionHeader(title: String, showPlus: Boolean) {
    Row(
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(title, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
        if (showPlus) PlusBadge()
    }
}
