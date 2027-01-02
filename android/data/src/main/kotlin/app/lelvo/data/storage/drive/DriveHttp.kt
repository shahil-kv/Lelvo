package app.lelvo.data.storage.drive

import app.lelvo.core.format.DriveFormat
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StorageRetry
import app.lelvo.core.support.AppLog
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.time.Instant
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import kotlin.coroutines.coroutineContext
import kotlin.math.roundToLong
import kotlin.random.Random

/** Quota and server clock returned by `GET /drive/v3/about`. */
data class DriveAbout(
    val displayName: String,
    val limitBytes: Long?,
    val usageBytes: Long?,
    val serverTime: Instant?,
) {
    val freeBytes: Long?
        get() = limitBytes?.let { (it - (usageBytes ?: 0L)).coerceAtLeast(0L) }
}

/** Metadata of one Drive file or folder. */
data class DriveFileMeta(
    val id: String,
    val name: String,
    val size: Long?,
    val sha256Checksum: String?,
    val description: String?,
    val createdTime: Instant?,
    val modifiedTime: Instant? = null,
    val trashed: Boolean = false,
    val appProperties: Map<String, String> = emptyMap(),
    val parents: List<String> = emptyList(),
)

/** One page from `GET /drive/v3/files`. */
data class DriveFilePage(
    val files: List<DriveFileMeta>,
    val nextPageToken: String?,
    val serverTime: Instant?,
)

/**
 * Persistence hook for resumable upload session URIs (valid for ~1 week on Drive).
 * Keeping the session URI lets a killed app resume from the last confirmed 8 MiB chunk.
 * Never log session URIs (`upload_id=...` grants upload access to that session).
 */
interface UploadSessionStore {
    fun load(key: String): String?
    fun save(key: String, sessionUri: String)
    fun clear(key: String)
}

class InMemoryUploadSessionStore : UploadSessionStore {
    private val map = mutableMapOf<String, String>()
    override fun load(key: String): String? = synchronized(map) { map[key] }
    override fun save(key: String, sessionUri: String) = synchronized(map) { map[key] = sessionUri }
    override fun clear(key: String) {
        synchronized(map) { map.remove(key) }
    }
}

/**
 * Small Google Drive REST API v3 client over [HttpURLConnection] (no Drive SDK, AGENTS.md rule 7; Debug-only until 3.9).
 *
 * Implements the endpoints and backoff rules in `docs/phase2/phase-3-drive.md` and `docs/CLOUD_FORMAT.md` §10:
 * - 403 rate limits (`userRateLimitExceeded` / `rateLimitExceeded`), 429, 5xx, network errors:
 *   exponential backoff `min(2^n + jitter, 64 s)` via [StorageRetry].
 * - 750 GB/day upload cap (`dailyLimitExceeded` / `userUploadLimitExceeded` / `uploadLimitExceeded`): throws
 *   [StorageError.RateLimited] with 24 h (`86_400` s) immediately so backups pause for 24 h.
 * - `storageQuotaExceeded` / `quotaExceeded`: throws [StorageError.QuotaExceeded] immediately (keep local photos).
 * - `400 invalid_grant` / permission revoked: throws [StorageError.AuthRevoked] (stops the run).
 * - 401: refreshes the token once via [DriveAuth.accessToken] (`forceRefresh = true`) and retries.
 * - Chunk failures (network drop, 5xx, rate limit): probes the session (`Content-Range: bytes *&#47;N`) and continues
 *   from what Drive actually received; never resends a stale range.
 * - `deleteFile`: treats HTTP 404 as already deleted (idempotent).
 */
