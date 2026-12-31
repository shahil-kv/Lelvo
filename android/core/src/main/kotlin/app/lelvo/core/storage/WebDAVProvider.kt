package app.lelvo.core.storage

import app.lelvo.core.onboarding.StorageKind
import org.w3c.dom.Element
import org.xml.sax.InputSource
import java.io.File
import java.io.StringReader
import java.net.URI
import java.time.Instant
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import javax.xml.XMLConstants
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Parses standard WebDAV `PROPFIND` XML multistatus responses (RFC 4918) without external dependencies.
 * Matches Swift `WebDAVPropfindParser`.
 */
object WebDAVPropfindParser {
    data class Entry(
        val href: String,
        val name: String,
        val size: Long,
        val lastModified: Instant?,
        val isCollection: Boolean,
    )

    fun parse(xml: String): List<Entry> {
        val trimmed = xml.trim()
        if (trimmed.isEmpty()) return emptyList()
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = true
            isExpandEntityReferences = false
            runCatching { setFeature(XMLConstants.FEATURE_SECURE_PROCESSING, true) }
            runCatching { setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
        }
        val doc = runCatching {
            factory.newDocumentBuilder().parse(InputSource(StringReader(trimmed)))
        }.getOrNull() ?: return emptyList()

        val responses = doc.getElementsByTagNameNS("*", "response")
        val out = ArrayList<Entry>(responses.length)
        for (i in 0 until responses.length) {
            val el = responses.item(i) as? Element ?: continue
            val href = firstText(el, "href")?.trim().orEmpty()
            if (href.isEmpty()) continue
            val isDir = el.getElementsByTagNameNS("*", "collection").length > 0 || href.endsWith("/")
            val size = firstText(el, "getcontentlength")?.trim()?.toLongOrNull() ?: 0L
            val mod = firstText(el, "getlastmodified")?.trim()?.let(::parseHttpDate)
            val decodedHref = S3Signer.percentDecode(href).trimEnd('/')
            val name = decodedHref.substringAfterLast('/', decodedHref)
            out += Entry(
                href = href,
                name = name,
                size = size,
                lastModified = mod,
                isCollection = isDir,
            )
        }
        return out
    }

    private fun firstText(parent: Element, localName: String): String? {
        val nodes = parent.getElementsByTagNameNS("*", localName)
        if (nodes.length == 0) return null
        return nodes.item(0)?.textContent
    }

    private fun parseHttpDate(value: String): Instant? =
        runCatching { ZonedDateTime.parse(value, DateTimeFormatter.RFC_1123_DATE_TIME).toInstant() }.getOrNull()
            ?: runCatching { Instant.parse(value) }.getOrNull()
}

/**
 * Full [StorageProvider] implementation for personal servers & NAS devices over standard WebDAV (RFC 4918):
 * Nextcloud, Synology NAS, QNAP NAS, Hetzner Storage Box, or any custom server.
 *
 * Wire-compatible with Apple `WebDAVProvider`:
 * - Library header lives at `<folder>/library.cg`.
 * - Each encrypted `.cgfe` object lives at `<folder>/<name>` with its encrypted Format-1 caption in
 *   crash-safe sidecar `<folder>/meta/<name>.cgm`.
 */
