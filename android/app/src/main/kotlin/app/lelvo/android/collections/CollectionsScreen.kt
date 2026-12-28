package app.lelvo.android.collections

import app.lelvo.data.PlusStore
import kotlinx.coroutines.flow.conflate

import app.lelvo.android.timeline.throttled
import app.lelvo.android.timeline.visibleGallery

import androidx.compose.foundation.background
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.media.CloudThumbnail
import app.lelvo.android.media.PhoneThumbnail
import app.lelvo.android.shell.LelvoTopBar
import app.lelvo.core.index.Collections
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.index.GalleryFilter
import app.lelvo.data.DemoMode
import app.lelvo.data.PlusReleaseFlags
import coil3.compose.AsyncImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.onStart
import app.lelvo.core.memories.MemoryCard
import app.lelvo.core.memories.MemoryInputs
import app.lelvo.core.memories.Memories
import kotlinx.coroutines.flow.flowOn
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.text.NumberFormat

/** Albums, phone folders and Favorites open with the album header (cover, Play, Map); days and media types don't. */
internal val GalleryFilter.isAlbum: Boolean
    get() = this is GalleryFilter.Album || this is GalleryFilter.Folder || this == GalleryFilter.Favorites

/** Where a tap in Collections goes; the screens open over the tabs (Google Photos hides the tab bar there too). */
sealed interface CollectionPage {
    /** [albumHeader]: an album or memory, shown with its cover, Play and Map above the photos. */
    data class Grid(val filter: GalleryFilter, val albumHeader: Boolean = filter.isAlbum) : CollectionPage
    data class All(val title: String, val rows: List<Collections.Row>, val list: Boolean = false) : CollectionPage
    data object RecentlyDeleted : CollectionPage
    data class MemoryList(val cards: List<MemoryCard>, val byId: Map<String, GalleryEntry>) : CollectionPage
    /** A memory playing. [playlist] is every memory, so a sideways swipe moves to the next one. */
    data class Story(
        val card: MemoryCard,
        val entries: List<GalleryEntry>,
        val allIds: Set<String>,
        val playlist: List<MemoryCard> = emptyList(),
        val byId: Map<String, GalleryEntry> = emptyMap(),
    ) : CollectionPage
    data object MemorySettings : CollectionPage
    /** The map of every photo with a location (iOS `PhotoMapView`). */
    data class Places(val entries: List<GalleryEntry>) : CollectionPage
    /** Extra copies and similar photos, also on the Backup tab (iOS lists it under Utilities in Albums). */
    data object Duplicates : CollectionPage
    data object SaveAll : CollectionPage
    data object Locked : CollectionPage
    data object People : CollectionPage
}

/** Everything Collections shows, made together off the main thread. */
private class CollectionsState(val content: Collections.Content, val memories: List<MemoryCard>, val byId: Map<String, GalleryEntry>)

/** The last memories build. A backup changes upload status only, and that is not part of [inputs]. */
private class MemoryCache(
    val inputs: List<app.lelvo.core.memories.MemoryInput>,
    val kinds: Set<Memories.KindFilter>,
    val rev: Int,
    val cards: List<MemoryCard>,
)

/** The last collections build, kept while the app runs so switching tabs never flashes a spinner. */
@Volatile private var lastCollections: Pair<Boolean, CollectionsState>? = null

/** Sign out and reset: the next library mustn't show this one's collections, even for a moment. */
internal fun forgetCollectionsCache() { lastCollections = null }

/** How many covers a section shows before "See all", like iOS. */
private const val SHOWN = 4

