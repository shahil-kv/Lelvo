package app.lelvo.data.media

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.os.Build
import android.os.Environment
import android.os.StatFs
import android.provider.MediaStore
import android.util.Size
import app.lelvo.core.index.AssetKey
import app.lelvo.core.index.PhoneAsset
import app.lelvo.core.index.captureDate
import app.lelvo.core.index.date
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Access to the phone's photos, the Android side of the iPhone's `PHAuthorizationStatus`. Android 14+ has partial
 * access ("Allow limited access"), like the iPhone's Limited; Android 10–12 ask for storage instead.
 */
class PhotoAccess(context: Context) {
    private val app = context.applicationContext
    private val mediaWhere =
        "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (${MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE}, ${MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO})"

    /** Newest first. Cleared when the phone gallery changes, so a scrub doesn't list every file again. */
    @Volatile private var rankCache: List<Ranked>? = null

    /** True once every photo has been ordered. The first screen must not wait for that on a large library. */
    fun ranked(): Boolean = rankCache != null
    @Volatile private var idCache: Set<String>? = null
    private val manualChanges = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    @Volatile private var lastObservedStatus: Status? = null

    private class Ranked(val id: String, val date: Long)
    // Not in the settings file on purpose: Android itself remembers a denial across a sign-out, so this must too.
    private val prefs = app.getSharedPreferences("photos", Context.MODE_PRIVATE)

    enum class Status { NotAsked, Full, Partial, Denied }

