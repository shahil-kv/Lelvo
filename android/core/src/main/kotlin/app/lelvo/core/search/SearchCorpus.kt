package app.lelvo.core.search

import app.lelvo.core.backup.SmartCleanupPolicy
import app.lelvo.core.index.GalleryEntry
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * What each timeline entry is found by, and the suggestions under an empty field (iOS `SearchService.index` and
 * `suggestions`). Things in photos come from the phone's labeller; text in photos isn't read on Android yet.
 */
object SearchCorpus {
    /** A photo's location: the phone file's (read by the app) or the backup's. */
    fun location(e: GalleryEntry, phone: (String) -> Pair<Double, Double>?): Pair<Double, Double>? {
        e.asset?.let { a -> phone(a.localId)?.let { return it } }
        val item = e.item ?: return null
        val lat = item.latitude ?: return null
        val lon = item.longitude ?: return null
        return if (lat == 0.0 && lon == 0.0) null else lat to lon
    }

    fun cell(e: GalleryEntry, phone: (String) -> Pair<Double, Double>?): String? =
        location(e, phone)?.let { (lat, lon) -> SearchMatcher.placeCell(lat, lon) }

    /** Free index (dates, places, filenames, albums, kinds) and full index including ML Kit things (#16D). */
    data class Indexes(val free: SearchIndex, val full: SearchIndex)

    /**
     * The inverted indexes of every entry's words, in timeline order. [places]: cell → "City, State, Country".
     * [things]: what is in the photo ("christmas_tree") — Plus-only in the full index.
     * Pass [includeFree] = `false` for Plus users so only the full index is built (halving CPU and RAM, matching Apple).
     */
    fun index(
        entries: List<GalleryEntry>, places: Map<String, String>, phone: (String) -> Pair<Double, Double>?,
        zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault(),
        includeFree: Boolean = true,
        things: (GalleryEntry) -> List<String> = { emptyList() },
    ): Indexes {
        val freePairs = if (includeFree) ArrayList<Pair<String, List<String>>>(entries.size) else null
        val fullPairs = ArrayList<Pair<String, List<String>>>(entries.size)
        for (e in entries) {
            val free = SearchMatcher.dateWords(e.date, zone, locale).toMutableList()
            cell(e, phone)?.let { places[it] }?.let { free += SearchMatcher.words(it) }
            e.item?.let { free += SearchMatcher.words((it.albums + it.filename).joinToString(" ")) }
            // Android's own albums are folders: "whatsapp", "camera", "screenshots" find their photos.
            e.asset?.let { free += SearchMatcher.words(listOfNotNull(it.filename, it.bucketName).joinToString(" ")) }
            free += kindWords(e)
            if (freePairs != null) freePairs += e.id to free
            val full = free.toMutableList()
            full += SearchMatcher.words(things(e).joinToString(" ") { it.replace('_', ' ') })
            fullPairs += e.id to full
        }
        return Indexes(
            free = if (freePairs != null) SearchIndex(freePairs) else SearchIndex(emptyList()),
            full = SearchIndex(fullPairs),
        )
    }

    fun kindWords(e: GalleryEntry): List<String> = buildList {
        if (e.isVideo) addAll(listOf("video", "videos"))
        if (e.isLive) addAll(listOf("live", "photo"))
        if (!e.isVideo) addAll(listOf("photo", "photos"))
        if (e.isFavorite) addAll(listOf("favorite", "favourite", "favorites"))
        if (SmartCleanupPolicy.isScreenshotBucket(e.asset?.bucketName)) addAll(listOf("screenshot", "screenshots"))
    }

    enum class Category { PLACE, MONTH, KIND }

    /** The kinds of photo search knows by name (iOS `SearchSuggestions.Kind`). Titles are words the index has for them. */
    enum class Kind(val title: String) {
        VIDEOS("Videos"), FAVORITES("Favorites"), SCREENSHOTS("Screenshots"), LIVE_PHOTOS("Live photos"),
    }

    /**
     * A place, month or kind: what is shown and typed into the field, how many items it found (for order only: its
     * search can also match file names and albums), and the newest one for its cover.
     */
    data class Item(val category: Category, val title: String, val count: Int, val coverId: String, val kind: Kind? = null) {
        /** [title] through `SearchMatcher.words`, made once so matching while typing does no string work. */
        internal val words: List<String> = SearchMatcher.words(title)
        val id: String get() = "$category|$title"
    }