/**
 * The Collections tab (iOS `AlbumsView`), laid out the Google Photos way: Recent days as a row of covers, albums two
 * across (Favorites first), the phone's folders ("On this device"), media types and Recently Deleted as plain rows.
 * Everything is counted off the main thread, once per change.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CollectionsScreen(app: LelvoApp, onOpen: (CollectionPage) -> Unit, onSettings: () -> Unit, modifier: Modifier = Modifier) {
    val isDemo by app.demo.active.collectAsState()
    val state by produceState(lastCollections?.takeIf { it.first == isDemo }?.second, isDemo) {
        val dayTitle = DateTimeFormatter.ofPattern("EEE, d MMM")
        // Memories are made again when a memory type is turned on or off.
        val memorySettings = app.prefs.changes().filter { it.startsWith("memories.") }.onStart { emit("") }
        // Albums and folders read every photo: during a backup they're counted again at most every 10 s.
        // Memories are not. A backup only changes upload status, which memories don't use.
        var memories: MemoryCache? = null
        app.visibleGallery(isDemo).throttled(10_000)
            .combine(memorySettings) { entries, _ -> entries }
            // New places and place names (read for search) change memories and their titles.
            .combine(app.search.revision) { entries, rev -> entries to rev }
            .combine(app.plus.isPlus) { pair, isPlus -> Triple(pair.first, pair.second, isPlus) }
            .conflate()
            .map { (entries, rev, isPlus) ->
                val inputs = MemoryInputs.of(entries)
                // Themes are Lelvo Plus (#16E); On This Day / recent / trips stay free.
                val kinds = app.prefs.memoryKinds.let { k ->
                    if (isPlus) k else k - Memories.KindFilter.Themes
                }
                val previous = memories
                val forced = previous != null && (previous.rev != rev || previous.kinds != kinds)
                val cards = if (MemoryInputs.changed(previous?.inputs, inputs, forced)) {
                    memoryCards(entries, app.prefs, app.search).also { memories = MemoryCache(inputs, kinds, rev, it) }
                } else {
                    previous!!.cards
                }
                CollectionsState(
                    Collections.build(entries, ZoneId.systemDefault(), LocalDate.now(), dayTitle::format),
                    cards, entries.associateBy { it.id },
                )
            }
            .flowOn(Dispatchers.Default)
            .collect {
                lastCollections = isDemo to it
                value = it
            }
    }
    val trashed by produceState(0, isDemo) {
        app.store.trashedCountFlow().collect { value = it }
    }
    val scroll = TopAppBarDefaults.enterAlwaysScrollBehavior()
    Scaffold(
        modifier = modifier.nestedScroll(scroll.nestedScrollConnection),
        topBar = { LelvoTopBar("Collections", app.demo, onSettings, scroll) },
    ) { padding ->
        val st = state
        if (st == null) {
            Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    androidx.compose.material3.CircularProgressIndicator()
                    Text("Loading your photos", style = MaterialTheme.typography.bodyLarge)
                }
            }
            return@Scaffold
        }
        val hasBackup = app.library.isConfigured && app.library.setupFinished
        val c = st.content
        val cloudRows = if (hasBackup) c.cloud else emptyList()
        val mediaRows = c.media.filter { it.filter != GalleryFilter.InCloud && it.filter != GalleryFilter.CloudOnly && it.filter != GalleryFilter.NotBackedUp }
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp + padding.calculateBottomPadding())) {
            item("pinned") {
                PinnedRow(
                    favorites = c.albums.firstOrNull { it.filter == GalleryFilter.Favorites },
                    videos = c.media.firstOrNull { it.filter == GalleryFilter.Videos }, app = app,
                    showRecentlyDeleted = hasBackup,
                    onOpen = onOpen, onMap = { onOpen(CollectionPage.Places(st.byId.values.toList())) },
                )
            }
            if (st.memories.isNotEmpty()) item("memories") {
                Section("Memories", seeAll = { onOpen(CollectionPage.MemoryList(st.memories, st.byId)) }) {
                    MemoriesRow(st.memories.take(SHOWN), st.byId, app, onOpen, playlist = st.memories)
                }
            }
            if (c.days.isNotEmpty()) item("days") {
                Section("Recent days", seeAll = if (c.days.size > SHOWN) ({ onOpen(CollectionPage.All("Recent days", c.days, list = true)) }) else null) {
                    CoverRow(c.days.take(SHOWN), app, onOpen)
                }
            }
            if (c.albums.isNotEmpty()) item("albums") {
                Section("Albums", seeAll = if (c.albums.size > SHOWN) ({ onOpen(CollectionPage.All("Albums", c.albums)) }) else null) {
                    TwoAcross(c.albums.take(SHOWN), app, onOpen)
                }
            }
            if (c.folders.isNotEmpty()) item("folders") {
                Section("On this device", seeAll = if (c.folders.size > SHOWN) ({ onOpen(CollectionPage.All("On this device", c.folders)) }) else null) {
                    CoverRow(c.folders.take(SHOWN), app, onOpen)
                }
            }
            item("places") {
                val isPlus by app.plus.isPlus.collectAsState()
                val peopleState by app.people.state.collectAsState()
                val visiblePeople = peopleState.clusters.count { !it.isHidden }
                val showPeople = PlusStore.OFFERED && PlusReleaseFlags.PEOPLE
                Section(if (showPeople) "People & Places" else "Places") {
                    if (showPeople) {
                        LinkRow(
                            title = "People & Pets",
                            icon = R.drawable.ic_people,
                            count = visiblePeople.takeIf { it > 0 },
                            plus = !isPlus,
                        ) { onOpen(CollectionPage.People) }
                    }
                    LinkRow("Map", R.drawable.ic_map, null) { onOpen(CollectionPage.Places(st.byId.values.toList())) }
                }
            }
            if (mediaRows.isNotEmpty()) item("media") {
                Section("Media types") {
                    // Two across on tonal cards, like the media types in Search.
                    Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        mediaRows.chunked(2).forEach { pair ->
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                pair.forEach { row -> MediaTile(row, Modifier.weight(1f)) { onOpen(CollectionPage.Grid(row.filter)) } }
                                if (pair.size == 1) Box(Modifier.weight(1f))
                            }
                        }
                    }
                }
            }
            if (hasBackup || PlusStore.OFFERED) item("utilities") {
                val isPlus by app.plus.isPlus.collectAsState()
                val hideLocked by produceState(app.prefs.hideLockedFolderEntry) {
                    app.prefs.changes().collect { value = app.prefs.hideLockedFolderEntry }
                }
                Section("Utilities") {
                    if (PlusStore.OFFERED) {
                        if (PlusReleaseFlags.LOCKED_FOLDER && hasBackup && !hideLocked) {
                            LinkRow("Locked Folder", R.drawable.ic_lock, null, plus = !isPlus) { onOpen(CollectionPage.Locked) }
                        }
                        if (PlusReleaseFlags.SMART_CLEANUP) {
                            LinkRow("Smart Cleanup", R.drawable.ic_auto_awesome, null, plus = !isPlus) { onOpen(CollectionPage.Duplicates) }
                        }
                    }
                    if (hasBackup) LinkRow("Recently Deleted", R.drawable.ic_delete, trashed) { onOpen(CollectionPage.RecentlyDeleted) }
                }
            }
        }
    }
}

private fun iconFor(f: GalleryFilter): Int = when (f) {
    GalleryFilter.Videos -> R.drawable.ic_videocam
    GalleryFilter.LivePhotos -> R.drawable.ic_motion_photos
    GalleryFilter.InCloud -> R.drawable.ic_cloud_done
    GalleryFilter.CloudOnly -> R.drawable.ic_cloud
    GalleryFilter.NotBackedUp -> R.drawable.ic_cloud_off
    GalleryFilter.Favorites -> R.drawable.ic_favorite
    is GalleryFilter.Folder -> R.drawable.ic_folder
    is GalleryFilter.Matching -> R.drawable.ic_calendar
    is GalleryFilter.Album -> R.drawable.ic_photo_library
    GalleryFilter.Locked -> R.drawable.ic_lock
}

private val countFormat: NumberFormat = NumberFormat.getIntegerInstance()

/**
 * Shortcuts to what people open most, like Google Photos' row of collection buttons: Favorites, Videos, the map and
 * Recently deleted.
 */