    /** The permissions to ask for, in one system prompt. */
    val permissions: Array<String> = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO,
            Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED, Manifest.permission.ACCESS_MEDIA_LOCATION)
        Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO,
            Manifest.permission.ACCESS_MEDIA_LOCATION)
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.ACCESS_MEDIA_LOCATION)
    }

    fun status(): Status {
        fun has(p: String) = app.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED
        val full = if (Build.VERSION.SDK_INT >= 33) has(Manifest.permission.READ_MEDIA_IMAGES) && has(Manifest.permission.READ_MEDIA_VIDEO)
        else has(Manifest.permission.READ_EXTERNAL_STORAGE)
        return when {
            full -> Status.Full
            Build.VERSION.SDK_INT >= 34 && has(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED) -> Status.Partial
            prefs.getBoolean(ASKED, false) -> Status.Denied
            else -> Status.NotAsked
        }
    }

    /** Called after the system prompt closes, whatever the answer. */
    fun markAsked(): Status {
        prefs.edit().putBoolean(ASKED, true).apply()
        return status().also { AppLog.info("Photos access: $it") }
    }

    data class Stats(
        val items: Int,
        val bytes: Long,
        val free: Long,
        val photos: Int = 0,
        val videos: Int = 0,
        val oldestYear: Int? = null,
        val newestYear: Int? = null,
        val totalDeviceBytes: Long = 0L,
    ) {
        val years: Int
            get() = when {
                oldestYear != null && newestYear != null -> (newestYear - oldestYear + 1).coerceAtLeast(1)
                items > 0 -> 1
                else -> 0
            }
    }

    /** How many photos and videos this phone has (or shared with Lelvo), their size, year span, and free space. */
    suspend fun stats(): Stats = withContext(Dispatchers.IO) {
        var photos = 0
        var videos = 0
        var bytes = 0L
        var minMs = Long.MAX_VALUE
        var maxMs = Long.MIN_VALUE
        // Ignore bogus epoch-0 / pre-1990 timestamps from corrupted EXIF headers.
        val minReasonableMs = 631_152_000_000L // 1990-01-01T00:00:00Z
        val columns = arrayOf(
            MediaStore.MediaColumns.SIZE,
            MediaStore.MediaColumns.DATE_TAKEN,
            MediaStore.MediaColumns.DATE_ADDED,
        )
        for ((uri, isVideo) in listOf(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI to false,
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI to true,
        )) {
            runCatching {
                app.contentResolver.query(uri, columns, null, null, null)?.use { c ->
                    while (c.moveToNext()) {
                        if (isVideo) videos++ else photos++
                        bytes += c.getLong(0).coerceAtLeast(0L)
                        val taken = if (c.isNull(1)) 0L else c.getLong(1)
                        val added = if (c.isNull(2)) 0L else c.getLong(2) * 1000L
                        val ts = if (taken >= minReasonableMs) taken else added
                        if (ts >= minReasonableMs) {
                            if (ts < minMs) minMs = ts
                            if (ts > maxMs) maxMs = ts
                        }
                    }
                }
            }.onFailure { AppLog.error("Photos: count failed: ${it::class.simpleName}") }
        }
        val items = photos + videos
        val statFs = runCatching { StatFs(Environment.getDataDirectory().path) }.getOrNull()
        val free = statFs?.availableBytes ?: 0L
        val total = statFs?.totalBytes ?: 0L
        val cal = java.util.Calendar.getInstance()
        val oldestYear = if (minMs != Long.MAX_VALUE) {
            cal.timeInMillis = minMs
            cal.get(java.util.Calendar.YEAR)
        } else null
        val newestYear = if (maxMs != Long.MIN_VALUE) {
            cal.timeInMillis = maxMs
            cal.get(java.util.Calendar.YEAR)
        } else null
        AppLog.info("Intro: library has $items items ($photos photos, $videos videos), ${bytes shr 20} MB")
        Stats(
            items = items,
            bytes = bytes,
            free = free,
            photos = photos,
            videos = videos,
            oldestYear = oldestYear,
            newestYear = newestYear,
            totalDeviceBytes = total,
        )
    }

    /** Thumbnails of the newest photos, newest first. */
    suspend fun recent(limit: Int, size: Int): List<Bitmap> = withContext(Dispatchers.IO) {
        val ids = mutableListOf<Long>()
        runCatching {
            app.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.Images.Media._ID),
                null, null, "${MediaStore.Images.Media.DATE_ADDED} DESC")?.use { c ->
                while (c.moveToNext() && ids.size < limit) ids += c.getLong(0)
            }
        }
        ids.mapNotNull { id ->
            val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
            runCatching { app.contentResolver.loadThumbnail(uri, Size(size, size), null) }.getOrNull()
        }
    }

    /**
     * Every photo and video this app can see, as linking needs them: MediaStore id (images and videos share one id
     * space), file name, capture time and the size as shown (turned photos swap width and height, like Photos' size).
     */
    suspend fun assetKeys(): List<AssetKey> = withContext(Dispatchers.IO) {
        val out = ArrayList<AssetKey>()
        val orientation = if (Build.VERSION.SDK_INT >= 30) MediaStore.MediaColumns.ORIENTATION else null
        for ((uri, turned) in listOf(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI to (orientation ?: MediaStore.Images.ImageColumns.ORIENTATION),
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI to orientation,
        )) {
            val columns = listOfNotNull(MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.DATE_TAKEN,
                MediaStore.MediaColumns.WIDTH, MediaStore.MediaColumns.HEIGHT, turned).toTypedArray()
            runCatching {
                app.contentResolver.query(uri, columns, null, null, null)?.use { c ->
                    while (c.moveToNext()) {
                        val row = runCatching {
                            val w = c.getInt(3); val h = c.getInt(4)
                            val sideways = turned != null && c.getInt(5).let { it == 90 || it == 270 }
                            AssetKey(
                                localId = c.getLong(0).toString(), filename = c.text(1).orEmpty(),
                                takenAt = if (c.isNull(2)) null else c.getLong(2),
                                width = if (sideways) h else w, height = if (sideways) w else h,
                            )
                        }.getOrNull()
                        if (row != null) out += row
                    }
                }
            }.onFailure { AppLog.error("Photos: listing failed: ${it::class.simpleName}") }
        }
        out
    }

    /**
     * Every phone photo and video, newest first. [limit]: only the newest ones, so the first screen of a large
     * library draws without holding every photo. Empty without access.
     *
     * The cutoff uses [captureDate], the same date the grid uses. Asking MediaStore for the highest `DATE_TAKEN`
     * and then stopping leaves out a photo whose capture date is still empty: a new camera shot, a screenshot, a
     * download. Collections reads every photo and shows it under today; this page never received the file.
     */
    suspend fun assets(limit: Int? = null, skip: Int = 0): List<PhoneAsset> = withContext(Dispatchers.IO) {
        val status = status()
        if (status != Status.Full && status != Status.Partial) return@withContext emptyList()
        val ids = if (limit != null) {
            val rows = ranks()
            if (rows.isEmpty() || skip >= rows.size) emptyList()
            else rows.subList(skip.coerceAtLeast(0), minOf(rows.size, skip.coerceAtLeast(0) + limit)).map { it.id }
        } else null
        if (ids != null && ids.isEmpty()) return@withContext emptyList()
        readAssets(ids).sortedByDescending { it.date ?: Long.MIN_VALUE }
    }

    /**
     * The newest [limit] photos without waiting to order the whole library. A full order is what left Photos and
     * Collections blank for minutes on a phone with tens of thousands of files. Uses the ranked list once that exists.
     */
    suspend fun assetsRecent(limit: Int): List<PhoneAsset> {
        if (rankCache != null) return assets(limit = limit, skip = 0)
        return withContext(Dispatchers.IO) {
            val status = status()
            if (status != Status.Full && status != Status.Partial) return@withContext emptyList()
            readRecent(limit).sortedByDescending { it.date ?: Long.MIN_VALUE }
        }
    }

    /** Capture date of every photo, newest first. Dates only, so the scrubber can name a day without loading it. */
    suspend fun dates(): LongArray = withContext(Dispatchers.IO) {
        val status = status()
        if (status != Status.Full && status != Status.Partial) return@withContext LongArray(0)
        val rows = ranks()
        LongArray(rows.size) { rows[it].date }
    }

    private val rankLock = Any()

    /** One pass over id and date, kept until the gallery changes. */
    private fun ranks(): List<Ranked> = synchronized(rankLock) {
        rankCache?.let { return@synchronized it }
        val rows = ArrayList<Ranked>(256)
        val uri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        runCatching {
            app.contentResolver.query(
                uri,
                arrayOf(
                    MediaStore.Files.FileColumns._ID, MediaStore.MediaColumns.DATE_TAKEN,
                    MediaStore.MediaColumns.DATE_ADDED, MediaStore.MediaColumns.DATE_MODIFIED,
                ),
                mediaWhere, null, null,
            )?.use { c ->
                while (c.moveToNext()) {
                    val taken = if (c.isNull(1)) null else c.getLong(1)
                    val added = if (c.isNull(2)) null else c.getLong(2) * 1000
                    val modified = if (c.isNull(3)) null else c.getLong(3)
                    rows += Ranked(c.getLong(0).toString(), captureDate(taken, modified, added) ?: Long.MIN_VALUE)
                }
            }
        }.onFailure { AppLog.error("Photos: newest page failed: ${it::class.simpleName}") }
        rows.sortByDescending { it.date }
        rankCache = rows
        idCache = null
        AppLog.info("Photos: ranked ${rows.size}")
        rows
    }

    /** [only] null reads every photo. Otherwise just those MediaStore ids. */
    private fun readAssets(only: List<String>?): List<PhoneAsset> {
        val out = ArrayList<PhoneAsset>()
        val uri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val columns = assetColumns()
        fun read(selection: String, args: Array<String>?) {
            app.contentResolver.query(uri, columns, selection, args, null)?.use { c ->
                while (c.moveToNext()) asset(c)?.let { out += it }
            }
        }
        runCatching {
            if (only == null) read(mediaWhere, null)
            else only.chunked(500).forEach { chunk ->
                read(
                    "$mediaWhere AND ${MediaStore.Files.FileColumns._ID} IN (${chunk.joinToString(",") { "?" }})",
                    chunk.toTypedArray(),
                )
            }
        }.onFailure { AppLog.error("Photos: timeline listing failed: ${it::class.simpleName}") }
        return out
    }

    /** Newest by the date the file was added. That column is indexed; ordering every capture date is not. */
    private fun readRecent(limit: Int): List<PhoneAsset> {
        val out = ArrayList<PhoneAsset>()
        val uri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val args = android.os.Bundle().apply {
            putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION, mediaWhere)
            putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(MediaStore.MediaColumns.DATE_ADDED))
            putInt(android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION, android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
            putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, limit)
        }
        runCatching {
            app.contentResolver.query(uri, assetColumns(), args, null)?.use { c ->
                while (c.moveToNext()) asset(c)?.let { out += it }
            }
        }.onFailure { AppLog.error("Photos: recent page failed: ${it::class.simpleName}") }
        AppLog.info("Photos: recent page ${out.size}")
        return out
    }

    private fun assetColumns(): Array<String> {
        val favorite = if (Build.VERSION.SDK_INT >= 30) MediaStore.MediaColumns.IS_FAVORITE else null
        return listOfNotNull(
            MediaStore.Files.FileColumns._ID, MediaStore.Files.FileColumns.MEDIA_TYPE, MediaStore.MediaColumns.DATE_TAKEN,
            MediaStore.MediaColumns.DATE_ADDED, MediaStore.MediaColumns.DURATION, MediaStore.MediaColumns.WIDTH,
            MediaStore.MediaColumns.HEIGHT, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.BUCKET_ID,
            MediaStore.MediaColumns.BUCKET_DISPLAY_NAME, MediaStore.MediaColumns.DATE_MODIFIED, favorite,
        ).toTypedArray()
    }

    private fun asset(c: android.database.Cursor): PhoneAsset? = runCatching {
        val favorite = Build.VERSION.SDK_INT >= 30
        val video = c.getInt(1) == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
        val taken = if (c.isNull(2)) null else c.getLong(2)
        PhoneAsset(
            localId = c.getLong(0).toString(), takenAt = taken, isVideo = video,
            duration = if (video && !c.isNull(4)) c.getLong(4) / 1000.0 else null,
            width = c.getInt(5), height = c.getInt(6), filename = c.text(7).orEmpty(),
            isFavorite = favorite && c.getInt(11) == 1, addedAt = c.getLong(3) * 1000,
            bucketId = c.text(8), bucketName = c.text(9), modifiedAt = c.getLong(10),
        )
    }.getOrNull()

    /** MediaStore ids of every photo and video. Ids only, so a large library stays a set of strings. */
    suspend fun localIds(): Set<String> = withContext(Dispatchers.IO) {
        val status = status()
        if (status != Status.Full && status != Status.Partial) return@withContext emptySet()
        idCache?.let { return@withContext it }
        val rows = ranks()
        rows.mapTo(HashSet(rows.size)) { it.id }.also { idCache = it }
    }

    /** Capture dates of the newest [limit] photos, newest first. Dates only, for Search's month list. */
    suspend fun newestDates(limit: Int): List<Long> = withContext(Dispatchers.IO) {
        val status = status()
        if (status != Status.Full && status != Status.Partial) return@withContext emptyList()
        val out = ArrayList<Long>()
        val uri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
        val where = "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (${MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE}, ${MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO})"
        runCatching {
            val cursor = if (Build.VERSION.SDK_INT >= 30) app.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATE_TAKEN, MediaStore.MediaColumns.DATE_ADDED), android.os.Bundle().apply {
                putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION, where)
                putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(MediaStore.MediaColumns.DATE_TAKEN))
                putInt(android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION, android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
                putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, limit)
            }, null)
            else app.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATE_TAKEN, MediaStore.MediaColumns.DATE_ADDED), where, null, "${MediaStore.MediaColumns.DATE_TAKEN} DESC LIMIT $limit")
            cursor?.use { c ->
                while (c.moveToNext()) {
                    val taken = if (c.isNull(0)) null else c.getLong(0)
                    val added = if (c.isNull(1)) null else c.getLong(1) * 1000
                    (taken ?: added)?.let { out += it }
                }
            }
        }.onFailure { AppLog.error("Photos: date listing failed: ${it::class.simpleName}") }
        out
    }

    /**
     * MediaStore ids of every favorite on this phone (iOS `favoriteIdentifiers`), in one query however big the
     * library. Null without full access or before Android 11: with partial access, photos Lelvo can't see would look
     * unfavorited. A query that fails is null too, never "none are favorites".
     */
    suspend fun favoriteIds(): Set<String>? = withContext(Dispatchers.IO) {
        if (Build.VERSION.SDK_INT < 30 || status() != Status.Full) return@withContext null
        runCatching {
            val out = HashSet<String>()
            app.contentResolver.query(
                MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL), arrayOf(MediaStore.Files.FileColumns._ID),
                "${MediaStore.MediaColumns.IS_FAVORITE} = 1", null, null,
            )?.use { c -> while (c.moveToNext()) out += c.getLong(0).toString() } ?: return@runCatching null
            out
        }.onFailure { AppLog.warn("Photos: favorites query failed: ${it::class.simpleName}") }.getOrNull()
    }

    /** The favorite of each of these photos still on the phone, read again right before acting on it. */
    suspend fun favorites(localIds: Collection<String>): Map<String, Boolean> = withContext(Dispatchers.IO) {
        if (Build.VERSION.SDK_INT < 30 || localIds.isEmpty()) return@withContext emptyMap()
        val out = HashMap<String, Boolean>()
        localIds.chunked(500).forEach { chunk ->
            runCatching {
                app.contentResolver.query(
                    MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL),
                    arrayOf(MediaStore.Files.FileColumns._ID, MediaStore.MediaColumns.IS_FAVORITE),
                    "${MediaStore.Files.FileColumns._ID} IN (${chunk.joinToString(",") { "?" }})", chunk.toTypedArray(), null,
                )?.use { c -> while (c.moveToNext()) out[c.getLong(0).toString()] = c.getInt(1) == 1 }
            }
        }
        out
    }

    /** Content Uris by MediaStore id, for the system's favorite prompt (photo or video decided by MediaStore). */
    suspend fun uris(localIds: Collection<String>): List<android.net.Uri> = withContext(Dispatchers.IO) {
        val out = ArrayList<android.net.Uri>()
        localIds.chunked(500).forEach { chunk ->
            runCatching {
                app.contentResolver.query(
                    MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL),
                    arrayOf(MediaStore.Files.FileColumns._ID, MediaStore.Files.FileColumns.MEDIA_TYPE),
                    "${MediaStore.Files.FileColumns._ID} IN (${chunk.joinToString(",") { "?" }})", chunk.toTypedArray(), null,
                )?.use { c ->
                    while (c.moveToNext()) {
                        val video = c.getInt(1) == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
                        out += ContentUris.withAppendedId(
                            if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI, c.getLong(0),
                        )
                    }
                }
            }
        }
        out
    }

    /** The content Uri of a phone photo or video, for thumbnails, the viewer, sharing and deleting. */
    fun uri(asset: PhoneAsset): android.net.Uri = ContentUris.withAppendedId(
        if (asset.isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI, asset.localId.toLong(),
    )

    /** Invalidates local caches and signals timeline flows immediately (e.g. right after Save to Photos). */
    fun notifyChanged() {
        rankCache = null
        idCache = null
        manualChanges.tryEmit(Unit)
    }

    /**
     * Re-checks photo permission (call on ON_RESUME / pull-to-refresh). MediaStore's ContentObserver does not fire
     * when the user grants or expands permission in system Settings, so this invalidates caches and triggers a reload.
     */
    fun refreshIfPermissionChanged(force: Boolean = false) {
        val current = status()
        val previous = lastObservedStatus
        lastObservedStatus = current
        if (force || (previous != null && previous != current)) {
            rankCache = null
            idCache = null
            manualChanges.tryEmit(Unit)
        }
    }

    /** Emits once at start and again (at most every 1.5 s) when photos or permissions change. */
    fun changes(): Flow<Unit> = callbackFlow {
        if (lastObservedStatus == null) lastObservedStatus = status()
        val observer = object : android.database.ContentObserver(android.os.Handler(android.os.Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                rankCache = null
                idCache = null
                trySend(Unit)
            }
        }
        // Observe Images and Videos (not `MediaStore.Files`), so non-media file writes (downloads, logs, other apps'
        // caches) never invalidate `rankCache` and force a 50k-photo re-rank.
        app.contentResolver.registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, observer)
        app.contentResolver.registerContentObserver(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true, observer)
        val manualJob = launch { manualChanges.collect { trySend(Unit) } }
        trySend(Unit)
        awaitClose {
            manualJob.cancel()
            app.contentResolver.unregisterContentObserver(observer)
        }
    }.conflate().throttle(1_500)

    private companion object { const val ASKED = "asked" }
}

/** Like iOS's throttled timeline reload: the first change shows at once, later ones at most every [ms]. */
private fun Flow<Unit>.throttle(ms: Long): Flow<Unit> = flow {
    var last = 0L
    collect {
        val wait = last + ms - System.currentTimeMillis()
        if (wait > 0) kotlinx.coroutines.delay(wait)
        last = System.currentTimeMillis()
        emit(Unit)
    }
}
