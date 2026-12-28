package app.lelvo.android.search

import app.lelvo.data.PlusReleaseFlags
import app.lelvo.data.PlusStore
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyHorizontalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.ui.graphics.Brush
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.collections.Cover
import app.lelvo.android.shell.LelvoTopBar
import app.lelvo.android.timeline.TimelineScreen
import app.lelvo.android.timeline.visibleGallery
import app.lelvo.android.settings.PlusPaywallSheet
import app.lelvo.android.ui.PlusBadge
import app.lelvo.data.PlusFeature
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.index.GalleryFilter
import app.lelvo.core.search.SearchCorpus
import app.lelvo.core.search.SearchIndex
import app.lelvo.core.search.HybridSearchRanker
import app.lelvo.core.search.SearchMatcher
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.withContext
import java.text.NumberFormat

/** Free + full indexes and suggestions, made off the main thread whenever the library or known places change. */
private class SearchData(
    val free: SearchIndex,
    val full: SearchIndex,
    val suggestions: SearchCorpus.Suggestions,
    val byId: Map<String, GalleryEntry>,
    /** False until the full index exists. The screen is already showing places and months from disk. */
    val ready: Boolean,
)

private fun blankSearch() = SearchData(
    SearchIndex(emptyList()), SearchIndex(emptyList()),
    SearchCorpus.Suggestions(emptyList(), emptyList(), emptyList()), emptyMap(), ready = false,
)

/** Ids found for [query]; [needsPlus] when Free found nothing but Plus things-search would. */
private class Found(val query: String, val ids: Set<String>, val needsPlus: Boolean = false)

/**
 * The last index made, kept while the app runs. Switching tabs disposes Search; without this, coming back to it in a
 * library of tens of thousands showed a blank screen for seconds while everything was listed and indexed again.
 */
@Volatile private var lastData: Pair<Boolean, SearchData>? = null

/** Sign out and reset: the next library mustn't show this one's index, even for a moment. */
internal fun forgetSearchIndex() { lastData = null }