@Composable
private fun PinnedRow(
    favorites: Collections.Row?, videos: Collections.Row?, app: LelvoApp, showRecentlyDeleted: Boolean, onOpen: (CollectionPage) -> Unit, onMap: () -> Unit,
) {
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        PinnedTile("Favorites", R.drawable.ic_favorite, favorites?.cover, app, Modifier.weight(1f)) { onOpen(CollectionPage.Grid(GalleryFilter.Favorites)) }
        PinnedTile("Videos", R.drawable.ic_videocam, videos?.cover, app, Modifier.weight(1f)) { onOpen(CollectionPage.Grid(GalleryFilter.Videos)) }
        PinnedTile("Map", R.drawable.ic_map, null, app, Modifier.weight(1f), onMap)
        if (showRecentlyDeleted) {
            PinnedTile("Recently deleted", R.drawable.ic_delete, null, app, Modifier.weight(1f)) { onOpen(CollectionPage.RecentlyDeleted) }
        }
    }
}

@Composable
private fun PinnedTile(title: String, icon: Int, cover: GalleryEntry?, app: LelvoApp, modifier: Modifier, onClick: () -> Unit) {
    Column(
        modifier.clip(RoundedCornerShape(12.dp)).clickable(onClick = onClick).semantics(mergeDescendants = true) { contentDescription = title },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.fillMaxWidth().aspectRatio(1f), contentAlignment = Alignment.Center) {
            Cover(cover, app, icon, Modifier.fillMaxSize())
            // On a photo the icon sits on a soft shade; without one, Cover already shows it.
            if (cover != null) {
                Box(Modifier.fillMaxSize().clip(RoundedCornerShape(12.dp)).background(Color.Black.copy(alpha = 0.22f)))
                Icon(painterResource(icon), null, tint = Color.White)
            }
        }
        Text(
            title, style = MaterialTheme.typography.labelMedium, maxLines = 2, overflow = TextOverflow.Ellipsis,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.padding(top = 6.dp, bottom = 2.dp),
        )
    }
}

