package app.lelvo.data

import android.content.Context
import android.graphics.Bitmap
import android.net.ConnectivityManager
import app.lelvo.core.search.SemanticModelSpec
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

/**
 * Interface for any on-device semantic search model runner (ONNX MobileCLIP2 today; swappable to any future
 * 2027+ model without touching the vector store, ranker, or UI).
 */
interface SemanticEmbeddingRunner {
    val modelId: String
    val dimensions: Int
    suspend fun encodeImage(bitmap: Bitmap): FloatArray
    suspend fun encodeText(query: String): FloatArray
}

sealed interface ModelDownloadState {
    data object NotInstalled : ModelDownloadState
    data class Downloading(val progress: Float) : ModelDownloadState
    data object Verifying : ModelDownloadState
    data object Ready : ModelDownloadState
    data class Failed(val message: String) : ModelDownloadState
}

/**
 * Manages on-demand download, SHA-256 verification, storage, and clean deletion of local ML models
 * hosted on GitHub Releases (`models-v1`). Shared by Step 6 (Semantic Search) and Step 10 (People & Pets).
 */
class SemanticModelManager(context: Context) {
    private val appContext = context.applicationContext
    private val modelsDir = File(appContext.noBackupFilesDir, "ml-models").apply { mkdirs() }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val activeJobs = ConcurrentHashMap<String, Job>()

    private val _states = MutableStateFlow<Map<String, ModelDownloadState>>(emptyMap())
    val states: StateFlow<Map<String, ModelDownloadState>> = _states.asStateFlow()

    fun localFile(spec: SemanticModelSpec): File = File(File(modelsDir, spec.id), spec.filename)

    fun isInstalled(spec: SemanticModelSpec): Boolean {
        val f = localFile(spec)
        return spec.expectedBytes > 0L && f.isFile && f.length() == spec.expectedBytes
    }

    fun state(spec: SemanticModelSpec): ModelDownloadState =
        _states.value[spec.id] ?: if (isInstalled(spec)) ModelDownloadState.Ready else ModelDownloadState.NotInstalled

    fun installedBytes(): Long = modelsDir.walkTopDown().filter { it.isFile }.sumOf { it.length() }

    /** Downloads [spec] on-demand (Wi-Fi by default unless [allowCellular] is true) with exact size + SHA-256 checks. */
    fun download(spec: SemanticModelSpec, allowCellular: Boolean = false) {
        if (activeJobs[spec.id]?.isActive == true) return
        if (spec.expectedBytes <= 0L || spec.sha256Hex.length != 64) {
            setState(spec.id, ModelDownloadState.Failed("This search model isn't available to download yet."))
            return
        }
        if (isInstalled(spec)) {
            setState(spec.id, ModelDownloadState.Ready)
            return
        }
        if (!allowCellular && isMetered()) {
            setState(spec.id, ModelDownloadState.Failed("Connect to Wi-Fi to download the search model."))
            return
        }
        setState(spec.id, ModelDownloadState.Downloading(0f))

        lateinit var job: Job
        job = scope.launch {
            val dest = localFile(spec)
            dest.parentFile?.mkdirs()
            val tmp = File(dest.parentFile, ".${spec.filename}.download")
            try {
                val conn = (URL(spec.downloadUrl).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 20_000
                    readTimeout = 30_000
                    instanceFollowRedirects = true
                }
                try {
                    if (conn.responseCode !in 200..299) {
                        throw IllegalStateException("Couldn't download the search model right now. Try again later.")
                    }
                    val expected = maxOf(spec.expectedBytes, conn.contentLengthLong, 1L)
                    val maxAllowedBytes = spec.expectedBytes + 1024L * 1024L
                    val digest = MessageDigest.getInstance("SHA-256")
                    val buffer = ByteArray(128 * 1024)
                    var written = 0L
                    var lastReport = 0L

                    conn.inputStream.use { input ->
                        FileOutputStream(tmp).use { output ->
                            while (isActive) {
                                val read = input.read(buffer)
                                if (read <= 0) break
                                written += read
                                if (written > maxAllowedBytes) {
                                    throw IllegalStateException("Model download size didn't match. Try downloading again on Wi-Fi.")
                                }
                                output.write(buffer, 0, read)
                                digest.update(buffer, 0, read)
                                val now = System.currentTimeMillis()
                                if (now - lastReport >= 150L) {
                                    lastReport = now
                                    setState(spec.id, ModelDownloadState.Downloading(minOf(0.99f, written.toFloat() / expected)))
                                }
                            }
                        }
                    }
                    if (!isActive) throw CancellationException()

                    setState(spec.id, ModelDownloadState.Verifying)
                    val shaHex = digest.digest().joinToString("") { "%02x".format(it) }
                    if (!spec.verifies(written, shaHex)) {
                        throw IllegalStateException("Model check failed. Try downloading again on Wi-Fi.")
                    }
                    if (dest.exists()) dest.delete()
                    if (!tmp.renameTo(dest)) {
                        tmp.copyTo(dest, overwrite = true)
                        tmp.delete()
                    }
                    setState(spec.id, ModelDownloadState.Ready)
                    AppLog.info("SemanticModelManager: installed ${spec.id} ($written bytes)")
                } finally {
                    conn.disconnect()
                }
            } catch (_: CancellationException) {
                tmp.delete()
                setState(spec.id, ModelDownloadState.NotInstalled)
            } catch (e: Exception) {
                tmp.delete()
                val msg = e.message ?: "Couldn't download the search model. Try again."
                setState(spec.id, ModelDownloadState.Failed(msg))
                AppLog.warn("SemanticModelManager: failed ${spec.id} ($msg)")
            } finally {
                activeJobs.remove(spec.id, job)
            }
        }
        activeJobs[spec.id] = job
    }

    fun cancelDownload(spec: SemanticModelSpec) {
        activeJobs.remove(spec.id)?.cancel()
        setState(spec.id, if (isInstalled(spec)) ModelDownloadState.Ready else ModelDownloadState.NotInstalled)
    }

    fun deleteModel(spec: SemanticModelSpec) {
        cancelDownload(spec)
        File(modelsDir, spec.id).deleteRecursively()
        setState(spec.id, ModelDownloadState.NotInstalled)
    }

    private fun isMetered(): Boolean =
        runCatching { appContext.getSystemService(ConnectivityManager::class.java)?.isActiveNetworkMetered == true }
            .getOrDefault(false)

    private fun setState(id: String, state: ModelDownloadState) {
        _states.value = _states.value + (id to state)
    }
}
