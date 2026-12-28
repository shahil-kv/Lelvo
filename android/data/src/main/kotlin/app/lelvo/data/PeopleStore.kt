package app.lelvo.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.PointF
import android.graphics.Rect
import android.media.FaceDetector
import android.util.Size
import app.lelvo.core.index.PhoneAsset
import app.lelvo.core.search.DetectedFace
import app.lelvo.core.search.PeopleClustering
import app.lelvo.core.search.PeopleOverrides
import app.lelvo.core.search.PersonCluster
import app.lelvo.core.search.SemanticVector
import app.lelvo.core.support.AppLog
import app.lelvo.data.index.LibraryStore
import app.lelvo.data.media.PhotoAccess
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.label.ImageLabeling
import com.google.mlkit.vision.label.defaults.ImageLabelerOptions
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Snapshot of People & Pets UI state on Android (mirrors Apple `PeopleStore`). */
data class PeopleUiState(
    val clusters: List<PersonCluster> = emptyList(),
    val isScanning: Boolean = false,
    val scannedCount: Int = 0,
    val totalCount: Int = 0,
    val error: String? = null,
)

/**
 * Step 10 (Plus): On-Device People & Pets scanner and clustering store on Android.
 * - Uses Android's built-in `FaceDetector` + bundled ML Kit Image Labeling for pets (zero new dependencies).
 * - Strictly local MediaStore photos only — NEVER downloads cloud photos from Telegram, Drive, or S3.
 * - Strictly excludes synced and pending Locked Folder items, and immediately purges newly locked photos.
 * - Persists faces, scanned photo IDs, and user overrides (name, merge, split, hide, cover) in `noBackupFilesDir`.
 * - Model-swappable: crop descriptors can be upgraded to dedicated face embeddings from `models-v1`.
 */
