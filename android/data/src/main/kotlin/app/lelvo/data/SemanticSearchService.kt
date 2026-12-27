package app.lelvo.data

import android.content.Context
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import app.lelvo.core.search.SemanticIndexingPolicy
import app.lelvo.core.search.SemanticMatch
import app.lelvo.core.search.SemanticVector
import app.lelvo.core.search.SemanticVectorIndex
import app.lelvo.data.index.LibraryStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Coordinates Step 6 on-device AI semantic indexing and vector search on Android.
 * Mirrors `Shared/Services/Plus/SemanticSearchService.swift`:
 * - Strictly local device photos only (MediaStore): NEVER downloads Telegram or Drive files for ML
 *   (Telegram API 1.5 & Google Limited Use compliance).
 * - Excludes Locked Folder items.
 * - Enforces [SemanticIndexingPolicy] (pauses during active uploads, Power Save mode, or charging-only).
 * - Model-swappable: any [SemanticEmbeddingRunner] (e.g. ONNX MobileCLIP2 or a 2027 model) plugs in cleanly.
 */
class SemanticSearchService(
    context: Context,
    private val store: LibraryStore,
    private val plus: PlusStore,
    val models: SemanticModelManager = SemanticModelManager(context),
) {
    private val appContext = context.applicationContext
    private val lock = Mutex()
    @Volatile private var runner: SemanticEmbeddingRunner? = null
    @Volatile private var cachedModelId: String? = null
    @Volatile private var cachedIndex: SemanticVectorIndex? = null

    val isReady: Boolean get() = runner != null
    val activeModelId: String? get() = runner?.modelId

    suspend fun setRunner(newRunner: SemanticEmbeddingRunner?) {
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
}