class WebDAVProvider(
    val config: WebDAVConfig,
    private val credentials: WebDAVCredentials,
    private val transport: S3Provider.Transport = S3Provider.HttpTransport(),
) : StorageProvider {

    override val kind: StorageKind = StorageKind.WebDAV

    override val limits: ProviderLimits = ProviderLimits(
        parallelUploads = 2,
        maxObjectSize = 50L * 1024L * 1024L,
        partSize = 50L * 1024L * 1024L,
        requiresChecksum = false,
    )

    @Volatile private var foldersEnsured = false

    private fun authHeaders(extra: Map<String, String> = emptyMap()): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        out["Authorization"] = credentials.authorizationHeader
        out.putAll(extra)
        return out
    }

    private suspend fun ensureFolders() {
        if (foldersEnsured) return
        val baseSegments = config.cleanFolder.split('/').filter { it.isNotEmpty() }
        var acc = config.cleanServerURL
        for (seg in baseSegments) {
            acc += "/" + S3Signer.awsUriEncode(seg)
            mkcolIgnoreExisting(acc)
        }
        mkcolIgnoreExisting("$acc/meta")
        foldersEnsured = true
    }

    private suspend fun mkcolIgnoreExisting(url: String) {
        val resp = transport.send("MKCOL", url, authHeaders())
        // 201 Created, 405 Method Not Allowed (already exists), 301/409 (exists on some NAS servers)
        if (resp.statusCode in 200..299 || resp.statusCode == 405 || resp.statusCode == 301 || resp.statusCode == 409) return
        checkStatus(resp)
    }

    override suspend fun readHeader(): LibraryHeaderRecord? {
        val url = config.resolveUrl("library.cg") ?: throw StorageError.LibraryUnavailable
        val resp = transport.send("GET", url, authHeaders())
        if (resp.statusCode == 404) return null
        checkStatus(resp)
        val lines = resp.body.toString(Charsets.UTF_8).lines().filter { it.isNotBlank() }
        return if (lines.isEmpty()) null else LibraryHeaderRecord(lines)
    }

    suspend fun writeHeader(lines: List<String>) {
        ensureFolders()
        val url = config.resolveUrl("library.cg") ?: throw StorageError.LibraryUnavailable
        val payload = lines.joinToString("\n").toByteArray(Charsets.UTF_8)
        val resp = transport.send("PUT", url, authHeaders(mapOf("Content-Type" to "text/plain; charset=utf-8")), payload)
        checkStatus(resp)
    }

    override suspend fun title(): String = "${config.preset.title} · ${config.displayHost}"

    override suspend fun put(obj: OutgoingObject, progress: (Long) -> Unit): StoredObject {
        ensureFolders()
        val cleanName = obj.name.trimStart('/')
        if (obj.file.length() != obj.size) throw StorageError.IntegrityMismatch

        // Upload the encrypted data blob first, then commit its sidecar caption file.
        val dataUrl = config.resolveUrl(cleanName) ?: throw StorageError.LibraryUnavailable
        val dataResp = transport.sendFile(
            method = "PUT",
            url = dataUrl,
            headers = authHeaders(mapOf("Content-Type" to "application/octet-stream")),
            file = obj.file,
            progress = progress,
        )
        checkStatus(dataResp)

        val metaUrl = config.resolveUrl("meta/$cleanName.cgm") ?: throw StorageError.LibraryUnavailable
        val metaBytes = obj.meta.caption.toByteArray(Charsets.UTF_8)
        val metaResp = transport.send(
            method = "PUT",
            url = metaUrl,
            headers = authHeaders(mapOf("Content-Type" to "text/plain; charset=utf-8")),
            body = metaBytes,
        )
        checkStatus(metaResp)

        return StoredObject(
            ref = ObjectRef(provider = StorageKind.WebDAV, id = cleanName),
            size = obj.size,
            sha256 = obj.sha256,
            date = Instant.now(),
            meta = obj.meta,
        )
    }

    override suspend fun list(after: ListCursor?, pageSize: Int): ObjectPage {
        val folderUrl = config.resolveUrl("") ?: throw StorageError.LibraryUnavailable
        val propBody = """<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:getcontentlength/><d:getlastmodified/><d:resourcetype/></d:prop></d:propfind>"""
            .toByteArray(Charsets.UTF_8)
        val resp = transport.send(
            method = "PROPFIND",
            url = "$folderUrl/",
            headers = authHeaders(mapOf("Depth" to "1", "Content-Type" to "application/xml; charset=utf-8")),
            body = propBody,
        )
        if (resp.statusCode == 404) return ObjectPage(emptyList(), null)
        if (resp.statusCode != 207 && resp.statusCode !in 200..299) checkStatus(resp)

        val folderName = config.cleanFolder.substringAfterLast('/')
        val entries = WebDAVPropfindParser.parse(resp.body.toString(Charsets.UTF_8))
            .filter { e ->
                !e.isCollection &&
                    e.name.isNotEmpty() &&
                    e.name != folderName &&
                    e.name != "library.cg" &&
                    e.name != "catalog.cgc" &&
                    !e.name.endsWith(".cgm")
            }
            .sortedBy { it.name }

        val start = after?.value?.toIntOrNull()?.coerceAtLeast(0) ?: 0
        val limit = pageSize.coerceIn(1, 200)
        if (start >= entries.size) return ObjectPage(emptyList(), null)
        val slice = entries.subList(start, minOf(start + limit, entries.size))

        val out = ArrayList<StoredObject>(slice.size)
        for (entry in slice) {
            val metaUrl = config.resolveUrl("meta/${entry.name}.cgm") ?: continue
            val metaResp = transport.send("GET", metaUrl, authHeaders())
            if (metaResp.statusCode !in 200..299) continue
            val caption = metaResp.body.toString(Charsets.UTF_8).trim()
            if (caption.isEmpty()) continue
            out += StoredObject(
                ref = ObjectRef(provider = StorageKind.WebDAV, id = entry.name),
                size = entry.size,
                sha256 = null,
                date = entry.lastModified ?: Instant.now(),
                meta = ObjectMeta.Caption(caption),
            )
        }
        val next = if (start + slice.size < entries.size) ListCursor((start + slice.size).toString()) else null
        return ObjectPage(out, next)
    }

    override suspend fun download(ref: ObjectRef, to: File, progress: (Long) -> Unit) {
        val url = config.resolveUrl(ref.id) ?: throw StorageError.LibraryUnavailable
        val resp = transport.downloadFile("GET", url, authHeaders(), to, progress)
        if (resp.statusCode == 404) throw StorageError.NotFound
        checkStatus(resp)
    }

    override suspend fun read(ref: ObjectRef, range: LongRange, priority: Int): ByteArray {
        if (range.isEmpty()) return ByteArray(0)
        val url = config.resolveUrl(ref.id) ?: throw StorageError.LibraryUnavailable
        val resp = transport.send("GET", url, authHeaders(mapOf("Range" to "bytes=${range.first}-${range.last}")))
        if (resp.statusCode == 404) throw StorageError.NotFound
        if (resp.statusCode != 206 && resp.statusCode !in 200..299) checkStatus(resp)
        if (resp.statusCode == 200 && range.first > 0) {
            val startIdx = range.first.toInt().coerceAtMost(resp.body.size)
            val endIdx = (range.last.toInt() + 1).coerceAtMost(resp.body.size)
            return resp.body.copyOfRange(startIdx, endIdx)
        }
        return resp.body
    }

    override suspend fun exists(refs: List<ObjectRef>): Set<ObjectRef> = describeAll(refs).keys

    override suspend fun describe(ref: ObjectRef): ObjectInfo? {
        val url = config.resolveUrl(ref.id) ?: throw StorageError.LibraryUnavailable
        val resp = transport.send("HEAD", url, authHeaders())
        if (resp.statusCode == 404) return null
        checkStatus(resp)
        val size = resp.headers["content-length"]?.toLongOrNull() ?: 0L
        return ObjectInfo(size = size, sha256 = null)
    }

    override suspend fun delete(refs: List<ObjectRef>) {
        for (ref in refs) {
            val dataUrl = config.resolveUrl(ref.id) ?: continue
            val resp = transport.send("DELETE", dataUrl, authHeaders())
            if (resp.statusCode != 404) checkStatus(resp)
            val metaUrl = config.resolveUrl("meta/${ref.id}.cgm")
            if (metaUrl != null) {
                runCatching { transport.send("DELETE", metaUrl, authHeaders()) }
            }
        }
    }

    override suspend fun account(): AccountSummary = AccountSummary(
        displayName = title(),
        freeBytes = null,
    )

    override suspend fun serverTime(timeoutMs: Long): Instant? {
        val url = config.resolveUrl("") ?: return null
        val t = timeoutMs.coerceIn(1_000L, 60_000L).toInt()
        val resp = runCatching { transport.send("HEAD", url, authHeaders(), timeoutMs = t) }.getOrNull() ?: return null
        val dateStr = resp.headers["date"] ?: return null
        return runCatching { DateTimeFormatter.RFC_1123_DATE_TIME.parse(dateStr, Instant::from) }.getOrNull()
    }

    override suspend fun signOut() = Unit

    override suspend fun removeLibrary() {
        val folderUrl = config.resolveUrl("") ?: throw StorageError.LibraryUnavailable
        val resp = transport.send("DELETE", "$folderUrl/", authHeaders())
        if (resp.statusCode != 404) checkStatus(resp)
        foldersEnsured = false
    }

    private fun checkStatus(resp: S3Provider.Transport.Response) {
        when (resp.statusCode) {
            in 200..299, 207 -> return
            401, 403 -> throw StorageError.AuthExpired
            404 -> throw StorageError.NotFound
            429, 503 -> throw StorageError.RateLimited(retryAfterSeconds = 5)
            507 -> throw StorageError.QuotaExceeded
            in 500..599 -> throw StorageError.TransientServerError
            else -> throw StorageError.Refused
        }
    }
}