/**
 * The Search tab (iOS `SearchView`), laid out the Google Photos way: a rounded search field under the title; under an
 * empty field, places as covers, then recent searches, months and a few things to try; while typing, the matching
 * photos as the timeline's own grid. Everything is found on this phone.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun SearchScreen(
    app: LelvoApp,
    onOpen: (List<GalleryEntry>, Int) -> Unit,
    onSettings: () -> Unit,
    modifier: Modifier = Modifier,
    onTurnOnBackup: (() -> Unit)? = null,
) {
    val isDemo by app.demo.active.collectAsState()
    val isPlus by app.plus.isPlus.collectAsState()
    var showPlusPaywall by remember { mutableStateOf(false) }
    val data by produceState(lastData?.takeIf { it.first == isDemo }?.second ?: blankSearch(), isDemo, isPlus) {
        // Places and months from the cache, before the full library is indexed. The field is already on screen.
        if (!value.ready) {
            val preview = runCatching { app.search.preview() }.getOrNull()
            if (preview != null && !value.ready) {
                val current = value
                value = SearchData(current.free, current.full, preview, current.byId, ready = false)
            }
        }
        app.visibleGallery(isDemo)
            .combine(app.search.revision) { entries, _ -> entries }
            .flowOn(Dispatchers.Default)
            .collect { entries ->
                value = withContext(Dispatchers.Default) {
                    val started = System.currentTimeMillis()
                    val places = app.search.placeNames()
                    val indexes = SearchCorpus.index(
                        entries, places, app.search::phoneLocation,
                        things = { e -> e.asset?.let { app.search.things(it.localId) }.orEmpty() },
                        includeFree = !isPlus,
                    )
                    val built = SearchData(
                        indexes.free, indexes.full,
                        SearchCorpus.suggestions(entries, places, app.search::phoneLocation),
                        entries.associateBy { it.id },
                        ready = true,
                    )
                    AppLog.info("Search: index of ${entries.size} items in %.2f s".format((System.currentTimeMillis() - started) / 1000.0))
                    built
                }
                lastData = isDemo to value
            }
    }
    var query by rememberSaveable { mutableStateOf("") }
    var recent by remember { mutableStateOf(app.prefs.recentSearches) }
    val searching = SearchMatcher.words(query).isNotEmpty()
    // A moment after the last letter, off the main thread (iOS waits 120 ms too).
    val found by produceState<Found?>(null, query, data, isPlus) {
        val d = data
        val text = query
        if (SearchMatcher.words(text).isEmpty()) { value = null; return@produceState }
        delay(120)
        value = withContext(Dispatchers.Default) {
            val freeHits = d.free.search(text)
            val fullHits = d.full.search(text)
            val semanticHits = if (app.semanticSearch.isReady) app.semanticSearch.search(text) else emptyList()
            val ranked = HybridSearchRanker.rank(
                freeHits = freeHits,
                plusLayer1Hits = fullHits,
                semanticHits = semanticHits,
                isPlus = isPlus,
                plusOffered = PlusStore.OFFERED && PlusReleaseFlags.SMART_SEARCH,
            )
            Found(text, ranked.orderedKeys.toHashSet(), needsPlus = ranked.needsPlusForQuery)
        }
    }
    val focus = LocalFocusManager.current
    val remember = { text: String ->
        app.prefs.rememberSearch(text)
        recent = app.prefs.recentSearches
    }
    val choose = { text: String -> query = text; remember(text); focus.clearFocus() }
    // Back clears the search first, as in Google Photos.
    BackHandler(enabled = query.isNotEmpty()) { query = "" }

    val matches = remember(query, data) { data.suggestions.matching(query) }
    Scaffold(
        modifier = modifier,
        topBar = {
            Column {
                LelvoTopBar("Search", app.demo, onSettings)
                SearchField(query, isPlus = isPlus, onChange = { query = it }, onSubmit = {
                    focus.clearFocus()
                    // Kept only when it finds something, like iOS.
                    if (found?.query == query && found?.ids?.isNotEmpty() == true) remember(query)
                })
            }
        },
    ) { padding ->
        val d = data
        val f = found
        when {
            searching && !d.ready -> Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) {
                Text("Looking through your photos…", style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            !searching -> Suggestions(
                d, recent, app, isPlus, PaddingValues(top = padding.calculateTopPadding(), bottom = 24.dp + padding.calculateBottomPadding()),
                onChoose = choose, onClearRecent = { app.prefs.recentSearches = emptyList(); recent = emptyList() },
                onOpenPlus = { showPlusPaywall = true },
            )
            // Still looking for these letters: the last results stay rather than flashing "No results".
            f == null -> Unit
            f.needsPlus && f.query == query -> NeedsPlus(Modifier.padding(padding), query, onOpenPlus = { showPlusPaywall = true })
            f.ids.isEmpty() && f.query == query -> NoResults(Modifier.padding(padding), isPlus = isPlus)
            f.ids.isEmpty() -> Unit
            else -> Column(Modifier.padding(top = padding.calculateTopPadding())) {
                if (matches.isNotEmpty()) {
                    matches.forEach { item -> MatchRow(item, d.byId[item.coverId], app) { choose(item.title) } }
                    HorizontalDivider()
                }
                TimelineScreen(
                    app.store, app.photos, app.demo, app.prefs,
                    onOpen = { list, index -> remember(f.query); onOpen(list, index) },
                    onSettings = onSettings,
                    modifier = Modifier.weight(1f),
                    collection = GalleryFilter.Matching(f.query.trim(), f.ids), embedded = true,
                    onTurnOnBackup = onTurnOnBackup,
                )
            }
        }
    }
    if (showPlusPaywall) {
        PlusPaywallSheet(app = app, feature = PlusFeature.SmartSearch, onDismiss = { showPlusPaywall = false })
    }
}

@Composable
private fun SearchField(query: String, isPlus: Boolean, onChange: (String) -> Unit, onSubmit: () -> Unit) {
    TextField(
        value = query, onValueChange = onChange, singleLine = true,
        placeholder = {
            Text(
                if (isPlus) "Places, dates, objects, albums" else "Places, dates, albums, names",
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        },
        leadingIcon = { Icon(painterResource(R.drawable.ic_search), contentDescription = null) },
        trailingIcon = {
            if (query.isNotEmpty()) IconButton(onClick = { onChange("") }) { Icon(painterResource(R.drawable.ic_close), "Clear search") }
        },
        shape = RoundedCornerShape(28.dp),
        colors = TextFieldDefaults.colors(
            focusedContainerColor = Lelvo.colors.fill, unfocusedContainerColor = Lelvo.colors.fill,
            focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
        ),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        keyboardActions = KeyboardActions(onSearch = { onSubmit() }),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
    )
}

/**
 * Under an empty field, the Google Photos way: recent searches as chips, places and months as photo tiles that scroll
 * sideways, then media types. Everything was worked out off the main thread; this only lays it out.
 */
