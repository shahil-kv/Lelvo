package app.lelvo.data

import android.content.Context
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.util.Size
import app.lelvo.core.search.SemanticIndexingPolicy
import app.lelvo.core.search.SemanticMatch
import app.lelvo.core.search.SemanticModelSpec
import app.lelvo.core.search.SemanticVector
import app.lelvo.core.search.SemanticVectorIndex
import app.lelvo.core.support.AppLog
import app.lelvo.data.index.LibraryStore
import app.lelvo.data.media.PhotoAccess
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Coordinates Step 6 on-device semantic indexing and vector search on Android.
 * Mirrors `Shared/Services/Plus/SemanticSearchService.swift`:
 * - Strictly local device photos only (MediaStore): NEVER downloads Telegram or Drive files for ML
 *   (Telegram API 1.5 & Google Limited Use compliance).
 * - Excludes Locked Folder items.
 * - Enforces [SemanticIndexingPolicy] (pauses during active uploads, warm thermal states, Battery Saver, or charging-only).
 * - Model-swappable: any [SemanticEmbeddingRunner] plugs in cleanly without touching storage, ranker, or UI.
 */
class SemanticSearchService(
    context: Context,
    private val store: LibraryStore,
    private val plus: PlusStore,
    val models: SemanticModelManager = SemanticModelManager(context),
) {
    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Mutex()
    @Volatile private var runner: SemanticEmbeddingRunner? = null
    @Volatile private var cachedModelId: String? = null
    @Volatile private var cachedIndex: SemanticVectorIndex? = null
    @Volatile private var indexingJob: Job? = null

    private val _progress = MutableStateFlow(0 to 0)
    val progress: StateFlow<Pair<Int, Int>> = _progress.asStateFlow()

    val isReady: Boolean get() = runner != null
    val activeModelId: String? get() = runner?.modelId

    suspend fun setRunner(newRunner: SemanticEmbeddingRunner?) {
        stopIndexing()
        lock.withLock {
            runner = newRunner
            cachedModelId = null
            cachedIndex = null
        }
        val id = newRunner?.modelId ?: return
        withContext(Dispatchers.IO) {
            store.pruneEmbeddings(setOf(id))
            reloadIndex()
        }
    }

    suspend fun reloadIndex() = withContext(Dispatchers.IO) {
        val active = runner ?: return@withContext
        val rows = store.embeddings(active.modelId)
        val entries = rows.mapNotNull { row ->
            val vec = SemanticVector.decodeFloat16(row.vector)
            if (vec.size == active.dimensions) SemanticVectorIndex.Entry(row.key, vec) else null
        }
        val built = SemanticVectorIndex(active.dimensions, entries)
        lock.withLock {
            cachedModelId = active.modelId
            cachedIndex = built
        }
    }

    /** Runs semantic cosine search against the local vector index (returns empty if no model is installed). */
    suspend fun search(query: String, minScore: Float = 0.22f, limit: Int = 200): List<SemanticMatch> {
        if (!plus.isPlus.value) return emptyList()
        val active = runner ?: return emptyList()
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()

        if (cachedModelId != active.modelId || cachedIndex == null) {
            reloadIndex()
        }
        val index = cachedIndex ?: return emptyList()
        if (index.count == 0) return emptyList()

        val queryVec = runCatching { active.encodeText(trimmed) }.getOrNull() ?: return emptyList()
        return withContext(Dispatchers.Default) {
            index.search(queryVec, minScore = minScore, limit = limit)
        }
    }

    /**
     * Indexes local-only MediaStore photos in the background while [SemanticIndexingPolicy] permits.
     * Excludes both synced and pending Locked Folder photos and never downloads cloud media.
     */
    fun indexInBackground(
        photos: PhotoAccess,
        pendingLockedIds: () -> Set<String>,
        isUploading: () -> Boolean,
        chargingOnly: Boolean = false,
    ) {
        if (runner == null || indexingJob?.isActive == true) return
        indexingJob = scope.launch {
            try {
                runIndexPass(photos, pendingLockedIds, isUploading, chargingOnly)
            } finally {
                indexingJob = null
            }
        }
    }

    fun stopIndexing() {
        indexingJob?.cancel()
        indexingJob = null
    }

    /** Deletes a downloaded model and its stored Room embeddings, freeing both disk and RAM. */
    suspend fun deleteModel(spec: SemanticModelSpec) {
        stopIndexing()
        models.deleteModel(spec)
        withContext(Dispatchers.IO) {
            runCatching { store.deleteEmbeddingsForModel(spec.id) }
        }
        trimMemory()
    }

    fun canRunBackgroundIndexing(isUploading: Boolean, chargingOnly: Boolean): Boolean {
        val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val bm = appContext.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        val isBatterySaver = pm?.isPowerSaveMode == true
        val isThermalThrottled = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            (pm?.currentThermalStatus ?: PowerManager.THERMAL_STATUS_NONE) >= PowerManager.THERMAL_STATUS_MODERATE
        val isCharging = bm?.isCharging == true
        return SemanticIndexingPolicy.shouldRun(
            isPlus = plus.isPlus.value,
            modelReady = isReady,
            isUploading = isUploading,
            isThermalThrottled = isThermalThrottled,
            isBatterySaver = isBatterySaver,
            chargingOnly = chargingOnly,
            isCharging = isCharging,
        )
    }

    fun trimMemory() {
        cachedIndex = null
        cachedModelId = null
    }

    /** Stops indexing and clears cached matrix & progress (called on sign-out / reset). */
    fun reset() {
        stopIndexing()
        trimMemory()
        _progress.value = 0 to 0
    }

    private suspend fun runIndexPass(
        photos: PhotoAccess,
        pendingLockedIds: () -> Set<String>,
        isUploading: () -> Boolean,
        chargingOnly: Boolean,
    ) {
        val active = runner ?: return
        val locked = withContext(Dispatchers.IO) {
            runCatching { store.lockedLocalIds() }.getOrDefault(emptySet()) + pendingLockedIds()
        }
        val assets = withContext(Dispatchers.IO) {
            photos.assets().filter { !it.isVideo && it.localId !in locked }
        }
        val existing = withContext(Dispatchers.IO) {
            runCatching { store.embeddingStamps(active.modelId) }.getOrDefault(emptyMap())
        }
        val todo = assets.filter { existing[it.localId] != "p${it.modifiedAt ?: 0L}" }
        val total = assets.size
        val initialIndexed = total - todo.size
        _progress.value = initialIndexed to total
        if (todo.isEmpty()) return

        var done = 0
        var lastReloadMs = System.currentTimeMillis()
        for (asset in todo) {
            if (!kotlinx.coroutines.currentCoroutineContext().isActive) break
            if (!canRunBackgroundIndexing(isUploading(), chargingOnly)) break
            val bitmap = withContext(Dispatchers.IO) {
                runCatching { appContext.contentResolver.loadThumbnail(photos.uri(asset), Size(256, 256), null) }.getOrNull()
            } ?: continue
            val vec = try {
                active.encodeImage(bitmap)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                null
            } finally {
                bitmap.recycle()
            } ?: continue
            if (vec.size != active.dimensions) continue
            val encoded = SemanticVector.encodeFloat16(SemanticVector.normalize(vec))
            withContext(Dispatchers.IO) {
                runCatching {
                    store.setEmbedding(
                        key = asset.localId,
                        modelId = active.modelId,
                        dims = active.dimensions,
                        stamp = "p${asset.modifiedAt ?: 0L}",
                        vector = encoded,
                    )
                }
            }
            done++
            _progress.value = (initialIndexed + done) to total
            val now = System.currentTimeMillis()
            if (now - lastReloadMs >= 20_000L) {
                lastReloadMs = now
                reloadIndex()
            }
            val bm = appContext.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
            if (bm?.isCharging != true) delay(60L)
        }
        if (done > 0) {
            reloadIndex()
            AppLog.info("SemanticSearch: indexed $done local photos with ${active.modelId}")
        }
    }
}