class PeopleStore(
    context: Context,
    private val photos: PhotoAccess,
    private val store: LibraryStore,
    private val plus: PlusStore,
    private val lockedFolder: LockedFolderStore,
) {
    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val dir = File(appContext.noBackupFilesDir, "people").apply { mkdirs() }
    private val facesFile = File(dir, "people-faces.json")
    private val overridesFile = File(dir, "people-overrides.json")
    private val scannedFile = File(dir, "people-scanned.json")

    private val lock = Mutex()
    private var detectedFaces = mutableListOf<DetectedFace>()
    private var overrides = PeopleOverrides()
    private var scannedPhotoKeys = HashSet<String>()
    @Volatile private var scanJob: Job? = null
    private var loaded = false

    private val _state = MutableStateFlow(PeopleUiState())
    val state: StateFlow<PeopleUiState> = _state.asStateFlow()

    init {
        scope.launch { ensureLoaded() }
    }

    /** Ensures disk persistence is loaded once off the main thread. */
    suspend fun ensureLoaded() {
        lock.withLock {
            if (loaded) return
            loaded = true
            detectedFaces = loadFacesLocked()
            overrides = loadOverridesLocked()
            scannedPhotoKeys = loadScannedLocked()
            detectedFaces.forEach { scannedPhotoKeys += it.photoKey }
            reclusterLocked()
        }
    }

    /** Scans local phone photos (newest first, up to [maxAssets]) for faces and pets. */
    fun startScan(maxAssets: Int = 600) {
        if (!plus.isPlus.value) return
        if (scanJob?.isActive == true) return
        scanJob = scope.launch {
            ensureLoaded()
            _state.value = _state.value.copy(isScanning = true, scannedCount = 0, totalCount = 0, error = null)
            try {
                val allAssets = photos.assets(limit = maxAssets).filter { !it.isVideo }
                val syncedLocked = runCatching {
                    store.items().first().filter { it.locked }.mapNotNullTo(HashSet()) { it.localId }
                }.getOrDefault(emptySet())
                val pendingLocked = lockedFolder.pendingLocalIds.value
                val locked = syncedLocked + pendingLocked

                // Purge any locked photos that may have been scanned before being locked.
                if (locked.isNotEmpty()) {
                    purgeLockedPhotos(locked)
                }

                val alreadyScanned = lock.withLock { HashSet(scannedPhotoKeys) }
                val todo = allAssets.filter { it.localId !in locked && it.localId !in alreadyScanned }
                _state.value = _state.value.copy(scannedCount = 0, totalCount = todo.size)

                if (todo.isEmpty()) {
                    _state.value = _state.value.copy(isScanning = false)
                    return@launch
                }

                val labeler = ImageLabeling.getClient(
                    ImageLabelerOptions.Builder().setConfidenceThreshold(PET_CONFIDENCE).build(),
                )
                var processed = 0
                var newFaces = 0
                try {
                    for (asset in todo) {
                        if (!isActive) break
                        val found = detectInAsset(asset, labeler)
                        processed += 1
                        lock.withLock {
                            scannedPhotoKeys += asset.localId
                            if (found.isNotEmpty()) {
                                detectedFaces.addAll(found)
                                newFaces += found.size
                            }
                            if (processed % 15 == 0 || processed == todo.size) {
                                reclusterLocked()
                            }
                            if (processed % 40 == 0) {
                                saveFacesLocked()
                                saveScannedLocked()
                            }
                        }
                        _state.value = _state.value.copy(scannedCount = processed, totalCount = todo.size)
                    }
                } finally {
                    labeler.close()
                    lock.withLock {
                        saveFacesLocked()
                        saveScannedLocked()
                        reclusterLocked()
                    }
                }
                AppLog.info("People & Pets: scanned $processed local photos, found $newFaces faces/pets")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                AppLog.warn("People & Pets: scan failed: ${e.message}")
                _state.value = _state.value.copy(error = "Couldn't finish scanning photos. Try again.")
            } finally {
                _state.value = _state.value.copy(isScanning = false)
            }
        }
    }

    fun stopScanning() {
        scanJob?.cancel()
        scanJob = null
        _state.value = _state.value.copy(isScanning = false)
    }

    fun rename(clusterId: String, name: String) {
        scope.launch {
            ensureLoaded()
            lock.withLock {
                val trimmed = name.trim()
                if (trimmed.isEmpty()) overrides.namesByCluster.remove(clusterId)
                else overrides.namesByCluster[clusterId] = trimmed
                saveOverridesLocked()
                reclusterLocked()
            }
        }
    }

    fun setHidden(clusterId: String, hidden: Boolean) {
        scope.launch {
            ensureLoaded()
            lock.withLock {
                if (hidden) overrides.hiddenClusters += clusterId
                else overrides.hiddenClusters -= clusterId
                saveOverridesLocked()
                reclusterLocked()
            }
        }
    }

    fun merge(sourceId: String, intoTargetId: String) {
        if (sourceId == intoTargetId) return
        scope.launch {
            ensureLoaded()
            lock.withLock {
                val current = _state.value.clusters
                val src = current.firstOrNull { it.id == sourceId } ?: return@withLock
                val dst = current.firstOrNull { it.id == intoTargetId } ?: return@withLock
                overrides.merge(
                    sourceClusterId = sourceId,
                    intoTargetClusterId = intoTargetId,
                    targetFaceIds = dst.faceIds,
                    sourceFaceIds = src.faceIds,
                )
                saveOverridesLocked()
                reclusterLocked()
            }
        }
    }

    fun splitPhoto(photoKey: String, fromClusterId: String) {
        scope.launch {
            ensureLoaded()
            lock.withLock {
                val cluster = _state.value.clusters.firstOrNull { it.id == fromClusterId } ?: return@withLock
                val clusterFaceSet = cluster.faceIds.toHashSet()
                val matching = detectedFaces.filter { it.photoKey == photoKey && it.faceId in clusterFaceSet }
                if (matching.isEmpty()) return@withLock
                val newId = "person-${UUID.randomUUID().toString().take(8)}"
                for (face in matching) {
                    overrides.removeFace(face.faceId, newClusterId = newId)
                }
                saveOverridesLocked()
                reclusterLocked()
            }
        }
    }

    fun setCover(clusterId: String, photoKey: String) {
        scope.launch {
            ensureLoaded()
            lock.withLock {
                val cluster = _state.value.clusters.firstOrNull { it.id == clusterId } ?: return@withLock
                val clusterFaceSet = cluster.faceIds.toHashSet()
                val face = detectedFaces.firstOrNull { it.photoKey == photoKey && it.faceId in clusterFaceSet }
                    ?: return@withLock
                overrides.setCover(clusterId, face.faceId)
                saveOverridesLocked()
                reclusterLocked()
            }
        }
    }

    /** Resolves the cover photo key for [cluster] (respecting `coverFaceId`). */
    fun coverPhotoKey(cluster: PersonCluster): String? {
        val coverFace = cluster.coverFaceId
        if (coverFace != null) {
            val match = detectedFaces.firstOrNull { it.faceId == coverFace }
            if (match != null) return match.photoKey
        }
        return cluster.photoKeys.firstOrNull()
    }

    /** Immediately removes locked photos from face clusters and disk caches so locked items never leak. */
    fun purgeLockedPhotos(localIds: Set<String>) {
        if (localIds.isEmpty()) return
        scope.launch {
            ensureLoaded()
            lock.withLock {
                val beforeFaces = detectedFaces.size
                val removedFaceIds = HashSet<String>()
                detectedFaces.removeAll { face ->
                    val remove = face.photoKey in localIds
                    if (remove) removedFaceIds += face.faceId
                    remove
                }
                val scannedChanged = scannedPhotoKeys.removeAll(localIds)
                if (detectedFaces.size != beforeFaces || scannedChanged) {
                    removedFaceIds.forEach { overrides.forcedClusterByFace.remove(it) }
                    saveFacesLocked()
                    saveOverridesLocked()
                    saveScannedLocked()
                    reclusterLocked()
                }
            }
        }
    }

    /** Clears all in-memory and on-disk People & Pets data on Sign out and reset (AGENTS.md Rule 4). */
    fun reset() {
        stopScanning()
        scope.launch {
            lock.withLock {
                detectedFaces.clear()
                overrides = PeopleOverrides()
                scannedPhotoKeys.clear()
                loaded = true
                dir.deleteRecursively()
                dir.mkdirs()
                _state.value = PeopleUiState()
            }
        }
    }

    private suspend fun detectInAsset(
        asset: PhoneAsset,
        labeler: com.google.mlkit.vision.label.ImageLabeler,
    ): List<DetectedFace> = withContext(Dispatchers.IO) {
        val thumb = runCatching {
            appContext.contentResolver.loadThumbnail(photos.uri(asset), Size(THUMB_SIDE, THUMB_SIDE), null)
        }.getOrNull() ?: return@withContext emptyList()

        try {
            val results = ArrayList<DetectedFace>()
            // 1. Built-in Android FaceDetector requires even width and RGB_565 config.
            val evenW = (thumb.width and 1.inv()).coerceAtLeast(2)
            val evenH = thumb.height.coerceAtLeast(2)
            val rgb565 = Bitmap.createBitmap(evenW, evenH, Bitmap.Config.RGB_565)
            try {
                Canvas(rgb565).drawBitmap(thumb, 0f, 0f, null)
                val faces = arrayOfNulls<FaceDetector.Face>(MAX_FACES_PER_PHOTO)
                val count = FaceDetector(evenW, evenH, MAX_FACES_PER_PHOTO).findFaces(rgb565, faces)
                val mid = PointF()
                for (i in 0 until count) {
                    val f = faces[i] ?: continue
                    if (f.confidence() < FACE_CONFIDENCE) continue
                    f.getMidPoint(mid)
                    val eyeDist = f.eyesDistance().coerceAtLeast(12f)
                    val rect = Rect(
                        max(0, (mid.x - eyeDist * 1.4f).roundToInt()),
                        max(0, (mid.y - eyeDist * 1.3f).roundToInt()),
                        min(thumb.width, (mid.x + eyeDist * 1.4f).roundToInt()),
                        min(thumb.height, (mid.y + eyeDist * 1.8f).roundToInt()),
                    )
                    if (rect.width() < 16 || rect.height() < 16) continue
                    val emb = cropEmbedding(thumb, rect, isPet = false)
                    results += DetectedFace(
                        faceId = "${asset.localId}#f$i",
                        photoKey = asset.localId,
                        rawEmbedding = emb,
                    )
                }
            } finally {
                rgb565.recycle()
            }

            // 2. Built-in bundled ML Kit pet detection (zero extra dependencies) when a photo features a dog or cat.
            val labels = runCatching { labelBitmap(labeler, thumb) }.getOrDefault(emptyList())
            val petTag = labels.firstOrNull { it in PET_LABELS }
            if (petTag != null) {
                val centerRect = Rect(
                    thumb.width / 8,
                    thumb.height / 8,
                    (thumb.width * 7) / 8,
                    (thumb.height * 7) / 8,
                )
                val emb = cropEmbedding(thumb, centerRect, isPet = true)
                results += DetectedFace(
                    faceId = "${asset.localId}#pet-$petTag",
                    photoKey = asset.localId,
                    rawEmbedding = emb,
                )
            }
            results
        } finally {
            thumb.recycle()
        }
    }

    /**
     * Compact 50-dim L2-normalized spatial RGB crop descriptor with a human/pet domain marker
     * so pets never accidentally merge into human clusters.
     */
    private fun cropEmbedding(bitmap: Bitmap, rect: Rect, isPet: Boolean): FloatArray {
        val grid = 4
        val vec = FloatArray(grid * grid * 3 + 2)
        val w = rect.width().coerceAtLeast(1)
        val h = rect.height().coerceAtLeast(1)
        val cellW = max(1, w / grid)
        val cellH = max(1, h / grid)
        var idx = 0
        for (gy in 0 until grid) {
            for (gx in 0 until grid) {
                var rSum = 0f
                var gSum = 0f
                var bSum = 0f
                var n = 0
                val x0 = rect.left + gx * cellW
                val y0 = rect.top + gy * cellH
                val x1 = min(rect.right, x0 + cellW)
                val y1 = min(rect.bottom, y0 + cellH)
                val stepX = max(1, (x1 - x0) / 4)
                val stepY = max(1, (y1 - y0) / 4)
                var y = y0
                while (y < y1) {
                    var x = x0
                    while (x < x1) {
                        val px = bitmap.getPixel(x, y)
                        rSum += ((px shr 16) and 0xFF) / 255f
                        gSum += ((px shr 8) and 0xFF) / 255f
                        bSum += (px and 0xFF) / 255f
                        n++
                        x += stepX
                    }
                    y += stepY
                }
                val denom = max(1, n).toFloat()
                vec[idx++] = rSum / denom
                vec[idx++] = gSum / denom
                vec[idx++] = bSum / denom
            }
        }
        // Separate human and pet subspaces cleanly in cosine space.
        vec[idx++] = if (isPet) 0f else 1.5f
        vec[idx] = if (isPet) 1.5f else 0f
        return SemanticVector.normalize(vec)
    }

    private suspend fun labelBitmap(
        labeler: com.google.mlkit.vision.label.ImageLabeler,
        bitmap: Bitmap,
    ): List<String> = suspendCancellableCoroutine { cont ->
        labeler.process(InputImage.fromBitmap(bitmap, 0))
            .addOnSuccessListener { found ->
                cont.resume(found.map { it.text.lowercase(Locale.ROOT) })
            }
            .addOnFailureListener { cont.resumeWithException(it) }
    }

    private fun reclusterLocked() {
        val clustered = PeopleClustering.cluster(
            faces = detectedFaces,
            overrides = overrides,
            threshold = CLUSTER_THRESHOLD,
        )
        _state.value = _state.value.copy(clusters = clustered)
    }

    private fun loadFacesLocked(): MutableList<DetectedFace> = runCatching {
        if (!facesFile.exists()) return@runCatching mutableListOf()
        val arr = JSONArray(facesFile.readText())
        val out = ArrayList<DetectedFace>(arr.length())
        for (i in 0 until arr.length()) {
            val obj = arr.getJSONObject(i)
            val embArr = obj.getJSONArray("e")
            val emb = FloatArray(embArr.length()) { embArr.getDouble(it).toFloat() }
            out += DetectedFace(obj.getString("id"), obj.getString("k"), emb)
        }
        out
    }.getOrDefault(mutableListOf())

    private fun saveFacesLocked() {
        runCatching {
            val arr = JSONArray()
            for (f in detectedFaces) {
                val embArr = JSONArray()
                for (v in f.embedding) embArr.put(v.toDouble())
                arr.put(JSONObject().put("id", f.faceId).put("k", f.photoKey).put("e", embArr))
            }
            writeAtomic(facesFile, arr.toString())
        }
    }

    private fun loadOverridesLocked(): PeopleOverrides = runCatching {
        if (!overridesFile.exists()) return@runCatching PeopleOverrides()
        val root = JSONObject(overridesFile.readText())
        val forced = LinkedHashMap<String, String>()
        root.optJSONObject("forced")?.let { o -> o.keys().forEach { k -> forced[k] = o.getString(k) } }
        val names = LinkedHashMap<String, String>()
        root.optJSONObject("names")?.let { o -> o.keys().forEach { k -> names[k] = o.getString(k) } }
        val hidden = LinkedHashSet<String>()
        root.optJSONArray("hidden")?.let { a -> for (i in 0 until a.length()) hidden += a.getString(i) }
        val covers = LinkedHashMap<String, String>()
        root.optJSONObject("covers")?.let { o -> o.keys().forEach { k -> covers[k] = o.getString(k) } }
        PeopleOverrides(forced, names, hidden, covers)
    }.getOrDefault(PeopleOverrides())

    private fun saveOverridesLocked() {
        runCatching {
            val root = JSONObject()
                .put("forced", JSONObject(overrides.forcedClusterByFace as Map<*, *>))
                .put("names", JSONObject(overrides.namesByCluster as Map<*, *>))
                .put("hidden", JSONArray(overrides.hiddenClusters.toList()))
                .put("covers", JSONObject(overrides.coverFaceByCluster as Map<*, *>))
            writeAtomic(overridesFile, root.toString())
        }
    }

    private fun loadScannedLocked(): HashSet<String> = runCatching {
        if (!scannedFile.exists()) return@runCatching HashSet()
        val arr = JSONArray(scannedFile.readText())
        val out = HashSet<String>(arr.length())
        for (i in 0 until arr.length()) out += arr.getString(i)
        out
    }.getOrDefault(HashSet())

    private fun saveScannedLocked() {
        runCatching { writeAtomic(scannedFile, JSONArray(scannedPhotoKeys.toList()).toString()) }
    }

    private fun writeAtomic(target: File, content: String) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeText(content)
        tmp.renameTo(target)
    }

    private companion object {
        const val THUMB_SIDE = 480
        const val MAX_FACES_PER_PHOTO = 5
        const val FACE_CONFIDENCE = 0.45f
        const val PET_CONFIDENCE = 0.72f
        const val CLUSTER_THRESHOLD = 0.92f
        val PET_LABELS = setOf("dog", "cat", "puppy", "kitten", "pet")
    }
}
