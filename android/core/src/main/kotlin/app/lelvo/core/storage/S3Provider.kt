package app.lelvo.core.storage

import app.lelvo.core.onboarding.StorageKind
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.time.Instant
import java.time.format.DateTimeFormatter

/**
 * Full [StorageProvider] implementation for S3-compatible BYO clouds
 * (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
 * Mirrors `Packages/LelvoCore/Sources/LelvoCore/Storage/S3/S3Provider.swift`:
 * - Every file uploaded is CGFE ciphertext with an opaque key; captions live in `x-amz-meta-lelvo-caption`
 *   (and optional sidecar `.meta` if ever needed) so zero plaintext metadata leaves the device.
 * - Uses AWS4-HMAC-SHA256 (`S3Signer`) with zero external dependencies.
 */
class S3Provider(
    val config: S3Config,
    private val credentials: S3Credentials,
    private val transport: Transport = HttpTransport(),
) : StorageProvider {

    interface Transport {
        data class Response(
            val statusCode: Int,
            val headers: Map<String, String>,
            val body: ByteArray,
        )

        suspend fun send(
            method: String,
            url: String,
            headers: Map<String, String>,
            body: ByteArray? = null,
        ): Response

        suspend fun sendFile(
            method: String,
            url: String,
            headers: Map<String, String>,
            file: File,
            progress: (Long) -> Unit = {},
        ): Response = send(method, url, headers, file.readBytes()).also { progress(file.length()) }
    }

    class HttpTransport : Transport {
        override suspend fun send(
            method: String,
            url: String,
            headers: Map<String, String>,
            body: ByteArray?,
        ): Transport.Response {
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 20_000
                readTimeout = 60_000
                for ((k, v) in headers) {
                    if (!k.equals("host", ignoreCase = true)) setRequestProperty(k, v)
                }
                if (body != null) {
                    doOutput = true
                    setFixedLengthStreamingMode(body.size.toLong())
                }
            }
            return try {
                if (body != null) {
                    conn.outputStream.use { it.write(body) }
                }
                val code = conn.responseCode
                val stream = if (code in 200..299) conn.inputStream else conn.errorStream
                val respBody = stream?.use { it.readBytes() } ?: ByteArray(0)
                val respHeaders = LinkedHashMap<String, String>()
                for ((k, v) in conn.headerFields) {
                    if (k != null && !v.isNullOrEmpty()) respHeaders[k.lowercase()] = v.first()
                }
                Transport.Response(code, respHeaders, respBody)
            } finally {
                conn.disconnect()
            }
        }

        override suspend fun sendFile(
            method: String,
            url: String,
            headers: Map<String, String>,
            file: File,
            progress: (Long) -> Unit,
        ): Transport.Response {
            val total = file.length()
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 20_000
                readTimeout = 120_000
                doOutput = true
                setFixedLengthStreamingMode(total)
                for ((k, v) in headers) {
                    if (!k.equals("host", ignoreCase = true)) setRequestProperty(k, v)
                }
            }
            return try {
                val buf = ByteArray(64 * 1024)
                var sent = 0L
                FileInputStream(file).use { input ->
                    conn.outputStream.use { out ->
                        while (true) {
                            val read = input.read(buf)
                            if (read <= 0) break
                            out.write(buf, 0, read)
                            sent += read
                            progress(sent)
                        }
                    }
                }
                val code = conn.responseCode
                val stream = if (code in 200..299) conn.inputStream else conn.errorStream
                val respBody = stream?.use { it.readBytes() } ?: ByteArray(0)
                val respHeaders = LinkedHashMap<String, String>()
                for ((k, v) in conn.headerFields) {
                    if (k != null && !v.isNullOrEmpty()) respHeaders[k.lowercase()] = v.first()
                }
                Transport.Response(code, respHeaders, respBody)
            } finally {
                conn.disconnect()
            }
        }
    }

    override val kind: StorageKind = StorageKind.OwnCloud

    override val limits: ProviderLimits = ProviderLimits(
        parallelUploads = 4,
        maxObjectSize = 50L * 1024L * 1024L,
        partSize = 50L * 1024L * 1024L,
        requiresChecksum = true,
    )

    private val headerKey: String get() = "${config.cleanPrefix}library.cg"

    override suspend fun readHeader(): LibraryHeaderRecord? {
        val url = config.objectUrl(headerKey) ?: throw StorageError.LibraryUnavailable
        val resp = signedSend("GET", url, S3Signer.EMPTY_PAYLOAD_SHA256)
        if (resp.statusCode == 404) return null
        checkStatus(resp)
        val lines = resp.body.toString(Charsets.UTF_8).lines().filter { it.isNotBlank() }
        return if (lines.isEmpty()) null else LibraryHeaderRecord(lines)
    }

    suspend fun writeHeader(lines: List<String>) {
        val url = config.objectUrl(headerKey) ?: throw StorageError.LibraryUnavailable
        val payload = lines.joinToString("\n").toByteArray(Charsets.UTF_8)
        val sha = sha256Hex(payload)
        val resp = signedSend("PUT", url, sha, body = payload, extraHeaders = mapOf("content-type" to "text/plain"))
        checkStatus(resp)
    }

    override suspend fun title(): String =
        if (config.cleanBucket.isBlank()) "S3 Storage" else "${config.preset.title} · ${config.cleanBucket}"

    override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject {
        val key = "${config.cleanPrefix}${obj.name}"
        val url = config.objectUrl(key) ?: throw StorageError.LibraryUnavailable
        val payloadSha = obj.sha256 ?: sha256HexFile(obj.file)
        val extra = mapOf(
            "content-type" to "application/octet-stream",
            CAPTION_HEADER to obj.meta.caption,
        )
        val headers = S3Signer.sign(
            method = "PUT",
            rawUrl = url,
            region = config.cleanRegion,
            credentials = credentials,
            payloadSha256 = payloadSha,
            extraHeaders = extra,
        )
        val resp = transport.sendFile("PUT", url, headers, obj.file, progress)
        checkStatus(resp)
        return StoredObject(
            ref = ObjectRef(provider = kind, id = key),
            size = obj.size,
            sha256 = payloadSha,
            date = Instant.now(),
            meta = obj.meta,
        )
    }

    override suspend fun list(after: ListCursor?, pageSize: Int): ObjectPage {
        val query = mutableListOf(
            "list-type" to "2",
            "max-keys" to pageSize.coerceIn(1, 1000).toString(),
            "prefix" to config.cleanPrefix,
        )
        if (after != null && after.value.isNotEmpty()) {
            query += "continuation-token" to after.value
        }
        val url = config.objectUrl(key = "", query = query) ?: throw StorageError.LibraryUnavailable
        val resp = signedSend("GET", url, S3Signer.EMPTY_PAYLOAD_SHA256)
        checkStatus(resp)
        val page = S3Signer.parseListObjectsV2(resp.body.toString(Charsets.UTF_8))
        val objects = page.objects
            .filterNot { it.key == headerKey || it.key.endsWith("/") }
            .map { entry ->
                val caption = fetchCaption(entry.key)
                StoredObject(
                    ref = ObjectRef(provider = kind, id = entry.key),
                    size = entry.size,
                    sha256 = null,
                    date = entry.lastModified?.let { runCatching { Instant.parse(it) }.getOrNull() } ?: Instant.EPOCH,
                    meta = ObjectMeta.Caption(caption),
                )
            }
        val next = if (page.isTruncated && !page.nextContinuationToken.isNullOrEmpty()) {
            ListCursor(page.nextContinuationToken)
        } else null
        return ObjectPage(objects, next)
    }

    override suspend fun read(ref: ObjectRef, range: LongRange, priority: Int): ByteArray {
        val url = config.objectUrl(ref.id) ?: throw StorageError.NotFound
        val rangeHeader = "bytes=${range.first}-${range.last}"
        val resp = signedSend("GET", url, S3Signer.EMPTY_PAYLOAD_SHA256, extraHeaders = mapOf("range" to rangeHeader))
        if (resp.statusCode == 404) throw StorageError.NotFound
        checkStatus(resp)
        return resp.body
    }

    override suspend fun download(ref: ObjectRef, to: File, progress: (Long) -> Unit) {
        val url = config.objectUrl(ref.id) ?: throw StorageError.NotFound
        val resp = signedSend("GET", url, S3Signer.EMPTY_PAYLOAD_SHA256)
        if (resp.statusCode == 404) throw StorageError.NotFound
        checkStatus(resp)
        to.parentFile?.mkdirs()
        FileOutputStream(to).use { it.write(resp.body) }
        progress(resp.body.size.toLong())
    }

    override suspend fun exists(refs: List<ObjectRef>): Set<ObjectRef> = describeAll(refs).keys

    override suspend fun describe(ref: ObjectRef): ObjectInfo? {
        val url = config.objectUrl(ref.id) ?: return null
        val resp = signedSend("HEAD", url, S3Signer.EMPTY_PAYLOAD_SHA256)
        if (resp.statusCode == 404) return null
        checkStatus(resp)
        val size = resp.headers["content-length"]?.toLongOrNull() ?: return null
        return ObjectInfo(size = size, sha256 = null)
    }

    override suspend fun describeAll(refs: List<ObjectRef>): Map<ObjectRef, ObjectInfo> {
        if (refs.isEmpty()) return emptyMap()
        val wanted = refs.associateBy { it.id }
        val found = LinkedHashMap<ObjectRef, ObjectInfo>()
        var cursor: String? = null
        while (true) {
            val query = mutableListOf(
                "list-type" to "2",
                "max-keys" to "1000",
                "prefix" to config.cleanPrefix,
            )
            if (cursor != null) query += "continuation-token" to cursor
            val url = config.objectUrl(key = "", query = query) ?: break
            val resp = signedSend("GET", url, S3Signer.EMPTY_PAYLOAD_SHA256)
            checkStatus(resp)
            val page = S3Signer.parseListObjectsV2(resp.body.toString(Charsets.UTF_8))
            for (obj in page.objects) {
                val ref = wanted[obj.key] ?: continue
                found[ref] = ObjectInfo(size = obj.size, sha256 = null)
            }
            if (!page.isTruncated || page.nextContinuationToken.isNullOrEmpty()) break
            cursor = page.nextContinuationToken
        }
        return found
    }

    override suspend fun delete(refs: List<ObjectRef>) {
        for (ref in refs) {
            val url = config.objectUrl(ref.id) ?: continue
            val resp = signedSend("DELETE", url, S3Signer.EMPTY_PAYLOAD_SHA256)
            if (resp.statusCode == 404 || resp.statusCode in 200..299) continue
            checkStatus(resp)
        }
    }

    override suspend fun account(): AccountSummary = AccountSummary(displayName = title(), freeBytes = null)

    override suspend fun serverTime(timeoutMs: Long): Instant? {
        val url = config.objectUrl(key = "", query = listOf("list-type" to "2", "max-keys" to "1")) ?: return null
        val resp = runCatching { signedSend("GET", url, S3Signer.EMPTY_PAYLOAD_SHA256) }.getOrNull() ?: return null
        val dateStr = resp.headers["date"] ?: return null
        return runCatching { DateTimeFormatter.RFC_1123_DATE_TIME.parse(dateStr, Instant::from) }.getOrNull()
    }

    override suspend fun signOut() = Unit

    override suspend fun removeLibrary() {
        var cursor: ListCursor? = null
        val allRefs = mutableListOf<ObjectRef>()
        while (true) {
            val page = list(after = cursor, pageSize = 1000)
            allRefs += page.objects.map { it.ref }
            cursor = page.next ?: break
        }
        allRefs += ObjectRef(provider = kind, id = headerKey)
        delete(allRefs)
    }

    private suspend fun fetchCaption(key: String): String {
        val url = config.objectUrl(key) ?: return ""
        val resp = runCatching { signedSend("HEAD", url, S3Signer.EMPTY_PAYLOAD_SHA256) }.getOrNull() ?: return ""
        return resp.headers[CAPTION_HEADER].orEmpty()
    }

    private suspend fun signedSend(
        method: String,
        url: String,
        payloadSha256: String,
        body: ByteArray? = null,
        extraHeaders: Map<String, String> = emptyMap(),
    ): Transport.Response {
        val headers = S3Signer.sign(
            method = method,
            rawUrl = url,
            region = config.cleanRegion,
            credentials = credentials,
            payloadSha256 = payloadSha256,
            extraHeaders = extraHeaders,
        )
        return transport.send(method, url, headers, body)
    }

    private fun checkStatus(resp: Transport.Response) {
        when (resp.statusCode) {
            in 200..299 -> return
            401, 403 -> throw StorageError.AuthExpired
            404 -> throw StorageError.NotFound
            429, 503 -> {
                val retry = resp.headers["retry-after"]?.toIntOrNull() ?: 5
                throw StorageError.RateLimited(retry)
            }
            in 500..599 -> throw StorageError.TransientServerError
            else -> throw StorageError.Refused
        }
    }

    companion object {
        private const val CAPTION_HEADER = "x-amz-meta-lelvo-caption"

        private fun sha256Hex(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        private fun sha256HexFile(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(128 * 1024)
            FileInputStream(file).use { input ->
                while (true) {
                    val read = input.read(buf)
                    if (read <= 0) break
                    digest.update(buf, 0, read)
                }
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
