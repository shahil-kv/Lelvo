package app.lelvo.android.settings

import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.ui.PlusBadge
import app.lelvo.android.ui.theme.Lelvo
import app.lelvo.android.ui.theme.tabular
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.index.LibraryItem
import app.lelvo.core.search.LibraryInsights
import app.lelvo.core.search.LibraryInsightsReport
import app.lelvo.data.PlusFeature
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.ZoneId

/**
 * Native Material 3 Library Insights & Offline Travel Mode screen (Phase 11, Plus).
 * Mirrors Apple `LibraryInsightsView.swift`: excludes Locked Folder items and caches favorite cloud photos locally.
 */
@Composable
internal fun LibraryInsightsScreen(app: LelvoApp, onBack: () -> Unit) {
    val context = LocalContext.current
    val palette = Lelvo.colors
    val scope = rememberCoroutineScope()
    val isPlus by app.plus.isPlus.collectAsState()
    var pinFavorites by remember { mutableStateOf(app.prefs.pinFavoritesOffline) }
    var showPaywall by remember { mutableStateOf(false) }

    var report by remember { mutableStateOf<LibraryInsightsReport?>(null) }
    var favoriteCloudItems by remember { mutableStateOf<List<LibraryItem>>(emptyList()) }
    var cachedFavorites by remember { mutableIntStateOf(0) }
    var isCaching by remember { mutableStateOf(false) }
    var cacheProgress by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    var cacheError by remember { mutableStateOf<String?>(null) }
    var cacheJob by remember { mutableStateOf<Job?>(null) }

    fun startCachingFavorites(candidates: List<LibraryItem> = favoriteCloudItems) {
        if (isCaching || !isPlus) return
        cacheJob?.cancel()
        cacheJob = scope.launch {
            val missing = withContext(Dispatchers.IO) {
                candidates.filter { app.media.cachedDisplayed(it) == null }
            }
            if (missing.isEmpty()) {
                cachedFavorites = candidates.size
                return@launch
            }
            cacheError = null
            isCaching = true
            cacheProgress = 0 to missing.size
            var failed = 0
            try {
                missing.forEachIndexed { idx, item ->
                    try {
                        withContext(Dispatchers.IO) { app.media.displayed(item) }
                        cachedFavorites = minOf(candidates.size, cachedFavorites + 1)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        failed += 1
                    }
                    cacheProgress = (idx + 1) to missing.size
                }
                if (failed > 0) {
                    cacheError = "Couldn't cache $failed ${if (failed == 1) "photo" else "photos"}. Check your connection and tap Cache now."
                }
            } finally {
                isCaching = false
                cacheProgress = null
            }
        }
    }

    LaunchedEffect(Unit) {
        val pendingLocked = app.lockedFolder.pendingLocalIds.value
        val (computed, favs, cachedCount) = withContext(Dispatchers.IO) {
            val visible = app.store.items(ItemStatus.BackedUp).filter { item ->
                !item.locked && (item.localId == null || item.localId !in pendingLocked)
            }
            val samples = visible.map { item ->
                LibraryInsights.Sample(
                    createdAtMs = item.createdAt,
                    bytes = item.fileSize + (item.pairedVideoSize ?: 0L),
                    isVideo = item.kind == ItemKind.Video,
                    isLivePhoto = item.kind == ItemKind.LivePhoto,
                    hasLocation = item.latitude != null && item.longitude != null,
                )
            }
            val cloudFavs = visible.filter {
                it.favorite && it.kind != ItemKind.Video && it.localId == null && !it.parts["o"].isNullOrEmpty()
            }
            val alreadyCached = cloudFavs.count { app.media.cachedDisplayed(it) != null }
            Triple(LibraryInsights.compute(samples, ZoneId.systemDefault()), cloudFavs, alreadyCached)
        }
        report = computed
        favoriteCloudItems = favs
        cachedFavorites = cachedCount
        if (pinFavorites && isPlus && cachedCount < favs.size) {
            startCachingFavorites(favs)
        }
    }

    SettingsPage("Library Insights", onBack) {
        val r = report
        if (r == null) {
            Row(
                modifier = Modifier.padding(16.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CircularProgressIndicator(strokeWidth = 2.dp)
                Text("Calculating library stats…", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        } else if (r.totalItems == 0) {
            SectionHeader("Overview")
            Footnote("Back up your photos to see your library totals, size by year, and location stats here.")
        } else {
            SectionHeader("Overview")
            SettingRow("Total items", "%,d".format(r.totalItems))
            SettingRow("Total size", Formatter.formatShortFileSize(context, r.totalBytes))
            SettingRow("Photos", "%,d".format(r.photoCount))
            if (r.livePhotoCount > 0) SettingRow("Live Photos", "%,d".format(r.livePhotoCount))
            SettingRow("Videos", "%,d".format(r.videoCount))
            SettingRow("With location", "%,d".format(r.geotaggedCount))

            if (r.byYear.isNotEmpty()) {
                val maxCount = maxOf(r.byYear.maxOf { it.itemCount }, 1)
                SectionDivider()
                SectionHeader("By year")
                for (row in r.byYear) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                row.year.toString(),
                                style = MaterialTheme.typography.titleSmall.tabular(),
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                "${"%,d".format(row.itemCount)} · ${Formatter.formatShortFileSize(context, row.totalBytes)}",
                                style = MaterialTheme.typography.bodySmall.tabular(),
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        LinearProgressIndicator(
                            progress = { (row.itemCount.toFloat() / maxCount.toFloat()).coerceIn(0.02f, 1f) },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
        }

        SectionDivider()
        Row(
            modifier = Modifier.padding(start = 16.dp, top = 16.dp, end = 16.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text("Offline Travel Mode", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
            if (!isPlus) PlusBadge()
        }
        ToggleRow(
            title = "Pin Favorites for offline travel",
            detail = "Download your favorite cloud photos into Lelvo's local cache for flights and areas without signal. Locked Folder photos are never cached here.",
            on = pinFavorites,
            icon = R.drawable.ic_favorite,
        ) { on ->
            if (on && !isPlus) {
                showPaywall = true
            } else {
                pinFavorites = on
                app.prefs.pinFavoritesOffline = on
                if (on) {
                    startCachingFavorites()
                } else {
                    cacheJob?.cancel()
                    isCaching = false
                    cacheProgress = null
                    cacheError = null
                }
            }
        }
        if (pinFavorites && isPlus) {
            val progress = cacheProgress
            if (isCaching && progress != null) {
                Row(
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                    Text(
                        "Caching favorite photos (${progress.first} of ${progress.second})…",
                        style = MaterialTheme.typography.bodySmall.tabular(),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            } else if (favoriteCloudItems.isEmpty()) {
                Text(
                    "All favorite photos are already on this phone.",
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.green,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                )
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    val allDone = cachedFavorites >= favoriteCloudItems.size
                    Text(
                        "${"%,d".format(cachedFavorites)} of ${"%,d".format(favoriteCloudItems.size)} cloud favorites cached",
                        style = MaterialTheme.typography.bodySmall.tabular(),
                        color = if (allDone) palette.green else MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (!allDone) {
                        TextButton(onClick = { startCachingFavorites() }) {
                            Text("Cache now")
                        }
                    }
                }
            }
            cacheError?.let { err ->
                Text(
                    err,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                )
            }
        }
    }

    if (showPaywall) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.OfflineTravel,
            onDismiss = { showPaywall = false },
        )
    }
}