@Composable
private fun Suggestions(
    d: SearchData, recent: List<String>, app: LelvoApp, isPlus: Boolean, padding: PaddingValues,
    onChoose: (String) -> Unit, onClearRecent: () -> Unit, onOpenPlus: () -> Unit,
) {
    val status by app.search.status.collectAsState()
    val s = d.suggestions
    LazyColumn(Modifier.fillMaxSize(), contentPadding = padding) {
        if (recent.isNotEmpty()) item("recent") {
            Header("Recent") { TextButton(onClick = onClearRecent) { Text("Clear") } }
            LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                items(recent, key = { it }) { text ->
                    AssistChip(
                        onClick = { onChoose(text) }, label = { Text(text, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        leadingIcon = { Icon(painterResource(R.drawable.ic_schedule), null, Modifier.size(AssistChipDefaults.IconSize)) },
                    )
                }
            }
        }
        if (s.places.isNotEmpty()) item("places") {
            Header("Places")
            val rows = if (s.places.size >= 6) 2 else 1
            // Starts at the beginning again whenever the places change, instead of keeping a scrolled-away first key.
            androidx.compose.runtime.key(s.places.map { it.id }) {
                LazyHorizontalGrid(
                    GridCells.Fixed(rows), Modifier.height(PLACE * rows + 8.dp * (rows - 1)),
                    contentPadding = PaddingValues(horizontal = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    gridItems(s.places, key = { it.id }) { p -> PhotoTile(p, d.byId[p.coverId], app, Modifier.size(PLACE)) { onChoose(p.title) } }
                }
            }
        }
        if (s.months.isNotEmpty()) item("months") {
            Header("Months")
            androidx.compose.runtime.key(s.months.map { it.id }) {
                LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(s.months, key = { it.id }) { m -> PhotoTile(m, d.byId[m.coverId], app, Modifier.size(176.dp, 116.dp)) { onChoose(m.title) } }
                }
            }
        }
        if (s.kinds.isNotEmpty()) item("kinds") {
            Header("Media types")
            Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                s.kinds.chunked(2).forEach { pair ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        pair.forEach { k -> KindTile(k, Modifier.weight(1f)) { onChoose(k.title) } }
                        if (pair.size == 1) Box(Modifier.weight(1f))
                    }
                }
            }
        }
        if (PlusStore.OFFERED && PlusReleaseFlags.SMART_SEARCH && !isPlus) item("smartSearch") {
            ListItem(
                headlineContent = {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Smart Search")
                        PlusBadge()
                    }
                },
                supportingContent = { Text("Find objects and scenes in your photos") },
                leadingContent = { Icon(painterResource(R.drawable.ic_search), null, tint = Lelvo.colors.accent) },
                modifier = Modifier.padding(top = 16.dp).clickable(onClick = onOpenPlus),
            )
        }
        item("status") {
            val text = when {
                status.total > 0 && status.read < status.total ->
                    "${countFormat.format(status.read)} of ${countFormat.format(status.total)} photos read for places. Reading continues while Lelvo is open."
                isPlus -> "Search looks at places, dates, and objects in your photos, on this phone."
                !(PlusStore.OFFERED && PlusReleaseFlags.SMART_SEARCH) -> "Search looks at places, dates, and media types, on this phone."
                else -> "Places, dates, and media types are free. Objects and scenes in photos are included with Lelvo Plus."
            }
            Text(
                text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(16.dp, 24.dp, 16.dp, 0.dp),
            )
        }
    }
}

private val PLACE = 112.dp

private fun iconFor(item: SearchCorpus.Item): Int = when (item.category) {
    SearchCorpus.Category.PLACE -> R.drawable.ic_place
    SearchCorpus.Category.MONTH -> R.drawable.ic_calendar
    SearchCorpus.Category.KIND -> when (item.kind) {
        SearchCorpus.Kind.VIDEOS -> R.drawable.ic_videocam
        SearchCorpus.Kind.FAVORITES -> R.drawable.ic_favorite_border
        SearchCorpus.Kind.SCREENSHOTS -> R.drawable.ic_image
        SearchCorpus.Kind.LIVE_PHOTOS -> R.drawable.ic_motion_photos
        null -> R.drawable.ic_image
    }
}

