package app.lelvo.data

import android.content.Context
import android.content.SharedPreferences
import app.lelvo.core.storage.S3Config
import app.lelvo.core.storage.S3Credentials
import app.lelvo.core.storage.S3Preset
import app.lelvo.core.storage.S3Signer
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL

data class S3UiState(
    val savedConfig: S3Config? = null,
    val isTesting: Boolean = false,
    val statusMessage: String? = null,
    val errorMessage: String? = null,
)

/**
 * Manages S3-compatible BYO cloud configuration (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO)
 * and live SigV4 connection testing on Android (Step 8, Plus).
 */
class S3ConnectionService(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences("s3_config", Context.MODE_PRIVATE)

    private val _state = MutableStateFlow(S3UiState(savedConfig = loadConfig()))
    val state: StateFlow<S3UiState> = _state.asStateFlow()

    val isConfigured: Boolean
        get() = _state.value.savedConfig != null && loadCredentials()?.isValid == true

    fun loadCredentials(): S3Credentials? {
        val ak = prefs.getString(KEY_ACCESS, null)?.takeIf { it.isNotBlank() } ?: return null
        val sk = prefs.getString(KEY_SECRET, null)?.takeIf { it.isNotBlank() } ?: return null
        return S3Credentials(ak, sk)
    }

    suspend fun testConnection(config: S3Config, credentials: S3Credentials): Boolean = withContext(Dispatchers.IO) {
        _state.value = _state.value.copy(errorMessage = null, statusMessage = null)
        if (!config.isValid) {
            _state.value = _state.value.copy(errorMessage = "Enter a valid HTTPS endpoint, bucket name, and region.")
            return@withContext false
        }
        if (!credentials.isValid) {
            _state.value = _state.value.copy(errorMessage = "Enter both Access Key ID and Secret Access Key.")
            return@withContext false
        }
        val url = config.objectUrl(
            key = "",
            query = listOf("list-type" to "2", "max-keys" to "1", "prefix" to config.cleanPrefix),
        )
        if (url == null) {
            _state.value = _state.value.copy(errorMessage = "Couldn't build the S3 bucket URL. Check the endpoint.")
            return@withContext false
        }

        _state.value = _state.value.copy(isTesting = true)
        try {
            val signed = S3Signer.sign(
                method = "GET",
                rawUrl = url,
                region = config.cleanRegion,
                credentials = credentials,
                payloadSha256 = S3Signer.EMPTY_PAYLOAD_SHA256,
            )
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 15_000
                readTimeout = 20_000
                for ((k, v) in signed) {
                    if (!k.equals("host", ignoreCase = true)) setRequestProperty(k, v)
                }
            }
            try {
                val code = conn.responseCode
                when (code) {
                    in 200..299 -> {
                        AppLog.info("S3: connection verified for ${config.preset.name}")
                        _state.value = _state.value.copy(
                            isTesting = false,
                            statusMessage = "Connected to ${config.preset.title} · ${config.cleanBucket}.",
                        )
                        true
                    }
                    401, 403 -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "Access denied. Check your Access Key ID, Secret Key, and bucket permissions.",
                        )
                        false
                    }
                    404 -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "Bucket not found. Check the bucket name and path-style setting.",
                        )
                        false
                    }
                    301, 400 -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "Endpoint or region mismatch (HTTP $code). Check your region.",
                        )
                        false
                    }
                    else -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "S3 server returned HTTP $code. Try again.",
                        )
                        false
                    }
                }
            } finally {
                conn.disconnect()
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            AppLog.warn("S3: connection test failed (${e.message})")
            _state.value = _state.value.copy(
                isTesting = false,
                errorMessage = "Couldn't reach the S3 endpoint. Check the URL and your connection.",
            )
            false
        }
    }

    fun save(config: S3Config, credentials: S3Credentials) {
        prefs.edit()
            .putString(KEY_PRESET, config.preset.name)
            .putString(KEY_ENDPOINT, config.cleanEndpoint)
            .putString(KEY_REGION, config.cleanRegion)
            .putString(KEY_BUCKET, config.cleanBucket)
            .putString(KEY_PREFIX, config.cleanPrefix)
            .putBoolean(KEY_PATH_STYLE, config.usePathStyle)
            .putString(KEY_ACCESS, credentials.accessKeyId.trim())
            .putString(KEY_SECRET, credentials.secretAccessKey.trim())
            .apply()
        _state.value = _state.value.copy(
            savedConfig = config,
            statusMessage = "${config.preset.title} saved securely.",
            errorMessage = null,
        )
    }

    fun clear() {
        prefs.edit().clear().apply()
        _state.value = S3UiState(statusMessage = "S3 configuration removed from this phone.")
    }

    private fun loadConfig(): S3Config? {
        val presetName = prefs.getString(KEY_PRESET, null) ?: return null
        val preset = runCatching { S3Preset.valueOf(presetName) }.getOrNull() ?: return null
        val endpoint = prefs.getString(KEY_ENDPOINT, null) ?: return null
        val region = prefs.getString(KEY_REGION, null) ?: preset.defaultRegion
        val bucket = prefs.getString(KEY_BUCKET, null) ?: return null
        val prefix = prefs.getString(KEY_PREFIX, "lelvo/") ?: "lelvo/"
        val pathStyle = prefs.getBoolean(KEY_PATH_STYLE, preset.defaultUsePathStyle)
        return S3Config(preset, endpoint, region, bucket, prefix, pathStyle)
    }

    companion object {
        private const val KEY_PRESET = "preset"
        private const val KEY_ENDPOINT = "endpoint"
        private const val KEY_REGION = "region"
        private const val KEY_BUCKET = "bucket"
        private const val KEY_PREFIX = "prefix"
        private const val KEY_PATH_STYLE = "pathStyle"
        private const val KEY_ACCESS = "accessKeyId"
        private const val KEY_SECRET = "secretAccessKey"
    }
}
