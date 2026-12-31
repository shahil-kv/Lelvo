package app.lelvo.core.storage

import java.net.URI
import java.util.Base64

/** Presets for common personal servers & NAS devices supporting WebDAV (RFC 4918). */
enum class WebDAVPreset(
    val title: String,
    val urlPlaceholder: String,
    val hint: String,
) {
    Nextcloud(
        title = "Nextcloud",
        urlPlaceholder = "https://cloud.example.com/remote.php/dav/files/username/",
        hint = "Use a Nextcloud App Password (Settings -> Security -> Devices & sessions).",
    ),
    Synology(
        title = "Synology NAS",
        urlPlaceholder = "https://nas.example.com:5006/",
        hint = "Enable WebDAV Server in DSM Package Center (HTTPS port 5006).",
    ),
    Qnap(
        title = "QNAP NAS",
        urlPlaceholder = "https://nas.example.com:5001/",
        hint = "Enable WebDAV under Control Panel -> Network & File Services -> Win/Mac/NFS/WebDAV.",
    ),
    Hetzner(
        title = "Hetzner Storage Box",
        urlPlaceholder = "https://u123456.your-storagebox.de/",
        hint = "Enable WebDAV in Hetzner Robot / Console for your Storage Box user.",
    ),
    Custom(
        title = "Custom server",
        urlPlaceholder = "https://files.example.com/webdav/",
        hint = "Works with any standard WebDAV server (OwnCloud, Caddy, Apache, rclone serve webdav).",
    ),
}

/** Non-secret WebDAV connection config. Username and password stay strictly in SecretStore. */
data class WebDAVConfig(
    val preset: WebDAVPreset,
    val serverURL: String,
    val folder: String = "Lelvo",
) {
    val cleanServerURL: String get() = serverURL.trim().trimEnd('/')
    val cleanFolder: String
        get() = folder.trim().trim('/').ifEmpty { "Lelvo" }

    val isValid: Boolean
        get() {
            val uri = runCatching { URI(cleanServerURL) }.getOrNull() ?: return false
            val scheme = uri.scheme?.lowercase() ?: return false
            return (scheme == "https" || scheme == "http") && !uri.host.isNullOrEmpty()
        }

    val isPlainHttp: Boolean
        get() = cleanServerURL.startsWith("http://", ignoreCase = true)

    val displayHost: String
        get() = runCatching { URI(cleanServerURL).host }.getOrNull()?.takeIf { it.isNotBlank() } ?: cleanServerURL

    /** Resolves a relative path inside the library folder cleanly without double slashes. */
    fun resolveUrl(relativePath: String = ""): String? {
        if (!isValid) return null
        val rel = relativePath.trim('/')
        val segments = (cleanFolder.split('/') + if (rel.isEmpty()) emptyList() else rel.split('/'))
            .filter { it.isNotEmpty() }
            .joinToString("/") { S3Signer.awsUriEncode(it) }
        return "$cleanServerURL/$segments"
    }
}

data class WebDAVCredentials(
    val username: String,
    val password: String,
) {
    val cleanUsername: String get() = username.trim()
    val isValid: Boolean get() = cleanUsername.isNotEmpty() && password.isNotEmpty()

    val authorizationHeader: String
        get() {
            val raw = "$cleanUsername:$password".toByteArray(Charsets.UTF_8)
            return "Basic " + Base64.getEncoder().encodeToString(raw)
        }
}

/**
 * Parses common S3 / Cloudflare R2 / Backblaze B2 / AWS credential blocks pasted from a clipboard
 * so users never have to manually type 64-character keys on a phone. Mirrors Swift `S3ClipboardParser`.
 */
object S3ClipboardParser {
    data class Parsed(
        val preset: S3Preset? = null,
        val endpoint: String? = null,
        val bucket: String? = null,
        val region: String? = null,
        val accessKeyId: String? = null,
        val secretAccessKey: String? = null,
    ) {
        val hasAnyField: Boolean
            get() = endpoint != null || bucket != null || region != null ||
                accessKeyId != null || secretAccessKey != null
    }

    fun parse(raw: String): Parsed {
        val text = raw.trim()
        if (text.isEmpty()) return Parsed()

        var preset: S3Preset? = null
        var endpoint: String? = null
        var bucket: String? = null
        var region: String? = null
        var accessKeyId: String? = null
        var secretAccessKey: String? = null

        val lines = text.lines().map { it.trim() }.filter { it.isNotEmpty() }
        for (line in lines) {
            val lower = line.lowercase()
            val value = extractValue(line)

            if (endpoint == null) {
                val url = extractUrl(line)
                if (url != null) {
                    endpoint = url.trimEnd('/')
                    preset = inferPreset(endpoint) ?: preset
                    continue
                }
            }

            if (value == null) continue

            // Check secret key BEFORE access key because "Secret Access Key" contains "access key".
            when {
                secretAccessKey == null && (
                    lower.contains("secret_access_key") ||
                        lower.contains("secret access key") ||
                        lower.contains("applicationkey") ||
                        lower.contains("secret key")
                    ) -> secretAccessKey = value

                accessKeyId == null && !lower.contains("secret") && (
                    lower.contains("access_key_id") ||
                        lower.contains("access key id") ||
                        lower.contains("keyid") ||
                        lower.contains("access key")
                    ) -> accessKeyId = value

                bucket == null && lower.contains("bucket") -> bucket = value

                region == null && lower.contains("region") -> region = value

                endpoint == null && lower.contains("endpoint") -> {
                    endpoint = value.trimEnd('/')
                    preset = inferPreset(endpoint) ?: preset
                }
            }
        }

        // Handle single pasted token (bare URL or bare key).
        if (lines.size == 1 && endpoint == null && accessKeyId == null && secretAccessKey == null) {
            val single = lines.first()
            if (single.startsWith("https://", ignoreCase = true) || single.startsWith("http://", ignoreCase = true)) {
                endpoint = single.trimEnd('/')
                preset = inferPreset(endpoint)
            } else if (single.length in 16..40 && single.all { it.isLetterOrDigit() || it == '_' || it == '-' }) {
                accessKeyId = single
            }
        }

        return Parsed(
            preset = preset,
            endpoint = endpoint,
            bucket = bucket,
            region = region,
            accessKeyId = accessKeyId,
            secretAccessKey = secretAccessKey,
        )
    }

    private fun extractValue(line: String): String? {
        val idx = line.indexOfAny(charArrayOf('=', ':'))
        if (idx < 0 || idx + 1 >= line.length) return null
        val after = line.substring(idx + 1).trim().trim('"', '\'', '`', ',')
        return after.takeIf { it.isNotEmpty() }
    }

    private fun extractUrl(line: String): String? {
        val match = Regex("https?://[^\\s\"'<>]+", RegexOption.IGNORE_CASE).find(line) ?: return null
        return match.value.trimEnd(',', ';', ')')
    }

    private fun inferPreset(endpoint: String?): S3Preset? {
        val lower = endpoint?.lowercase() ?: return null
        return when {
            lower.contains("r2.cloudflarestorage.com") -> S3Preset.CloudflareR2
            lower.contains("backblazeb2.com") -> S3Preset.BackblazeB2
            lower.contains("amazonaws.com") -> S3Preset.AwsS3
            lower.contains("wasabisys.com") -> S3Preset.Wasabi
            else -> null
        }
    }
}