/** A media type: icon, with title above count so long names and large numbers never wrap or break. */
@Composable
private fun MediaTile(row: Collections.Row, modifier: Modifier, onClick: () -> Unit) {
    Row(
        modifier.clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh).clickable(onClick = onClick)
            .heightIn(min = 60.dp).padding(horizontal = 12.dp, vertical = 10.dp)
            .semantics(mergeDescendants = true) { contentDescription = "${row.filter.title}, ${row.count} ${if (row.count == 1) "item" else "items"}" },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(iconFor(row.filter)), null, tint = MaterialTheme.colorScheme.primary)
        Column(
            modifier = Modifier.weight(1f).padding(start = 12.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                row.filter.title,
                style = MaterialTheme.typography.titleSmall,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                countFormat.format(row.count),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun Section(title: String, seeAll: (() -> Unit)? = null, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(top = 16.dp)) {
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp).heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f).semantics { heading() })
            if (seeAll != null) TextButton(onClick = seeAll) { Text("See all") }
        }
        content()
    }
}

/** Covers in a row that scrolls sideways (Recent days, folders). */
@Composable
private fun CoverRow(rows: List<Collections.Row>, app: LelvoApp, onOpen: (CollectionPage) -> Unit) {
    // A lazy row keeps its first item by key: a folder that turned up ahead of it (phone photos load after the
    // cloud's) left the row scrolled sideways. It starts at the beginning again whenever its covers change.
    androidx.compose.runtime.key(rows.map { it.filter }) {
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(rows, key = { it.filter.toString() }) { row -> CoverTile(row, app, 132.dp) { onOpen(CollectionPage.Grid(row.filter)) } }
        }
    }
}