class DriveHttp(
    private val auth: DriveAuth,
    private val apiBaseUrl: String = DEFAULT_BASE_URL,
    private val uploadBaseUrl: String = DEFAULT_BASE_URL,
    private val chunkSizeBytes: Int = DEFAULT_CHUNK_SIZE_BYTES,
    private val maxRetries: Int = DEFAULT_MAX_RETRIES,
    private val connectTimeoutMs: Int = 15_000,
    private val readTimeoutMs: Int = 60_000,
    private val jitterProvider: () -> Double = { Random.nextDouble(0.0, 1.0) },
    private val sleeper: suspend (Long) -> Unit = { ms -> delay(ms) },
) {
    private val idPoolLock = Any()
    private val idPool = ArrayDeque<String>()

    init {
        require(chunkSizeBytes > 0) { "chunkSizeBytes must be positive" }
    }

    suspend fun about(): DriveAbout {
        val url = "$apiBaseUrl/drive/v3/about?fields=${enc("user(displayName,emailAddress),storageQuota(limit,usage)")}"
        val resp = executeWithRetry("GET", url)
        val root = parseJsonObject(resp.body)
        val user = root["user"] as? JsonObject
        val displayName = (user?.get("displayName") as? JsonPrimitive)?.content?.takeIf { it.isNotBlank() }
            ?: (user?.get("emailAddress") as? JsonPrimitive)?.content?.takeIf { it.isNotBlank() }
            ?: "Google Drive"
        val quota = root["storageQuota"] as? JsonObject
        val limit = (quota?.get("limit") as? JsonPrimitive)?.content?.toLongOrNull()
        val usage = (quota?.get("usage") as? JsonPrimitive)?.content?.toLongOrNull()
        return DriveAbout(
            displayName = displayName,
            limitBytes = limit,
            usageBytes = usage,
            serverTime = parseHttpDate(resp.dateHeader),
        )
    }

    suspend fun serverTime(): Instant? {
        val url = "$apiBaseUrl/drive/v3/about?fields=kind"
        val resp = executeWithRetry("GET", url)
        return parseHttpDate(resp.dateHeader)
    }

    /** Creates a folder in [parentId] (My Drive root when null) with optional hidden [appProperties] and [colorRgb]. */
    suspend fun createFolder(
        name: String,
        parentId: String? = null,
        appProperties: Map<String, String> = emptyMap(),
        colorRgb: String? = null,
    ): DriveFileMeta {
        val url = "$apiBaseUrl/drive/v3/files?fields=${enc(FILE_FIELDS)}"
        // The id is ours before the create: when the answer is lost (network drop) and the create is sent again, Drive
        // refuses the second one instead of making a duplicate folder (rclone: duplicate folders on Drive), and the
        // folder the first one made is looked up by that id. Same as iOS `DriveClient.createFolder`.
        val id = nextFileId()
        val fields = linkedMapOf<String, JsonElement>(
            "id" to JsonPrimitive(id),
            "name" to JsonPrimitive(name),
            "mimeType" to JsonPrimitive(FOLDER_MIME),
        )
        if (parentId != null) {
            fields["parents"] = JsonArray(listOf(JsonPrimitive(parentId)))
        }
        if (appProperties.isNotEmpty()) {
            fields["appProperties"] = JsonObject(appProperties.mapValues { JsonPrimitive(it.value) })
        }
        if (!colorRgb.isNullOrBlank()) {
            fields["folderColorRgb"] = JsonPrimitive(colorRgb)
        }
        val body = JsonObject(fields).toString().toByteArray(Charsets.UTF_8)
        val resp = try {
            executeWithRetry("POST", url, contentType = JSON_CONTENT_TYPE, body = body)
        } catch (e: StorageError.Refused) {
            return getFileMeta(id) ?: throw e
        }
        return parseFileMeta(parseJsonObject(resp.body))
    }

    /** One file id from Drive for a create that may have to be sent twice. */
    suspend fun generateId(): String {
        val url = "$apiBaseUrl/drive/v3/files/generateIds?count=1&space=drive&type=files"
        val resp = executeWithRetry("GET", url)
        val ids = parseJsonObject(resp.body)["ids"] as? JsonArray
        return (ids?.firstOrNull() as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
            ?: throw StorageError.TransientServerError
    }

    /** Reserves a batch of Drive file ids so multipart uploads stay 1-RTT while retries never create untracked copies. */
    private suspend fun nextFileId(): String {
        synchronized(idPoolLock) { idPool.removeFirstOrNull() }?.let { return it }
        val url = "$apiBaseUrl/drive/v3/files/generateIds?count=50&space=drive&type=files"
        val resp = executeWithRetry("GET", url)
        val ids = (parseJsonObject(resp.body)["ids"] as? JsonArray)
            ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull?.takeIf(String::isNotBlank) }
            .orEmpty()
        if (ids.isEmpty()) throw StorageError.TransientServerError
        synchronized(idPoolLock) {
            for (i in 1 until ids.size) idPool.addLast(ids[i])
        }
        return ids[0]
    }

    /** The same pause the retries use, so tests see every wait. */
    internal suspend fun pause(ms: Long) = sleeper(ms)

    /** Renames a file or folder in Drive without touching its hidden `appProperties` (§10.1). */
    suspend fun renameFile(fileId: String, newName: String) {
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}?fields=id"
        val body = JsonObject(mapOf("name" to JsonPrimitive(newName))).toString().toByteArray(Charsets.UTF_8)
        // Use POST + X-HTTP-Method-Override: PATCH because JVM HttpURLConnection rejects "PATCH" directly.
        executeWithRetry(
            method = "POST",
            url = url,
            contentType = JSON_CONTENT_TYPE,
            body = body,
            extraHeaders = mapOf("X-HTTP-Method-Override" to "PATCH"),
        )
    }

    /** Moves a file or folder to Drive's trash, or back out of it. Google empties the trash after 30 days. */
    suspend fun setTrashed(fileId: String, trashed: Boolean) {
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}?fields=id"
        val body = JsonObject(mapOf("trashed" to JsonPrimitive(trashed))).toString().toByteArray(Charsets.UTF_8)
        executeWithRetry(
            method = "POST",
            url = url,
            contentType = JSON_CONTENT_TYPE,
            body = body,
            extraHeaders = mapOf("X-HTTP-Method-Override" to "PATCH"),
        )
    }

    /**
     * Grants public read-only access to one encrypted share ciphertext file created by Lelvo (`drive.file` scope).
     * Never called on library originals — only on isolated per-link encrypted share blobs and manifests.
     */
    suspend fun makeAnyoneReader(fileId: String) {
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}/permissions?fields=id"
        val body = JsonObject(
            mapOf("role" to JsonPrimitive("reader"), "type" to JsonPrimitive("anyone")),
        ).toString().toByteArray(Charsets.UTF_8)
        executeWithRetry(
            method = "POST",
            url = url,
            contentType = JSON_CONTENT_TYPE,
            body = body,
        )
    }

    /** Sets hidden tags on a file or folder; a null value removes that tag. Name, place and other tags stay. */
    suspend fun setAppProperties(fileId: String, properties: Map<String, String?>) {
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}?fields=id"
        val values = properties.mapValues { (_, v) -> if (v == null) JsonNull else JsonPrimitive(v) }
        val body = JsonObject(mapOf("appProperties" to JsonObject(values))).toString().toByteArray(Charsets.UTF_8)
        executeWithRetry(
            method = "POST",
            url = url,
            contentType = JSON_CONTENT_TYPE,
            body = body,
            extraHeaders = mapOf("X-HTTP-Method-Override" to "PATCH"),
        )
    }

    /**
     * Finds everything this app made with the hidden `appProperties` tag `key = value`, wherever the user moved it
     * and whatever it is named now (§10.1), ordered by `createdTime`. When [inTrash] is true, searches Drive's trash.
     */
    suspend fun findTagged(
        key: String,
        value: String,
        parentId: String? = null,
        inTrash: Boolean = false,
    ): List<DriveFileMeta> {
        val q = buildString {
            append("appProperties has { key='${quoted(key)}' and value='${quoted(value)}' } and trashed = $inTrash")
            if (parentId != null) {
                append(" and '${quoted(parentId)}' in parents")
            }
        }
        return searchAll(q)
    }

    /** Finds non-trashed files with [name] inside [folderId] (fallback for untagged `library.cg`, §10.1). */
    suspend fun findFilesByName(folderId: String, name: String): List<DriveFileMeta> {
        val q = "name = '${quoted(name)}' and '${quoted(folderId)}' in parents and trashed = false"
        return searchAll(q)
    }

    /** Finds header files in [folderId] matching either the hidden header tag or the legacy filename in one request. */
    suspend fun findHeaderFiles(folderId: String, name: String, tagKey: String, tagValue: String): List<DriveFileMeta> {
        val q = "(appProperties has { key='${quoted(tagKey)}' and value='${quoted(tagValue)}' } or name = '${quoted(name)}') and '${quoted(folderId)}' in parents and trashed = false"
        return searchAll(q)
    }

    private suspend fun searchAll(q: String): List<DriveFileMeta> {
        val out = ArrayList<DriveFileMeta>()
        var token: String? = null
        do {
            val url = buildString {
                append("$apiBaseUrl/drive/v3/files?q=").append(enc(q))
                append("&pageSize=100")
                append("&orderBy=createdTime")
                append("&spaces=drive")
                append("&fields=").append(enc(LIST_FIELDS))
                if (!token.isNullOrBlank()) {
                    append("&pageToken=").append(enc(token))
                }
            }
            val resp = executeWithRetry("GET", url)
            val root = parseJsonObject(resp.body)
            val files = (root["files"] as? JsonArray).orEmpty()
            for (el in files) {
                (el as? JsonObject)?.let { out += parseFileMeta(it) }
            }
            token = (root["nextPageToken"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
        } while (token != null)
        return out
    }

    /** Returns null when the file/folder is gone (404) or in Drive's trash. Throws on any other error. */
    suspend fun getFileMeta(fileId: String): DriveFileMeta? {
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}?fields=${enc(FILE_FIELDS)}"
        val resp = try {
            executeWithRetry("GET", url)
        } catch (_: StorageError.NotFound) {
            return null
        }
        val meta = parseFileMeta(parseJsonObject(resp.body))
        return if (meta.trashed) null else meta
    }

    /**
     * Size and checksum of every non-trashed file in [folderId], by id: a few calls for a whole library where asking
     * file by file takes one call each (EDGE_CASES F8). Captions aren't asked for: they can be 16 KB each.
     */
    suspend fun sizes(folderId: String): Map<String, Pair<Long?, String?>> {
        val out = HashMap<String, Pair<Long?, String?>>()
        var token: String? = null
        do {
            val url = buildString {
                append("$apiBaseUrl/drive/v3/files?q=").append(enc("'${quoted(folderId)}' in parents and trashed = false"))
                append("&pageSize=1000&spaces=drive&fields=").append(enc("nextPageToken,files(id,size,sha256Checksum)"))
                if (token != null) append("&pageToken=").append(enc(token))
            }
            val root = parseJsonObject(executeWithRetry("GET", url).body)
            for (f in (root["files"] as? JsonArray).orEmpty()) {
                val o = f as? JsonObject ?: continue
                val id = (o["id"] as? JsonPrimitive)?.contentOrNull ?: continue
                out[id] = (o["size"] as? JsonPrimitive)?.contentOrNull?.toLongOrNull() to
                    (o["sha256Checksum"] as? JsonPrimitive)?.contentOrNull?.lowercase()
            }
            token = (root["nextPageToken"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
        } while (token != null)
        return out
    }

    /** Where Drive's change list starts now (`changes.getStartPageToken`). */
    suspend fun startPageToken(): String {
        val root = parseJsonObject(executeWithRetry("GET", "$apiBaseUrl/drive/v3/changes/startPageToken?fields=startPageToken").body)
        return (root["startPageToken"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
            ?: throw StorageError.TransientServerError
    }

    /** One change to a file this app can see: gone for good ([removed]), or still there with its trash state and folders. */
    data class Change(val fileId: String, val removed: Boolean, val trashed: Boolean, val parents: List<String>)

    /**
     * Every change since [token] (`changes.list`, all pages) and the token to ask from next time. Throws
     * [StorageError.NotFound] or [StorageError.Refused] when Drive no longer knows the token.
     */
    suspend fun changes(token: String): Pair<List<Change>, String> {
        val out = ArrayList<Change>()
        var page = token
        while (true) {
            val url = buildString {
                append("$apiBaseUrl/drive/v3/changes?pageToken=").append(enc(page))
                append("&pageSize=1000&spaces=drive&includeRemoved=true&fields=")
                append(enc("nextPageToken,newStartPageToken,changes(fileId,removed,file(trashed,parents))"))
            }
            val root = parseJsonObject(executeWithRetry("GET", url).body)
            for (c in (root["changes"] as? JsonArray).orEmpty()) {
                val o = c as? JsonObject ?: continue
                val id = (o["fileId"] as? JsonPrimitive)?.contentOrNull ?: continue
                val file = o["file"] as? JsonObject
                out += Change(
                    fileId = id,
                    removed = (o["removed"] as? JsonPrimitive)?.booleanOrNull ?: false,
                    trashed = (file?.get("trashed") as? JsonPrimitive)?.booleanOrNull ?: false,
                    parents = (file?.get("parents") as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.contentOrNull },
                )
            }
            (root["newStartPageToken"] as? JsonPrimitive)?.contentOrNull?.let { return out to it }
            page = (root["nextPageToken"] as? JsonPrimitive)?.contentOrNull ?: throw StorageError.TransientServerError
        }
    }

    /** Paged listing of non-trashed files inside [folderId], oldest first (`orderBy=createdTime`, §10.5). */
    suspend fun listFiles(
        folderId: String,
        pageToken: String? = null,
        pageSize: Int = 1000,
        createdAfter: Instant? = null,
    ): DriveFilePage {
        val clamped = pageSize.coerceIn(1, 1000)
        val q = buildString {
            append("'${quoted(folderId)}' in parents and trashed = false")
            if (createdAfter != null) {
                append(" and createdTime > '${DateTimeFormatter.ISO_INSTANT.format(createdAfter)}'")
            }
        }
        val url = buildString {
            append("$apiBaseUrl/drive/v3/files?q=").append(enc(q))
            append("&pageSize=").append(clamped)
            append("&orderBy=createdTime")
            append("&spaces=drive")
            append("&fields=").append(enc(LIST_FIELDS))
            if (!pageToken.isNullOrBlank()) {
                append("&pageToken=").append(enc(pageToken))
            }
        }
        val resp = executeWithRetry("GET", url)
        val root = parseJsonObject(resp.body)
        val next = (root["nextPageToken"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
        val files = (root["files"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonObject)?.let(::parseFileMeta) }
        return DriveFilePage(
            files = files,
            nextPageToken = next,
            serverTime = parseHttpDate(resp.dateHeader),
        )
    }

    /** Ranged media read (`GET /drive/v3/files/{id}?alt=media` with `Range: bytes=start-end`). */
    suspend fun readRange(fileId: String, range: LongRange): ByteArray {
        require(range.first >= 0 && range.last >= range.first) { "Invalid byte range: $range" }
        val expectedLen = (range.last - range.first + 1L).toInt()
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}?alt=media"
        // A 200 means Drive ignored the range and sends the whole file: only [range] of it is kept (EDGE_CASES F7).
        val resp = executeWithRetry(
            method = "GET",
            url = url,
            extraHeaders = mapOf("Range" to "bytes=${range.first}-${range.last}"),
            keeping = range,
        )
        if (resp.body.size != expectedLen) throw StorageError.IntegrityMismatch
        return resp.body
    }

    /** Streams a full file to [to] atomically via a sibling `.part` file. */
    suspend fun downloadFile(fileId: String, to: File, progress: (Long) -> Unit = {}) {
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}?alt=media"
        to.parentFile?.mkdirs()
        val tmp = File(to.parentFile, "${to.name}.part")
        var attempt = 0
        var refreshedAuth = false
        while (true) {
            coroutineContext.ensureActive()
            val token = auth.accessToken(forceRefresh = refreshedAuth)
            val outcome = withContext(Dispatchers.IO) {
                try {
                    val conn = openConnection("GET", url, token)
                    try {
                        val code = conn.responseCode
                        if (code in 200..299) {
                            var written = 0L
                            conn.inputStream.use { input ->
                                tmp.outputStream().use { out ->
                                    val buf = ByteArray(64 * 1024)
                                    while (true) {
                                        coroutineContext.ensureActive()
                                        val n = input.read(buf)
                                        if (n < 0) break
                                        out.write(buf, 0, n)
                                        written += n
                                        progress(written)
                                    }
                                }
                            }
                            if (to.exists()) to.delete()
                            if (!tmp.renameTo(to)) {
                                tmp.copyTo(to, overwrite = true)
                                tmp.delete()
                            }
                            DownloadOutcome.Success
                        } else {
                            val errBody = readStream(conn.errorStream, conn.contentLengthLong)
                            DownloadOutcome.HttpFailure(code, errBody, conn.getHeaderField("Retry-After"))
                        }
                    } catch (t: Throwable) {
                        // Only tear down the socket on abort/error; clean EOF returns the TLS socket to the keep-alive pool.
                        conn.disconnect()
                        throw t
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: IOException) {
                    DownloadOutcome.NetworkFailure
                }
            }
            when (outcome) {
                DownloadOutcome.Success -> return
                DownloadOutcome.NetworkFailure -> {
                    tmp.delete()
                    attempt = retryOrThrow(StorageError.NetworkUnavailable, attempt)
                }
                is DownloadOutcome.HttpFailure -> {
                    tmp.delete()
                    if (outcome.code == 401 && !refreshedAuth) {
                        refreshedAuth = true
                        continue
                    }
                    val mapped = mapHttpError(outcome.code, outcome.body, outcome.retryAfter)
                    attempt = retryOrThrow(mapped, attempt)
                }
            }
        }
    }

    /** Idempotent real delete: HTTP 404 counts as already deleted. Never moves to Drive's trash (§10.7). */
    suspend fun deleteFile(fileId: String) {
        val url = "$apiBaseUrl/drive/v3/files/${enc(fileId)}"
        try {
            executeWithRetry("DELETE", url)
        } catch (_: StorageError.NotFound) {
            // Idempotent: already gone.
        }
    }

    /**
     * Resumable upload in [chunkSizeBytes] chunks (default 8 MiB).
     *
     * When [sessionKey] and [sessionStore] are provided, the session URI is saved right after initiation and
     * probed via `PUT` `Content-Range: bytes *&#47;<total>` on resume or after a transient interruption.
     * The [sessionKey] must identify the exact bytes (e.g. `<folderId>:<sha256>:<size>`).
     */
    suspend fun uploadResumable(
        folderId: String,
        name: String,
        description: String?,
        file: File,
        appProperties: Map<String, String> = emptyMap(),
        sessionKey: String? = null,
        sessionStore: UploadSessionStore? = null,
        progress: (Long) -> Unit = {},
    ): DriveFileMeta {
        val totalSize = file.length()
        // Small files (<= 5 MiB, fitting in one chunk) with no saved resumable session use single-request multipart
        // upload (Google Drive's recommended path for <= 5 MiB): halves HTTP round-trips and API calls.
        val hasSavedSession = sessionKey != null && sessionStore?.load(sessionKey) != null
        if (totalSize <= MULTIPART_LIMIT_BYTES && totalSize <= chunkSizeBytes && !hasSavedSession) {
            return uploadMultipart(folderId, name, description, file, totalSize, appProperties, progress)
        }
        var restarted = false

        while (true) {
            coroutineContext.ensureActive()
            var sessionUri = if (sessionKey != null && sessionStore != null) sessionStore.load(sessionKey) else null
            var offset = 0L

            if (sessionUri != null) {
                when (val probe = probeResumableSession(sessionUri, totalSize)) {
                    is ProbeResult.Completed -> {
                        if (sessionKey != null && sessionStore != null) sessionStore.clear(sessionKey)
                        progress(totalSize)
                        return probe.meta
                    }
                    is ProbeResult.ResumeAt -> {
                        offset = probe.offset.coerceIn(0L, totalSize)
                        progress(offset)
                    }
                    ProbeResult.Expired -> {
                        if (sessionKey != null && sessionStore != null) sessionStore.clear(sessionKey)
                        sessionUri = null
                    }
                }
            }

            if (sessionUri == null) {
                sessionUri = initiateResumableSession(folderId, name, description, appProperties, totalSize)
                if (sessionKey != null && sessionStore != null) {
                    sessionStore.save(sessionKey, sessionUri)
                }
                offset = 0L
            }

            try {
                val meta = uploadChunks(sessionUri, file, totalSize, offset, progress)
                if (sessionKey != null && sessionStore != null) sessionStore.clear(sessionKey)
                return meta
            } catch (_: SessionRestartRequired) {
                if (sessionKey != null && sessionStore != null) sessionStore.clear(sessionKey)
                if (restarted) throw StorageError.TransientServerError
                restarted = true
            }
        }
    }

    private suspend fun initiateResumableSession(
        folderId: String,
        name: String,
        description: String?,
        appProperties: Map<String, String>,
        totalSize: Long,
    ): String {
        val url = "$uploadBaseUrl/upload/drive/v3/files?uploadType=resumable&fields=${enc(FILE_FIELDS)}"
        val fields = linkedMapOf<String, JsonElement>(
            "name" to JsonPrimitive(name),
            "parents" to JsonArray(listOf(JsonPrimitive(folderId))),
        )
        if (description != null) {
            fields["description"] = JsonPrimitive(description)
        }
        if (appProperties.isNotEmpty()) {
            fields["appProperties"] = JsonObject(appProperties.mapValues { JsonPrimitive(it.value) })
        }
        val metaJson = JsonObject(fields).toString().toByteArray(Charsets.UTF_8)
        val resp = executeWithRetry(
            method = "POST",
            url = url,
            contentType = JSON_CONTENT_TYPE,
            body = metaJson,
            extraHeaders = mapOf(
                "X-Upload-Content-Type" to OCTET_STREAM,
                "X-Upload-Content-Length" to totalSize.toString(),
            ),
        )
        val location = resp.locationHeader?.takeIf { it.isNotBlank() && isAllowedSessionUri(it) }
            ?: throw StorageError.TransientServerError
        return location
    }

    private suspend fun uploadMultipart(
        folderId: String,
        name: String,
        description: String?,
        file: File,
        totalSize: Long,
        appProperties: Map<String, String>,
        progress: (Long) -> Unit,
    ): DriveFileMeta {
        // Reserve the file id up front so a retry after a lost response hits 409 Conflict instead of creating an orphan.
        val id = nextFileId()
        val url = "$uploadBaseUrl/upload/drive/v3/files?uploadType=multipart&fields=${enc(FILE_FIELDS)}"
        val fields = linkedMapOf<String, JsonElement>(
            "id" to JsonPrimitive(id),
            "name" to JsonPrimitive(name),
            "parents" to JsonArray(listOf(JsonPrimitive(folderId))),
        )
        if (description != null) fields["description"] = JsonPrimitive(description)
        if (appProperties.isNotEmpty()) {
            fields["appProperties"] = JsonObject(appProperties.mapValues { JsonPrimitive(it.value) })
        }
        val metaJson = JsonObject(fields).toString().toByteArray(Charsets.UTF_8)
        val fileBytes = file.readBytes()
        if (fileBytes.size.toLong() != totalSize) throw StorageError.IntegrityMismatch
        val boundary = "lelvo-${java.util.UUID.randomUUID().toString().replace("-", "")}"
        val out = java.io.ByteArrayOutputStream(metaJson.size + fileBytes.size + 256)
        out.write("--$boundary\r\nContent-Type: $JSON_CONTENT_TYPE\r\n\r\n".toByteArray(Charsets.UTF_8))
        out.write(metaJson)
        out.write("\r\n--$boundary\r\nContent-Type: $OCTET_STREAM\r\n\r\n".toByteArray(Charsets.UTF_8))
        out.write(fileBytes)
        out.write("\r\n--$boundary--\r\n".toByteArray(Charsets.UTF_8))
        val resp = try {
            executeWithRetry(
                method = "POST",
                url = url,
                contentType = "multipart/related; boundary=$boundary",
                body = out.toByteArray(),
            )
        } catch (e: StorageError.Refused) {
            val existing = getFileMeta(id) ?: throw e
            progress(totalSize)
            return existing
        }
        progress(totalSize)
        return parseFileMeta(parseJsonObject(resp.body))
    }

    /** Only sends the live OAuth bearer token to a session URI whose scheme and host match [uploadBaseUrl]. */
    private fun isAllowedSessionUri(raw: String): Boolean {
        val candidate = runCatching { java.net.URI(raw) }.getOrNull() ?: return false
        val base = runCatching { java.net.URI(uploadBaseUrl) }.getOrNull() ?: return false
        val scheme = candidate.scheme?.lowercase() ?: return false
        val host = candidate.host?.lowercase() ?: return false
        val baseScheme = base.scheme?.lowercase() ?: return false
        val baseHost = base.host?.lowercase() ?: return false
        if (baseScheme == "https") return scheme == "https" && host == baseHost
        return scheme == baseScheme && host == baseHost
    }

    private suspend fun probeResumableSession(sessionUri: String, totalSize: Long): ProbeResult {
        if (!isAllowedSessionUri(sessionUri)) return ProbeResult.Expired
        var attempt = 0
        var refreshedAuth = false
        while (true) {
            coroutineContext.ensureActive()
            val token = auth.accessToken(forceRefresh = refreshedAuth)
            val resp = try {
                executeRaw(
                    method = "PUT",
                    url = sessionUri,
                    token = token,
                    contentType = null,
                    body = ByteArray(0),
                    extraHeaders = mapOf("Content-Range" to "bytes */$totalSize"),
                )
            } catch (_: IOException) {
                attempt = retryOrThrow(StorageError.NetworkUnavailable, attempt)
                continue
            }
            when {
                resp.code == 200 || resp.code == 201 -> {
                    return ProbeResult.Completed(parseFileMeta(parseJsonObject(resp.body)))
                }
                resp.code == 308 -> {
                    val nextOffset = parseRangeNextOffset(resp.rangeHeader) ?: 0L
                    return ProbeResult.ResumeAt(nextOffset)
                }
                resp.code == 401 && !refreshedAuth -> {
                    refreshedAuth = true
                }
                resp.code == 404 || resp.code == 410 -> {
                    return ProbeResult.Expired
                }
                else -> {
                    val err = mapHttpError(resp.code, resp.body, resp.retryAfterHeader)
                    if (isRetryableDriveError(err)) {
                        attempt = retryOrThrow(err, attempt)
                    } else if (shouldRestartUpload(resp.code, err)) {
                        return ProbeResult.Expired
                    } else {
                        throw err
                    }
                }
            }
        }
    }

    private suspend fun uploadChunks(
        sessionUri: String,
        file: File,
        totalSize: Long,
        initialOffset: Long,
        progress: (Long) -> Unit,
    ): DriveFileMeta {
        if (totalSize == 0L) {
            val resp = executeResumablePut(sessionUri, ByteArray(0), contentRange = "bytes */0")
            if (resp.code == 200 || resp.code == 201) {
                progress(0L)
                return parseFileMeta(parseJsonObject(resp.body))
            }
            throw SessionRestartRequired()
        }

        var offset = initialOffset
        var attempt = 0
        var stalls = 0
        var refreshedAuth = false

        while (offset < totalSize) {
            coroutineContext.ensureActive()
            val chunkLen = minOf(chunkSizeBytes.toLong(), totalSize - offset).toInt()
            val chunk = readFileChunk(file, offset, chunkLen)
            val endByte = offset + chunkLen - 1L
            val contentRange = "bytes $offset-$endByte/$totalSize"

            val resp = try {
                if (!isAllowedSessionUri(sessionUri)) throw SessionRestartRequired()
                val token = auth.accessToken(forceRefresh = refreshedAuth)
                val chunkOffset = offset
                executeRaw(
                    method = "PUT",
                    url = sessionUri,
                    token = token,
                    contentType = OCTET_STREAM,
                    body = chunk,
                    extraHeaders = mapOf("Content-Range" to contentRange),
                    onSendProgress = { sentInChunk ->
                        val live = minOf(chunkOffset + sentInChunk, totalSize)
                        if (live > chunkOffset) progress(live)
                    },
                )
            } catch (_: IOException) {
                attempt = retryOrThrow(StorageError.NetworkUnavailable, attempt)
                // After a network drop, probe the session so we continue from what Drive has (never a stale range).
                when (val probe = probeResumableSession(sessionUri, totalSize)) {
                    is ProbeResult.Completed -> {
                        progress(totalSize)
                        return probe.meta
                    }
                    is ProbeResult.ResumeAt -> {
                        offset = probe.offset.coerceIn(0L, totalSize)
                        progress(offset)
                        continue
                    }
                    ProbeResult.Expired -> throw SessionRestartRequired()
                }
            }

            when {
                resp.code == 200 || resp.code == 201 -> {
                    progress(totalSize)
                    return parseFileMeta(parseJsonObject(resp.body))
                }
                resp.code == 308 -> {
                    attempt = 0
                    refreshedAuth = false
                    val got = parseRangeNextOffset(resp.rangeHeader) ?: 0L
                    if (got <= offset) {
                        stalls++
                        if (stalls >= 3) throw StorageError.TransientServerError
                        continue
                    }
                    stalls = 0
                    offset = got.coerceAtMost(totalSize)
                    progress(offset)
                }
                resp.code == 401 && !refreshedAuth -> {
                    refreshedAuth = true
                }
                resp.code == 404 || resp.code == 410 -> {
                    throw SessionRestartRequired()
                }
                else -> {
                    val err = mapHttpError(resp.code, resp.body, resp.retryAfterHeader)
                    if (isRetryableDriveError(err)) {
                        attempt = retryOrThrow(err, attempt)
                        // A 5xx or rate limit on a chunk: Drive may still have kept part of it.
                        when (val probe = probeResumableSession(sessionUri, totalSize)) {
                            is ProbeResult.Completed -> {
                                progress(totalSize)
                                return probe.meta
                            }
                            is ProbeResult.ResumeAt -> {
                                offset = probe.offset.coerceIn(0L, totalSize)
                                progress(offset)
                            }
                            ProbeResult.Expired -> throw SessionRestartRequired()
                        }
                    } else if (shouldRestartUpload(resp.code, err)) {
                        throw SessionRestartRequired()
                    } else {
                        throw err
                    }
                }
            }
        }
        return when (val probe = probeResumableSession(sessionUri, totalSize)) {
            is ProbeResult.Completed -> probe.meta
            else -> throw SessionRestartRequired()
        }
    }

    private suspend fun executeResumablePut(
        sessionUri: String,
        body: ByteArray,
        contentRange: String?,
    ): HttpResult {
        val headers = if (contentRange != null) mapOf("Content-Range" to contentRange) else emptyMap()
        return executeWithRetry(
            method = "PUT",
            url = sessionUri,
            contentType = OCTET_STREAM,
            body = body,
            extraHeaders = headers,
        )
    }

    private suspend fun executeWithRetry(
        method: String,
        url: String,
        contentType: String? = null,
        body: ByteArray? = null,
        extraHeaders: Map<String, String> = emptyMap(),
        keeping: LongRange? = null,
    ): HttpResult {
        var attempt = 0
        var refreshedAuth = false
        while (true) {
            coroutineContext.ensureActive()
            val token = auth.accessToken(forceRefresh = refreshedAuth)
            val resp = try {
                executeRaw(method, url, token, contentType, body, extraHeaders, keeping)
            } catch (_: IOException) {
                attempt = retryOrThrow(StorageError.NetworkUnavailable, attempt)
                continue
            }
            if (resp.code in 200..299) return resp
            if (resp.code == 401 && !refreshedAuth) {
                refreshedAuth = true
                continue
            }
            val err = mapHttpError(resp.code, resp.body, resp.retryAfterHeader)
            attempt = retryOrThrow(err, attempt)
        }
    }

    private suspend fun retryOrThrow(error: StorageError, attempt: Int): Int {
        if (!isRetryableDriveError(error) || attempt >= maxRetries) {
            throw error
        }
        val delaySec = StorageRetry.delay(error, attempt, jitterProvider())
            ?: throw error
        sleeper((delaySec * 1000.0).roundToLong().coerceAtLeast(0L))
        return attempt + 1
    }

    /**
     * A 24-hour daily upload cap is returned as [StorageError.RateLimited] with `retryAfterSeconds == 86_400`,
     * which must pause the backup engine immediately rather than sleeping inside one HTTP call.
     */
    private fun isRetryableDriveError(error: StorageError): Boolean = when (error) {
        is StorageError.RateLimited -> error.retryAfterSeconds < DAILY_CAP_SECONDS
        StorageError.NetworkUnavailable,
        StorageError.TransientServerError,
        -> true
        else -> false
    }

    /** Per `phase-3-drive.md`, any non-auth/non-quota/non-rate 4xx during a resumable upload restarts it. */
    private fun shouldRestartUpload(code: Int, mapped: StorageError): Boolean =
        code in 400..499 &&
            mapped != StorageError.AuthExpired &&
            mapped != StorageError.AuthRevoked &&
            mapped != StorageError.QuotaExceeded &&
            mapped !is StorageError.RateLimited

    private suspend fun executeRaw(
        method: String,
        url: String,
        token: String,
        contentType: String?,
        body: ByteArray?,
        extraHeaders: Map<String, String>,
        keeping: LongRange? = null,
        onSendProgress: ((Long) -> Unit)? = null,
    ): HttpResult = withContext(Dispatchers.IO) {
        val conn = openConnection(method, url, token)
        try {
            if (contentType != null) conn.setRequestProperty("Content-Type", contentType)
            for ((k, v) in extraHeaders) conn.setRequestProperty(k, v)
            if (body != null) {
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(body.size)
                conn.outputStream.use { out ->
                    if (body.isNotEmpty()) {
                        if (onSendProgress != null && body.size > 64 * 1024) {
                            var written = 0
                            val step = 64 * 1024
                            while (written < body.size) {
                                coroutineContext.ensureActive()
                                val n = minOf(step, body.size - written)
                                out.write(body, written, n)
                                written += n
                                onSendProgress(written.toLong())
                            }
                        } else {
                            out.write(body)
                        }
                    }
                }
            }
            val code = conn.responseCode
            val stream = if (code in 200..399) conn.inputStream else conn.errorStream
            val earlyStop = code == 200 && keeping != null
            val bytes = if (code == 200 && keeping != null) readWindow(stream, keeping) else readStream(stream, conn.contentLengthLong)
            // Keep the TLS socket alive in the pool after a clean EOF; only disconnect when we stopped reading early.
            if (earlyStop) conn.disconnect()
            HttpResult(
                code = code,
                body = bytes,
                dateHeader = conn.getHeaderField("Date"),
                locationHeader = conn.getHeaderField("Location"),
                rangeHeader = conn.getHeaderField("Range"),
                retryAfterHeader = conn.getHeaderField("Retry-After"),
            )
        } catch (t: Throwable) {
            conn.disconnect()
            throw t
        }
    }

    private fun openConnection(method: String, url: String, token: String): HttpURLConnection {
        val conn = (URL(url).openConnection() as HttpURLConnection)
        conn.requestMethod = method
        conn.instanceFollowRedirects = false
        conn.connectTimeout = connectTimeoutMs
        conn.readTimeout = readTimeoutMs
        conn.setRequestProperty("Authorization", "Bearer $token")
        return conn
    }

    private suspend fun readFileChunk(file: File, offset: Long, length: Int): ByteArray = withContext(Dispatchers.IO) {
        val buf = ByteArray(length)
        RandomAccessFile(file, "r").use { raf ->
            raf.seek(offset)
            raf.readFully(buf)
        }
        buf
    }

    /**
     * The bytes of [range] from a whole-file answer: earlier bytes are skipped, and reading stops once the range is
     * in (the connection is closed after), so a 2 GB part never sits in memory. Short when the file is.
     */
    internal fun readWindow(stream: java.io.InputStream?, range: LongRange): ByteArray {
        if (stream == null) return ByteArray(0)
        return stream.use { input ->
            val expected = (range.last - range.first + 1L).coerceIn(4096L, 8L * 1024 * 1024).toInt()
            val out = ByteArrayOutputStream(expected)
            val buf = ByteArray(64 * 1024)
            var offset = 0L
            while (offset <= range.last) {
                val n = input.read(buf)
                if (n < 0) break
                val lo = maxOf(offset, range.first)
                val hi = minOf(offset + n, range.last + 1)
                if (lo < hi) out.write(buf, (lo - offset).toInt(), (hi - lo).toInt())
                offset += n
            }
            out.toByteArray()
        }
    }

    private fun readStream(stream: java.io.InputStream?, contentLength: Long = -1L): ByteArray {
        if (stream == null) return ByteArray(0)
        return stream.use { input ->
            val initial = if (contentLength > 0L) contentLength.coerceIn(4096L, 8L * 1024 * 1024).toInt() else 8192
            val out = ByteArrayOutputStream(initial)
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                out.write(buf, 0, n)
            }
            out.toByteArray()
        }
    }

    internal fun mapHttpError(code: Int, body: ByteArray, retryAfterHeader: String?): StorageError {
        val (reason, message) = parseDriveError(body)
        val retryAfter = retryAfterHeader?.trim()?.toIntOrNull()?.coerceAtLeast(0) ?: 0

        return when {
            code == 400 && reason == "invalid_grant" -> StorageError.AuthRevoked
            code == 401 -> StorageError.AuthExpired
            code == 404 -> StorageError.NotFound
            code == 429 -> StorageError.RateLimited(retryAfterSeconds = retryAfter)
            code == 403 -> mapForbidden(reason, message, retryAfter)
            code in 500..599 -> StorageError.TransientServerError
            else -> {
                AppLog.warn("Drive HTTP $code (reason=${reason ?: "unknown"})")
                StorageError.Refused
            }
        }
    }

    private fun mapForbidden(reason: String?, message: String?, retryAfter: Int): StorageError {
        val lowerMsg = message?.lowercase().orEmpty()
        return when {
            reason == "storageQuotaExceeded" ||
                reason == "quotaExceeded" ||
                lowerMsg.contains("storage quota") ->
                StorageError.QuotaExceeded

            reason == "dailyLimitExceeded" ||
                reason == "userUploadLimitExceeded" ||
                reason == "uploadLimitExceeded" ||
                lowerMsg.contains("750") ||
                lowerMsg.contains("daily limit") ||
                lowerMsg.contains("upload limit") ->
                StorageError.RateLimited(retryAfterSeconds = DAILY_CAP_SECONDS)

            reason == "userRateLimitExceeded" ||
                reason == "rateLimitExceeded" ||
                reason == "sharingRateLimitExceeded" ->
                StorageError.RateLimited(retryAfterSeconds = retryAfter)

            reason == "insufficientPermissions" ||
                reason == "insufficientFilePermissions" ||
                reason == "appNotAuthorizedToFile" ||
                reason == "authError" ->
                StorageError.AuthRevoked

            else -> {
                AppLog.warn("Drive HTTP 403 (reason=${reason ?: "unknown"})")
                StorageError.Refused
            }
        }
    }

    private fun parseDriveError(body: ByteArray): Pair<String?, String?> {
        if (body.isEmpty()) return null to null
        val text = body.toString(Charsets.UTF_8)
        val root = runCatching { Json.parseToJsonElement(text) as? JsonObject }.getOrNull() ?: return null to null
        // OAuth token endpoint shape: {"error": "invalid_grant", "error_description": "..."}
        val oauthErr = (root["error"] as? JsonPrimitive)?.contentOrNull
        if (oauthErr != null) {
            val desc = (root["error_description"] as? JsonPrimitive)?.contentOrNull
            return oauthErr to desc
        }
        val err = root["error"] as? JsonObject ?: return null to null
        val message = (err["message"] as? JsonPrimitive)?.contentOrNull
        val errors = err["errors"] as? JsonArray
        val first = errors?.firstOrNull() as? JsonObject
        val reason = (first?.get("reason") as? JsonPrimitive)?.contentOrNull
            ?: (err["status"] as? JsonPrimitive)?.contentOrNull
        return reason to message
    }

    private fun parseJsonObject(body: ByteArray): JsonObject {
        val text = body.toString(Charsets.UTF_8)
        return runCatching { Json.parseToJsonElement(text) as? JsonObject }.getOrNull()
            ?: throw StorageError.TransientServerError
    }

    private fun parseFileMeta(obj: JsonObject): DriveFileMeta {
        val id = (obj["id"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
            ?: throw StorageError.TransientServerError
        val name = (obj["name"] as? JsonPrimitive)?.contentOrNull.orEmpty()
        val sizePrim = obj["size"] as? JsonPrimitive
        val size = sizePrim?.longOrNull ?: sizePrim?.contentOrNull?.toLongOrNull()
        val sha256 = (obj["sha256Checksum"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }?.lowercase()
        val description = (obj["description"] as? JsonPrimitive)?.contentOrNull
        val created = (obj["createdTime"] as? JsonPrimitive)?.contentOrNull?.let(DriveFormat::date)
        val modified = (obj["modifiedTime"] as? JsonPrimitive)?.contentOrNull?.let(DriveFormat::date)
        val trashed = (obj["trashed"] as? JsonPrimitive)?.booleanOrNull ?: false
        val appProps = (obj["appProperties"] as? JsonObject)?.entries
            ?.mapNotNull { (k, v) -> (v as? JsonPrimitive)?.contentOrNull?.let { k to it } }
            ?.toMap()
            ?: emptyMap()
        val parents = (obj["parents"] as? JsonArray)
            ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
            ?: emptyList()
        return DriveFileMeta(
            id = id,
            name = name,
            size = size,
            sha256Checksum = sha256,
            description = description,
            createdTime = created,
            modifiedTime = modified,
            trashed = trashed,
            appProperties = appProps,
            parents = parents,
        )
    }

    private fun parseRangeNextOffset(rangeHeader: String?): Long? {
        if (rangeHeader.isNullOrBlank()) return null
        // Format: "bytes=0-262143" -> next offset is 262144.
        val dash = rangeHeader.lastIndexOf('-')
        if (dash < 0) return null
        val endByte = rangeHeader.substring(dash + 1).trim().toLongOrNull() ?: return null
        return endByte + 1L
    }

    private fun parseHttpDate(dateHeader: String?): Instant? {
        if (dateHeader.isNullOrBlank()) return null
        return runCatching {
            ZonedDateTime.parse(dateHeader.trim(), DateTimeFormatter.RFC_1123_DATE_TIME).toInstant()
        }.getOrNull()
    }

    private fun quoted(s: String): String = s.replace("\\", "\\\\").replace("'", "\\'")

    private fun enc(value: String): String = URLEncoder.encode(value, "UTF-8")

    private data class HttpResult(
        val code: Int,
        val body: ByteArray,
        val dateHeader: String?,
        val locationHeader: String?,
        val rangeHeader: String?,
        val retryAfterHeader: String?,
    )

    private sealed interface ProbeResult {
        data class Completed(val meta: DriveFileMeta) : ProbeResult
        data class ResumeAt(val offset: Long) : ProbeResult
        data object Expired : ProbeResult
    }

    private sealed interface DownloadOutcome {
        data object Success : DownloadOutcome
        data object NetworkFailure : DownloadOutcome
        data class HttpFailure(val code: Int, val body: ByteArray, val retryAfter: String?) : DownloadOutcome
    }

    private class SessionRestartRequired : Exception()

    companion object {
        const val DEFAULT_BASE_URL: String = "https://www.googleapis.com"
        const val DEFAULT_CHUNK_SIZE_BYTES: Int = 8 * 1024 * 1024
        const val MULTIPART_LIMIT_BYTES: Long = 5L * 1024L * 1024L
        const val DEFAULT_MAX_RETRIES: Int = 8
        const val DAILY_CAP_SECONDS: Int = 24 * 60 * 60
        private const val FOLDER_MIME: String = "application/vnd.google-apps.folder"
        private const val JSON_CONTENT_TYPE: String = "application/json; charset=UTF-8"
        private const val OCTET_STREAM: String = "application/octet-stream"
        private const val FILE_FIELDS: String =
            "id,name,size,sha256Checksum,description,createdTime,modifiedTime,trashed,appProperties,parents"
        private const val LIST_FIELDS: String = "nextPageToken,files($FILE_FIELDS)"
    }
}
