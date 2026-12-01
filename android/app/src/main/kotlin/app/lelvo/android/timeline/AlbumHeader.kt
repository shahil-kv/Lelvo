package app.lelvo.android.timeline

import android.text.format.DateUtils
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lelvo.android.LelvoApp
import app.lelvo.android.R
import app.lelvo.android.collections.CollectionPage
import app.lelvo.android.collections.Cover
import app.lelvo.core.index.GalleryEntry
import app.lelvo.core.memories.Memories
import app.lelvo.core.memories.MemoryCard
import app.lelvo.core.search.SearchCorpus
import java.text.NumberFormat

/**
 * What an album's header shows (iOS `AlbumHeaderFacts`), worked out off the main thread from its items, newest first.
 * [cover] is the newest item on this phone, else the newest one: a phone photo gives a sharp cover at full width.
 */
internal class AlbumFacts(
    val entries: List<GalleryEntry>,
    val cover: GalleryEntry?,
    val photos: Int,
    val videos: Int,
    val first: Long?,
    val last: Long?,
    /** What Play plays, picked the way a memory's photos are. Null when nothing has a date. */
    val story: Memories.Memory?,
    val hasPlaces: Boolean,
) {
    /** Albums with only a few items get a plain title instead of a large cover (option B in the design review). */
    val showsCover: Boolean get() = entries.size >= COVER_MINIMUM

    fun storyPage(title: String): CollectionPage.Story {
        val memory = story!!
        val byId = entries.associateBy { it.id }
        return CollectionPage.Story(
            MemoryCard(memory, title, ""), memory.ids.mapNotNull(byId::get), memory.allIds.toSet(), byId = byId,
        )
    }

    companion object {
        const val COVER_MINIMUM = 4

        fun of(entries: List<GalleryEntry>, phone: (String) -> Pair<Double, Double>?): AlbumFacts {
            var photos = 0
            var videos = 0
            var hasPlaces = false
            val story = ArrayList<Memories.Photo>(entries.size)
            for (e in entries) {
                if (e.isVideo) videos++ else photos++
                val place = SearchCorpus.location(e, phone)
                if (place != null) hasPlaces = true
                e.date?.let { story += Memories.Photo(e.id, it, place?.first, place?.second) }
            }
            val dates = entries.mapNotNull { it.date }
            return AlbumFacts(
                entries, entries.firstOrNull { it.asset != null } ?: entries.firstOrNull(), photos, videos,
                dates.minOrNull(), dates.maxOrNull(), Memories.album(story), hasPlaces,
            )
        }
    }
}

/**
 * The top of an album, like Ente's redesigned albums in Google Photos' shape: a large rounded cover with the name and
 * dates on it, then Play and Map as assist chips. Small albums get the name and dates as plain text.
 */
@Composable
internal fun AlbumHeader(title: String, facts: AlbumFacts, app: LelvoApp, onPlay: () -> Unit, onMap: () -> Unit) {
    val context = LocalContext.current
    val detail = remember(facts) {
        val parts = ArrayList<String>()
        if (facts.first != null && facts.last != null) {
            parts += DateUtils.formatDateRange(
                context, facts.first, facts.last,
                DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_YEAR or DateUtils.FORMAT_ABBREV_MONTH,
            )
        }
        val counts = listOf(facts.photos to ("photo" to "photos"), facts.videos to ("video" to "videos"))
            .filter { it.first > 0 }
            .joinToString(", ") { (n, words) -> "${NumberFormat.getIntegerInstance().format(n)} ${if (n == 1) words.first else words.second}" }
        if (counts.isNotEmpty()) parts += counts
        parts.joinToString(" · ")
    }
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp)) {
        if (facts.showsCover) {
            Box(
                Modifier.padding(horizontal = 16.dp, vertical = 8.dp).fillMaxWidth().height(260.dp).clip(RoundedCornerShape(24.dp)),
                contentAlignment = Alignment.BottomStart,
            ) {
                Cover(facts.cover, app, R.drawable.ic_photo_library, Modifier.fillMaxSize())
                Column(
                    Modifier.fillMaxWidth()
                        .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.6f))))
                        .padding(start = 20.dp, end = 20.dp, top = 48.dp, bottom = 18.dp),
                ) {
                    Text(
                        title, style = MaterialTheme.typography.headlineMedium, color = Color.White, maxLines = 2,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.semantics { heading() },
                    )
                    if (detail.isNotEmpty()) Text(detail, style = MaterialTheme.typography.bodyMedium, color = Color.White.copy(alpha = 0.88f))
                }
            }
        } else {
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                Text(title, style = MaterialTheme.typography.headlineMedium, modifier = Modifier.semantics { heading() })
                if (detail.isNotEmpty()) Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (facts.story != null || facts.hasPlaces) {
            Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (facts.story != null) AssistChip(
                    onClick = onPlay, label = { Text("Play") },
                    leadingIcon = { Icon(painterResource(R.drawable.ic_play), null, Modifier.size(AssistChipDefaults.IconSize)) },
                )
                if (facts.hasPlaces) AssistChip(
                    onClick = onMap, label = { Text("Map") },
                    leadingIcon = { Icon(painterResource(R.drawable.ic_map), null, Modifier.size(AssistChipDefaults.IconSize)) },
                )
            }
        }
    }
}
