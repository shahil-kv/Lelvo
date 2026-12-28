package app.lelvo.android.collections

import android.content.ContentUris
import android.provider.MediaStore
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.media.PhoneThumbnail
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.tabular
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.index.date
import app.lelvo.core.search.PersonCluster
import app.lelvo.data.PlusFeature
import coil3.compose.AsyncImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

/**
 * Step 10 (Plus): Native Material 3 People & Pets screen (mirrors Apple `PeopleView.swift`).
 * Powered by `PeopleStore` + `PeopleClustering` + `PeopleOverrides` (local photos only — never downloads cloud files).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PeopleScreen(
    app: LelvoApp,
    onOpen: (List<GalleryEntry>, Int) -> Unit,
    onBack: () -> Unit,
) {
    val state by app.people.state.collectAsState()
    val isPlus by app.plus.isPlus.collectAsState()
    val haptics = LocalHapticFeedback.current

    var showHidden by remember { mutableStateOf(false) }
    var selectedClusterId by remember { mutableStateOf<String?>(null) }
    var showPaywall by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) { app.people.ensureLoaded() }

    val selectedCluster = remember(state.clusters, selectedClusterId) {
        selectedClusterId?.let { id -> state.clusters.firstOrNull { it.id == id } }
    }

    if (selectedCluster != null) {
        BackHandler { selectedClusterId = null }
        PersonDetailScreen(
            app = app,
            cluster = selectedCluster,
            allClusters = state.clusters,
            onOpen = onOpen,
            onMergedInto = { targetId -> selectedClusterId = targetId },
            onBack = { selectedClusterId = null },
        )
        return
    }

    BackHandler(onBack = onBack)

    val visible = remember(state.clusters, showHidden) {
        state.clusters.filter { showHidden || !it.isHidden }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("People & Pets") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(painterResource(R.drawable.ic_arrow_back), "Back")
                    }
                },
                actions = {
                    if (state.clusters.any { it.isHidden }) {
                        TextButton(onClick = { showHidden = !showHidden }) {
                            Text(if (showHidden) "Hide ignored" else "Show hidden")
                        }
                    }
                    if (state.isScanning) {
                        TextButton(onClick = { app.people.stopScanning() }) {
                            Text("Stop")
                        }
                    } else {
                        TextButton(onClick = {
                            if (isPlus) {
                                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                app.people.startScan()
                            } else {
                                showPaywall = true
                            }
                        }) {
                            Text(if (state.clusters.isEmpty()) "Scan" else "Rescan")
                        }
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            if (state.isScanning) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    val fraction = if (state.totalCount > 0) {
                        (state.scannedCount.toFloat() / state.totalCount.toFloat()).coerceIn(0f, 1f)
                    } else null
                    if (fraction != null) {
                        LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                    } else {
                        LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                    }
                    Text(
                        if (state.totalCount > 0) {
                            "Scanning photos on this phone (${state.scannedCount} of ${state.totalCount})…"
                        } else {
                            "Preparing on-device scan…"
                        },
                        style = MaterialTheme.typography.bodySmall.tabular(),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }

            if (!isPlus && state.clusters.isNotEmpty()) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                ) {
                    Row(
                        modifier = Modifier.padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                Text("People scanning paused", style = MaterialTheme.typography.titleSmall)
                                PlusBadge()
                            }
                            Text(
                                "Existing groups stay readable. Renew Plus to scan new photos on this phone.",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        TextButton(onClick = { showPaywall = true }) { Text("Renew") }
                    }
                }
            }

            state.error?.let { err ->
                Text(
                    err,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                )
            }

            if (visible.isEmpty() && !state.isScanning) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f)
                        .padding(32.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    Surface(
                        shape = CircleShape,
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        modifier = Modifier.size(64.dp),
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_people),
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(16.dp),
                        )
                    }
                    Text(
                        "No people or pets grouped yet",
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.padding(top = 16.dp),
                    )
                    Text(
                        "Grouping runs privately on photos stored on this phone. Cloud photos are never downloaded and Locked Folder photos are skipped.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(top = 8.dp),
                    )
                    Button(
                        onClick = {
                            if (isPlus) app.people.startScan() else showPaywall = true
                        },
                        modifier = Modifier.padding(top = 20.dp),
                    ) {
                        Text(if (isPlus) "Scan photos on this phone" else "Unlock with Lelvo Plus")
                    }
                }
            } else {
                LazyVerticalGrid(
                    columns = GridCells.Adaptive(minSize = 104.dp),
                    contentPadding = PaddingValues(16.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                    modifier = Modifier
                        .weight(1f)
                        .navigationBarsPadding(),
                ) {
                    items(visible, key = { it.id }) { cluster ->
                        val coverKey = remember(cluster, state.clusters) { app.people.coverPhotoKey(cluster) }
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .clickable { selectedClusterId = cluster.id }
                                .padding(4.dp),
                        ) {
                            PersonAvatar(
                                photoKey = coverKey,
                                contentDescription = cluster.name ?: "Person",
                                modifier = Modifier.size(84.dp),
                            )
                            Text(
                                cluster.name ?: "Add name",
                                style = MaterialTheme.typography.bodyMedium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.padding(top = 6.dp),
                            )
                            Text(
                                "${cluster.photoKeys.size} ${if (cluster.photoKeys.size == 1) "photo" else "photos"}",
                                style = MaterialTheme.typography.bodySmall.tabular(),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
        }
    }

    if (showPaywall) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.People,
            onDismiss = { showPaywall = false },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun PersonDetailScreen(
    app: LelvoApp,
    cluster: PersonCluster,
    allClusters: List<PersonCluster>,
    onOpen: (List<GalleryEntry>, Int) -> Unit,
    onMergedInto: (String) -> Unit,
    onBack: () -> Unit,
) {
    val haptics = LocalHapticFeedback.current
    var showMenu by remember { mutableStateOf(false) }
    var showRename by remember { mutableStateOf(false) }
    var showMerge by remember { mutableStateOf(false) }
    var draftName by remember(cluster.id, cluster.name) { mutableStateOf(cluster.name ?: "") }
    var actionPhotoKey by remember { mutableStateOf<String?>(null) }

    val entries by produceState(emptyList<GalleryEntry>(), cluster.photoKeys) {
        value = withContext(Dispatchers.IO) {
            val wanted = cluster.photoKeys.toHashSet()
            val phoneAssets = app.photos.assets().filter { it.localId in wanted }
            val byLocalId = phoneAssets.associateBy { it.localId }
            val itemsByLocal = runCatching {
                app.store.items().first().filter { it.localId != null && it.localId in wanted && !it.locked }
                    .associateBy { it.localId!! }
            }.getOrDefault(emptyMap())
            cluster.photoKeys.mapNotNull { key ->
                val asset = byLocalId[key] ?: return@mapNotNull null
                val item = itemsByLocal[key]
                GalleryEntry(
                    id = item?.id ?: asset.localId,
                    date = item?.createdAt ?: asset.date,
                    asset = asset,
                    item = item,
                )
            }
        }
    }

    val mergeTargets = remember(allClusters, cluster.id) {
        allClusters.filter { it.id != cluster.id && !it.isHidden }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(cluster.name ?: "Unnamed", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(painterResource(R.drawable.ic_arrow_back), "Back")
                    }
                },
                actions = {
                    IconButton(onClick = { showMenu = true }) {
                        Icon(painterResource(R.drawable.ic_more_vert), "More")
                    }
                    DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                        DropdownMenuItem(
                            text = { Text(if (cluster.name.isNullOrEmpty()) "Add name" else "Rename") },
                            onClick = {
                                showMenu = false
                                draftName = cluster.name ?: ""
                                showRename = true
                            },
                        )
                        if (mergeTargets.isNotEmpty()) {
                            DropdownMenuItem(
                                text = { Text("Merge with…") },
                                onClick = {
                                    showMenu = false
                                    showMerge = true
                                },
                            )
                        }
                        DropdownMenuItem(
                            text = { Text(if (cluster.isHidden) "Unhide" else "Hide") },
                            onClick = {
                                showMenu = false
                                app.people.setHidden(cluster.id, !cluster.isHidden)
                                if (!cluster.isHidden) onBack()
                            },
                        )
                    }
                },
            )
        },
    ) { padding ->
        LazyVerticalGrid(
            columns = GridCells.Fixed(3),
            contentPadding = PaddingValues(2.dp),
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .navigationBarsPadding(),
        ) {
            items(entries.indices.toList(), key = { entries[it].id }) { index ->
                val entry = entries[index]
                val localId = entry.asset?.localId
                Box(
                    modifier = Modifier
                        .aspectRatio(1f)
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                        .combinedClickable(
                            onClick = { onOpen(entries, index) },
                            onLongClick = {
                                if (localId != null) {
                                    haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                    actionPhotoKey = localId
                                }
                            },
                        ),
                ) {
                    entry.asset?.let { asset ->
                        AsyncImage(
                            model = PhoneThumbnail(app.photos.uri(asset)),
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
    }

    actionPhotoKey?.let { photoKey ->
        AlertDialog(
            onDismissRequest = { actionPhotoKey = null },
            title = { Text("Photo options") },
            text = { Text("Use this photo as the cover avatar, or move it out of this group.") },
            confirmButton = {
                TextButton(onClick = {
                    app.people.setCover(cluster.id, photoKey)
                    actionPhotoKey = null
                }) { Text("Use as cover") }
            },
            dismissButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    TextButton(onClick = { actionPhotoKey = null }) { Text("Cancel") }
                    TextButton(onClick = {
                        app.people.splitPhoto(photoKey, cluster.id)
                        actionPhotoKey = null
                    }) { Text("Not this person") }
                }
            },
        )
    }

    if (showRename) {
        AlertDialog(
            onDismissRequest = { showRename = false },
            title = { Text("Name") },
            text = {
                OutlinedTextField(
                    value = draftName,
                    onValueChange = { draftName = it },
                    label = { Text("Name") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    app.people.rename(cluster.id, draftName)
                    showRename = false
                }) { Text("Save") }
            },
            dismissButton = {
                TextButton(onClick = { showRename = false }) { Text("Cancel") }
            },
        )
    }

    if (showMerge) {
        AlertDialog(
            onDismissRequest = { showMerge = false },
            title = { Text("Merge with…") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        "Choose the person or pet to combine these photos into.",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    mergeTargets.take(8).forEach { target ->
                        OutlinedButton(
                            onClick = {
                                app.people.merge(sourceId = cluster.id, intoTargetId = target.id)
                                showMerge = false
                                onMergedInto(target.id)
                            },
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(
                                "${target.name ?: "Unnamed"} (${target.photoKeys.size})",
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            },
            confirmButton = {},
            dismissButton = {
                TextButton(onClick = { showMerge = false }) { Text("Cancel") }
            },
        )
    }
}

@Composable
private fun PersonAvatar(
    photoKey: String?,
    contentDescription: String,
    modifier: Modifier = Modifier,
) {
    val uri = remember(photoKey) {
        photoKey?.toLongOrNull()?.let { id ->
            ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
        }
    }
    Surface(
        shape = CircleShape,
        color = MaterialTheme.colorScheme.surfaceVariant,
        modifier = modifier.clip(CircleShape),
    ) {
        if (uri != null) {
            AsyncImage(
                model = PhoneThumbnail(uri),
                contentDescription = contentDescription,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else {
            Icon(
                painterResource(R.drawable.ic_people),
                contentDescription = contentDescription,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(20.dp),
            )
        }
    }
}