    /** Places (most items first), months (newest first) and kinds (in [Kind] order, only ones with items). */
    data class Suggestions(val places: List<Item>, val months: List<Item>, val kinds: List<Item> = emptyList()) {
        val coverIds: Set<String> get() = (places + months + kinds).mapTo(HashSet()) { it.coverId }

        /**
         * Places, kinds and months with a word starting with each typed word, most items first, at most [limit]. One
         * that is exactly the typed text is left out: it was just chosen, and its photos are already showing.
         */
        fun matching(query: String, limit: Int = 3): List<Item> {
            val terms = SearchMatcher.words(query)
            if (terms.isEmpty() || limit <= 0) return emptyList()
            // A stable sort: ties keep places, kinds, months in their own order (newest month first).
            return (places + kinds + months)
                .filter { it.words != terms && SearchMatcher.matches(terms, it.words) }
                .sortedByDescending { it.count }
                .take(limit)
        }
    }

    /** Collects suggestions from timeline entries given newest first (iOS `SearchSuggestions.Builder`). */
    class Builder {
        private val places = HashMap<String, IntArray>()
        private val placeCovers = HashMap<String, String>()
        private val months = LinkedHashMap<String, IntArray>()
        private val monthCovers = HashMap<String, String>()
        private val kinds = java.util.EnumMap<Kind, IntArray>(Kind::class.java)
        private val kindCovers = java.util.EnumMap<Kind, String>(Kind::class.java)

        fun add(id: String, place: String?, month: String?, kinds: Set<Kind>) {
            place?.trim()?.takeIf { it.isNotEmpty() }?.let { name ->
                places.getOrPut(name) { IntArray(1) }[0]++
                placeCovers.putIfAbsent(name, id)
            }
            month?.takeIf { it.isNotEmpty() }?.let { m ->
                months.getOrPut(m) { IntArray(1) }[0]++
                monthCovers.putIfAbsent(m, id)
            }
            for (k in kinds) {
                this.kinds.getOrPut(k) { IntArray(1) }[0]++
                kindCovers.putIfAbsent(k, id)
            }
        }

        fun build(): Suggestions = Suggestions(
            places = places.entries
                .sortedWith(compareByDescending<Map.Entry<String, IntArray>> { it.value[0] }.thenBy { it.key })
                .map { Item(Category.PLACE, it.key, it.value[0], placeCovers.getValue(it.key)) },
            months = months.entries.map { Item(Category.MONTH, it.key, it.value[0], monthCovers.getValue(it.key)) },
            kinds = Kind.entries.mapNotNull { k -> kinds[k]?.let { Item(Category.KIND, k.title, it[0], kindCovers.getValue(k), k) } },
        )
    }

    /** The kinds an entry is suggested under, from the same facts as [kindWords]. */
    fun kinds(e: GalleryEntry): Set<Kind> = buildSet {
        if (e.isVideo) add(Kind.VIDEOS)
        if (e.isLive) add(Kind.LIVE_PHOTOS)
        if (e.isFavorite) add(Kind.FAVORITES)
        if (SmartCleanupPolicy.isScreenshotBucket(e.asset?.bucketName)) add(Kind.SCREENSHOTS)
    }

    /** Places (by city, the first part of the name), months and kinds, each with its newest item as the cover. */
    fun suggestions(
        entries: List<GalleryEntry>, places: Map<String, String>, phone: (String) -> Pair<Double, Double>?,
        zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault(),
    ): Suggestions {
        val format = DateTimeFormatter.ofPattern("LLLL yyyy", locale)
        val builder = Builder()
        // The timeline is in date order, so each month's name is made once rather than once per photo.
        var monthKey = -1
        var monthName: String? = null
        for (e in entries) {
            val name = cell(e, phone)?.let { places[it] }?.substringBefore(',')
            val month = e.date?.let { d ->
                val day = Instant.ofEpochMilli(d).atZone(zone)
                val key = day.year * 12 + day.monthValue
                if (key != monthKey) { monthKey = key; monthName = format.format(day) }
                monthName
            }
            builder.add(e.id, name, month, kinds(e))
        }
        return builder.build()
    }
}