private fun labelFor(item: SearchCorpus.Item): String = when (item.category) {
    SearchCorpus.Category.PLACE -> "Place"
    SearchCorpus.Category.MONTH -> "Month"
    SearchCorpus.Category.KIND -> "Media type"
}

/** A place or month: its newest photo with the name on it. Without a photo the name uses the normal text colour. */
@Composable
private fun PhotoTile(item: SearchCorpus.Item, cover: GalleryEntry?, app: LelvoApp, modifier: Modifier, onClick: () -> Unit) {
    Box(
        modifier.clip(RoundedCornerShape(12.dp)).clickable(onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = item.title },
        contentAlignment = Alignment.BottomStart,
    ) {
        Cover(cover, app, iconFor(item), Modifier.fillMaxSize())
        val hasPhoto = cover != null
        Text(
            item.title, style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis,
            color = if (hasPhoto) Color.White else MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.fillMaxWidth()
                .then(if (hasPhoto) Modifier.background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.55f)))) else Modifier)
                .padding(start = 9.dp, end = 9.dp, top = 24.dp, bottom = 8.dp),
        )
    }
}

/** A kind of photo: its icon and name, on a tonal card. */
@Composable
private fun KindTile(item: SearchCorpus.Item, modifier: Modifier, onClick: () -> Unit) {
    Row(
        modifier.clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)
            .clickable(onClick = onClick).heightIn(min = 56.dp).padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(iconFor(item)), null, tint = MaterialTheme.colorScheme.primary)
        Text(item.title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 12.dp))
    }
}

/** A suggestion while typing: cover, name and what it is. Choosing it fills in the field. */
@Composable
private fun MatchRow(item: SearchCorpus.Item, cover: GalleryEntry?, app: LelvoApp, onClick: () -> Unit) {
    ListItem(
        headlineContent = { Text(item.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = { Text(labelFor(item)) },
        leadingContent = {
            if (item.category == SearchCorpus.Category.KIND) {
                Box(Modifier.size(44.dp).clip(RoundedCornerShape(8.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), contentAlignment = Alignment.Center) {
                    Icon(painterResource(iconFor(item)), null, tint = MaterialTheme.colorScheme.primary)
                }
            } else {
                Cover(cover, app, iconFor(item), Modifier.size(44.dp).clip(RoundedCornerShape(8.dp)))
            }
        },
        modifier = Modifier.clickable(onClick = onClick).semantics(mergeDescendants = true) { contentDescription = "${item.title}, ${labelFor(item)}" },
    )
}

private val countFormat: NumberFormat = NumberFormat.getIntegerInstance()

@Composable
private fun Header(title: String, trailing: (@Composable () -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 16.dp).heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f).semantics { heading() })
        trailing?.invoke()
    }
}

@Composable
private fun NoResults(modifier: Modifier, isPlus: Boolean) {
    Column(
        modifier.fillMaxSize().padding(32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(painterResource(R.drawable.ic_search), contentDescription = null, modifier = Modifier.size(48.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text("No results", style = MaterialTheme.typography.titleLarge)
        Text(
            if (isPlus) "Try a place, a month or year, an album, or something in a photo."
            else "Try a place, a month or year, an album, or a file name.",
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center,
        )
    }
}

@Composable
private fun NeedsPlus(modifier: Modifier, query: String, onOpenPlus: () -> Unit) {
    Column(
        modifier.fillMaxSize().padding(32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(
            Modifier.size(56.dp).clip(RoundedCornerShape(16.dp)).background(Lelvo.colors.accentSoft),
            contentAlignment = Alignment.Center,
        ) {
            Icon(painterResource(R.drawable.ic_search), contentDescription = null, modifier = Modifier.size(28.dp), tint = Lelvo.colors.accent)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Smart Search", style = MaterialTheme.typography.titleLarge)
            PlusBadge()
        }
        Text(
            "“$query” matches objects or scenes in your photos. Places, dates, and albums stay free.",
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center,
        )
        androidx.compose.material3.Button(onClick = onOpenPlus) { Text("Unlock Smart Search") }
    }
}