/** Album covers two across, like Google Photos and iOS. */
@Composable
private fun TwoAcross(rows: List<Collections.Row>, app: LelvoApp, onOpen: (CollectionPage) -> Unit) {
    Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        rows.chunked(2).forEach { pair ->
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                pair.forEach { row -> Box(Modifier.weight(1f)) { CoverTile(row, app, null) { onOpen(CollectionPage.Grid(row.filter)) } } }
                if (pair.size == 1) Box(Modifier.weight(1f))
            }
        }
    }
}

@Composable
internal fun CoverTile(row: Collections.Row, app: LelvoApp, width: Dp?, onClick: () -> Unit) {
    val title = row.filter.title
    Column(
        (if (width != null) Modifier.width(width) else Modifier.fillMaxWidth())
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = "$title, ${row.count} ${if (row.count == 1) "item" else "items"}" },
    ) {
        Cover(row.cover, app, iconFor(row.filter), Modifier.fillMaxWidth().aspectRatio(1f))
        Text(title, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 6.dp))
        Text(countFormat.format(row.count), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
    }
}

/** A square cover from the grid's thumbnail cache, or the collection's icon when it's empty. */
@Composable
internal fun Cover(entry: GalleryEntry?, app: LelvoApp, icon: Int, modifier: Modifier) {
    Box(modifier.clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.surfaceVariant).clearAndSetSemantics { }, contentAlignment = Alignment.Center) {
        val model = entry?.asset?.let { PhoneThumbnail(app.photos.uri(it)) } ?: entry?.item?.let { DemoMode.assetUri(it) ?: CloudThumbnail(it) }
        if (model != null) AsyncImage(model, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        else Icon(painterResource(icon), null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(36.dp))
    }
}

/** A plain list row: icon, title, optional gold PLUS pill, count. */
@Composable
internal fun LinkRow(title: String, icon: Int, count: Int?, plus: Boolean = false, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).heightIn(min = 56.dp).padding(horizontal = 16.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = buildString {
                    append(title)
                    if (plus) append(", Plus")
                    if (count != null) append(", $count ${if (count == 1) "item" else "items"}")
                }
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(icon), null, tint = MaterialTheme.colorScheme.primary)
        Text(title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false).padding(start = 24.dp))
        if (plus) {
            androidx.compose.foundation.layout.Spacer(Modifier.width(8.dp))
            app.lelvo.android.ui.PlusBadge()
        }
        androidx.compose.foundation.layout.Spacer(Modifier.weight(1f))
        if (count != null) Text(
            countFormat.format(count),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            softWrap = false,
            modifier = Modifier.padding(start = 12.dp),
        )
    }
}

/** Every album, folder or day (See all). Days are a list, like iOS; albums and folders are covers. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AllCollectionsScreen(app: LelvoApp, page: CollectionPage.All, onOpen: (CollectionPage) -> Unit, onBack: () -> Unit) {
    androidx.activity.compose.BackHandler(onBack = onBack)
    Scaffold(
        topBar = {
            TopAppBar(
                navigationIcon = { IconButton(onClick = onBack) { Icon(painterResource(R.drawable.ic_arrow_back), "Back") } },
                title = { Text(page.title) },
            )
        },
    ) { padding ->
        if (page.list) LazyColumn(contentPadding = padding) {
            items(page.rows, key = { it.filter.toString() }) { row ->
                LinkRow(row.filter.title, iconFor(row.filter), row.count) { onOpen(CollectionPage.Grid(row.filter)) }
                HorizontalDivider()
            }
        } else LazyVerticalGrid(
            GridCells.Adaptive(160.dp), contentPadding = PaddingValues(16.dp, padding.calculateTopPadding() + 8.dp, 16.dp, 24.dp + padding.calculateBottomPadding()),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            items(page.rows, key = { it.filter.toString() }) { row -> CoverTile(row, app, null) { onOpen(CollectionPage.Grid(row.filter)) } }
        }
    }
}
