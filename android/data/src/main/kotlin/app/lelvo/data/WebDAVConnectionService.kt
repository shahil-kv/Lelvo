package app.lelvo.data

import android.content.Context
import android.content.SharedPreferences
import app.lelvo.core.storage.WebDAVConfig
import app.lelvo.core.storage.WebDAVCredentials
import app.lelvo.core.storage.WebDAVPreset
import app.lelvo.core.storage.WebDAVProvider
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL

data class WebDAVUiState(
    val savedConfig: WebDAVConfig? = null,
    val isTesting: Boolean = false,
    val statusMessage: String? = null,
    val errorMessage: String? = null,
)

/**
 * Manages personal server / NAS WebDAV configuration (Nextcloud, Synology, QNAP, Hetzner Storage Box, custom)
 * and live `PROPFIND Depth: 0` connection verification on Android.
 * Username and password stay strictly in Android Keystore (`SecretStore`), never SharedPreferences or logs.
 */
class WebDAVConnectionService(context: Context) {
    private val prefs: SharedPreferences =
        context.applicationContext.getSharedPreferences("webdav_config", Context.MODE_PRIVATE)
    private val secrets = SecretStore(context.applicationContext)

    private val _state = MutableStateFlow(WebDAVUiState(savedConfig = loadConfig()))
    val state: StateFlow<WebDAVUiState> = _state.asStateFlow()

    val isConfigured: Boolean
        get() = _state.value.savedConfig != null && loadCredentials()?.isValid == true

    fun provider(): WebDAVProvider? {
        val cfg = _state.value.savedConfig?.takeIf { it.isValid } ?: return null
        val creds = loadCredentials()?.takeIf { it.isValid } ?: return null
        return WebDAVProvider(cfg, creds)
    }

    fun clearMessages() {
        _state.value = _state.value.copy(statusMessage = null, errorMessage = null)
    }

    fun loadCredentials(): WebDAVCredentials? {
        val user = readSecret(SECRET_USER)
        val pass = readSecret(SECRET_PASS)
        if (user.isNullOrBlank() || pass.isNullOrEmpty()) return null
        return WebDAVCredentials(user, pass)
    }

    private fun readSecret(name: String): String? = when (val r = secrets.read(name)) {
        is SecretStore.Read.Found -> r.value.toString(Charsets.UTF_8).takeIf { it.isNotEmpty() }
        else -> null
    }

    suspend fun testConnection(config: WebDAVConfig, credentials: WebDAVCredentials): Boolean = withContext(Dispatchers.IO) {
        _state.value = _state.value.copy(errorMessage = null, statusMessage = null)
        if (!config.isValid) {
            _state.value = _state.value.copy(errorMessage = "Enter a valid server URL (for example https://cloud.example.com/).")
            return@withContext false
        }
        if (config.isPlainHttp) {
            _state.value = _state.value.copy(errorMessage = "Use https:// for your server address on Android (e.g. Nextcloud HTTPS, Synology HTTPS, or Tailscale HTTPS).")
            return@withContext false
        }
        if (!credentials.isValid) {
            _state.value = _state.value.copy(errorMessage = "Enter both username and password.")
            return@withContext false
        }
        if (_state.value.isTesting) return@withContext false

        _state.value = _state.value.copy(isTesting = true)
        try {
            val body = """<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>"""
                .toByteArray(Charsets.UTF_8)
            val conn = (URL(config.cleanServerURL).openConnection() as HttpURLConnection).apply {
                requestMethod = "PROPFIND"
                connectTimeout = 15_000
                readTimeout = 20_000
                doOutput = true
                setRequestProperty("Authorization", credentials.authorizationHeader)
                setRequestProperty("Depth", "0")
                setRequestProperty("Content-Type", "application/xml; charset=utf-8")
                setFixedLengthStreamingMode(body.size)
            }
            try {
                conn.outputStream.use { it.write(body) }
                val code = conn.responseCode
                when {
                    code in 200..299 || code == 207 -> {
                        AppLog.info("WebDAV: connection verified for ${config.preset.name}")
                        _state.value = _state.value.copy(
                            isTesting = false,
                            statusMessage = "Connected to ${config.displayHost}.",
                        )
                        true
                    }
                    code == 401 || code == 403 -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "Sign-in failed. Check your username, password, or App Password.",
                        )
                        false
                    }
                    code == 404 -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "WebDAV path not found (HTTP 404). Check the server URL.",
                        )
                        false
                    }
                    code == 405 -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "This URL doesn't accept WebDAV requests (HTTP 405). Check that WebDAV is enabled.",
                        )
                        false
                    }
                    else -> {
                        _state.value = _state.value.copy(
                            isTesting = false,
                            errorMessage = "Server returned HTTP $code. Check the URL and try again.",
                        )
                        false
                    }
                }
            } finally {
                conn.disconnect()
            }
        } catch (e: Exception) {
            if (e is CancellationException) throw e
            AppLog.warn("WebDAV: connection test failed (${e::class.simpleName})")
            _state.value = _state.value.copy(
                isTesting = false,
                errorMessage = "Couldn't reach the server. Check the URL, port, and your network.",
            )
            false
        }
    }

    fun save(config: WebDAVConfig, credentials: WebDAVCredentials) {
        secrets.write(SECRET_USER, credentials.cleanUsername.toByteArray(Charsets.UTF_8))
        secrets.write(SECRET_PASS, credentials.password.toByteArray(Charsets.UTF_8))
        prefs.edit()
            .putString(KEY_PRESET, config.preset.name)
            .putString(KEY_URL, config.cleanServerURL)
            .putString(KEY_FOLDER, config.cleanFolder)
            .apply()
        _state.value = _state.value.copy(
            savedConfig = config,
            statusMessage = "${config.displayHost} saved securely.",
            errorMessage = null,
        )
        AppLog.info("WebDAV: configuration saved (${config.preset.name})")
    }

    fun clear() {
        prefs.edit().clear().apply()
        secrets.delete(SECRET_USER)
        secrets.delete(SECRET_PASS)
        _state.value = WebDAVUiState(statusMessage = "Server configuration removed from this phone.")
        AppLog.info("WebDAV: configuration cleared")
    }

    private fun loadConfig(): WebDAVConfig? {
        val url = prefs.getString(KEY_URL, null) ?: return null
        val folder = prefs.getString(KEY_FOLDER, "Lelvo") ?: "Lelvo"
        val presetName = prefs.getString(KEY_PRESET, WebDAVPreset.Nextcloud.name)
        val preset = WebDAVPreset.entries.firstOrNull { it.name == presetName } ?: WebDAVPreset.Nextcloud
        return WebDAVConfig(preset, url, folder)
    }

    companion object {
        private const val KEY_PRESET = "preset"
        private const val KEY_URL = "url"
        private const val KEY_FOLDER = "folder"
        private const val SECRET_USER = "webdav_username"
        private const val SECRET_PASS = "webdav_password"
    }
}
