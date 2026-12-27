package app.lelvo.android.settings

import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.ui.PlusBadge
import app.lelvo.core.index.ItemKind
import app.lelvo.core.index.ItemStatus
import app.lelvo.core.search.LibraryInsights
import app.lelvo.core.search.LibraryInsightsReport
import app.lelvo.data.PlusFeature
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Native Material 3 Library Insights & Offline Travel Mode screen (Phase 11, Plus).
 * Mirrors Apple `LibraryInsightsView.swift`.
 */
@Composable
internal fun LibraryInsightsScreen(app: LelvoApp, onBack: () -> Unit) {
    val context = LocalContext.current
    val isPlus by app.plus.isPlus.collectAsState()
    var pinFavorites by remember { mutableStateOf(app.prefs.pinFavoritesOffline) }
    var showPaywall by remember { mutableStateOf(false) }

    val report by produceState<LibraryInsightsReport?>(null) {
        value = withContext(Dispatchers.IO) {
            val items = app.store.items(ItemStatus.BackedUp)
            val samples = items.map { item ->
                LibraryInsights.Sample(
                    createdAtMs = item.createdAt,
                    bytes = item.fileSize + (item.pairedVideoSize ?: 0L),
                    isVideo = item.kind == ItemKind.Video,
                    isLivePhoto = item.kind == ItemKind.LivePhoto,
                    hasLocation = item.latitude != null && item.longitude != null,
                )
            }
            LibraryInsights.compute(samples)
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
                            Text(row.year.toString(), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                            Text(
                                "${"%,d".format(row.itemCount)} · ${Formatter.formatShortFileSize(context, row.totalBytes)}",
                                style = MaterialTheme.typography.bodySmall,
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
            detail = "Keep your favorite cloud photos cached on this phone for flights and areas without signal.",
            on = pinFavorites,
            icon = R.drawable.ic_favorite,
        ) { on ->
            if (on && !isPlus) {
                showPaywall = true
            } else {
                pinFavorites = on
                app.prefs.pinFavoritesOffline = on
            }
        }
    }

    if (showPaywall) {
        PlusPaywallSheet(
            app = app,
            feature = PlusFeature.MemoriesThemes,
            onDismiss = { showPaywall = false },
        )
    }
}
