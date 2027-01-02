package app.lelvo.data.storage.drive

import app.lelvo.core.format.DriveFormat
import app.lelvo.core.onboarding.StorageKind
import app.lelvo.core.storage.ListCursor
import app.lelvo.core.storage.ObjectMeta
import app.lelvo.core.storage.ObjectRef
import app.lelvo.core.storage.OutgoingObject
import app.lelvo.core.storage.StorageConfirmation
import app.lelvo.core.storage.StorageError
import app.lelvo.core.storage.StoredObject
import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.InetSocketAddress
import java.net.URLDecoder
import java.nio.file.Path
import java.security.MessageDigest
import java.time.Instant
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.fail

/**
 * Conformance, format v2 (§10), library layout, and prior-art suite for [DriveProvider] (Task 3.5).
 *
 * Runs every non-`fakeOnly` scenario in `docs/test-vectors/provider-conformance.json` against [DriveProvider]
 * + [DriveHttp] backed by a hand-written in-memory Drive v3 HTTP server, plus every Drive edge case in
 * `docs/CLOUD_FORMAT.md` §10 and `docs/phase2/PRIOR_ART.md`.
 */
class DriveProviderTest {

    @TempDir
    lateinit var tempDir: Path

    private class FakeDriveServer : AutoCloseable {
        data class Stored(
            val id: String,
            var parentId: String?,
            var name: String,
            val mimeType: String = "application/octet-stream",
            val description: String? = null,
            val bytes: ByteArray = ByteArray(0),
            val createdTime: String,
            var trashed: Boolean = false,
            var appProperties: Map<String, String> = emptyMap(),
            val folderColorRgb: String? = null,
            var omitSha256OnUploadOnly: Boolean = false,
            var omitSha256Always: Boolean = false,
        )

        private data class Session(
            val folderId: String,
            val name: String,
            val description: String?,
            val appProperties: Map<String, String>,
            val totalSize: Long,
            val buffer: ByteArrayOutputStream = ByteArrayOutputStream(),
        )

        private val nextId = AtomicInteger(1)
        val files = LinkedHashMap<String, Stored>()
        private val sessions = LinkedHashMap<String, Session>()
        val seenListOrderBy = CopyOnWriteArrayList<String>()
        /** Drive's change list, as snapshots of (trashed, folder) per file; a token is an index. */
        private val snapshots = ArrayList<Pair<Map<String, Pair<Boolean, String?>>, Int>>()
        /** Ids in the order files were made, so a file made and deleted between two looks still shows as removed. */
        private val created = ArrayList<String>()
        @Volatile var forgetChangeTokens: Boolean = false
        private fun state() = synchronized(files) { files.mapValues { it.value.trashed to it.value.parentId } }

        /** Every request, "METHOD /path". */
        val requests = CopyOnWriteArrayList<String>()
        @Volatile var omitSha256OnNextUploadOnly: Boolean = false
        @Volatile var omitSha256AlwaysOnNextUpload: Boolean = false
        @Volatile var forceEmptyList: Boolean = false
        @Volatile var failAbout: Boolean = false
        /** Folder creates that Drive carries out but whose answer never arrives (the client sees a server error). */
        @Volatile var loseFolderCreateAnswers: Int = 0
        /** File reads that answer without the checksum, as Drive does while it is still working it out. */
        @Volatile var checksumLateForReads: Int = 0

        private val server: HttpServer = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
            createContext("/") { ex ->
                try {
                    handle(ex)
                } catch (e: Throwable) {
                    val msg = (e.message ?: "error").toByteArray()
                    ex.sendResponseHeaders(500, msg.size.toLong())
                    ex.responseBody.use { it.write(msg) }
                }
            }
            start()
        }

        val baseUrl: String get() = "http://127.0.0.1:${server.address.port}"

        override fun close() = server.stop(0)

        fun seedFolder(
            id: String,
            name: String = "Lelvo Library",
            parentId: String? = null,
            appProperties: Map<String, String> = mapOf(
                DriveFormat.Tag.KIND to DriveFormat.Tag.LIBRARY,
                DriveFormat.Tag.LIBRARY_ID to DriveFormat.newLibraryId(),
            ),
            trashed: Boolean = false,
            createdTime: String = "2026-11-30T10:00:00Z",
        ): Stored {
            val s = Stored(
                id = id,
                parentId = parentId,
                name = name,
                mimeType = "application/vnd.google-apps.folder",
                createdTime = createdTime,
                trashed = trashed,
                appProperties = appProperties,
            )
            synchronized(files) { files[id] = s; this.created += id }
            return s
        }

        fun seedFile(
            id: String,
            parentId: String,
            name: String,
            bytes: ByteArray,
            description: String? = null,
            createdTime: String = "2026-11-30T10:00:00Z",
            appProperties: Map<String, String> = emptyMap(),
        ): Stored {
            val s = Stored(
                id = id,
                parentId = parentId,
                name = name,
                description = description,
                bytes = bytes,
                createdTime = createdTime,
                appProperties = appProperties,
            )
            synchronized(files) { files[id] = s; this.created += id }
            return s
        }

        private fun handle(ex: HttpExchange) {
            val method = ex.requestMethod
            val path = ex.requestURI.path
            requests += "$method $path"
            val query = parseQuery(ex.requestURI.rawQuery)

            when {
                method == "GET" && path == "/drive/v3/about" -> {
                    if (failAbout) {
                        reply(ex, 503)
                    } else {
                        replyJson(
                            ex,
                            200,
                            """{"kind":"drive#about","user":{"displayName":"Test User"},"storageQuota":{"limit":"16106127360","usage":"1073741824"}}""",
                            headers = mapOf("Date" to "Mon, 30 Nov 2026 12:00:00 GMT"),
                        )
                    }
                }

                method == "GET" && path == "/drive/v3/files/generateIds" -> {
                    val count = query["count"]?.toIntOrNull()?.coerceIn(1, 100) ?: 1
                    val ids = (0 until count).joinToString(",") { "\"gen-${UUID.randomUUID()}\"" }
                    replyJson(ex, 200, """{"kind":"drive#generatedIds","space":"drive","ids":[$ids]}""")
                }

                method == "POST" && path == "/drive/v3/files" -> {
                    val body = Json.parseToJsonElement(ex.requestBody.readBytes().toString(Charsets.UTF_8)).jsonObject
                    val wanted = (body["id"] as? JsonPrimitive)?.contentOrNull
                    // A second create with an id already in use is refused, never a second folder.
                    if (wanted != null && synchronized(files) { files.containsKey(wanted) }) {
                        replyJson(ex, 409, """{"error":{"errors":[{"reason":"fileIdInUse"}],"code":409}}""")
                        return
                    }
                    val name = (body["name"] as? JsonPrimitive)?.contentOrNull.orEmpty()
                    val mime = (body["mimeType"] as? JsonPrimitive)?.contentOrNull ?: "application/octet-stream"
                    val parent = (body["parents"] as? JsonArray)?.firstOrNull()?.let { (it as? JsonPrimitive)?.contentOrNull }
                    val props = parseAppProperties(body["appProperties"] as? JsonObject)
                    val color = (body["folderColorRgb"] as? JsonPrimitive)?.contentOrNull
                    val id = wanted ?: "fld-${nextId.getAndIncrement()}"
                    if (wanted != null) nextId.getAndIncrement()
                    val created = "2026-11-30T10:00:%02dZ".format(nextId.get() % 60)
                    val stored = Stored(
                        id = id,
                        parentId = parent,
                        name = name,
                        mimeType = mime,
                        createdTime = created,
                        appProperties = props,
                        folderColorRgb = color,
                    )
                    synchronized(files) { files[id] = stored; this.created += id }
                    if (loseFolderCreateAnswers > 0) {
                        loseFolderCreateAnswers -= 1
                        reply(ex, 503)
                        return
                    }
                    replyJson(ex, 200, fileJson(stored, forUploadResponse = false).toString())
                }

                method == "POST" && path == "/upload/drive/v3/files" -> {
                    val raw = ex.requestBody.readBytes()
                    if (query["uploadType"] == "multipart") {
                        val ct = ex.requestHeaders.getFirst("Content-Type").orEmpty()
                        val boundary = ct.substringAfter("boundary=", "").trim()
                        val delim = "--$boundary".toByteArray(Charsets.UTF_8)
                        val sep = "\r\n\r\n".toByteArray(Charsets.UTF_8)
                        val parts = ArrayList<ByteArray>()
                        var pos = indexOfBytes(raw, delim, 0)
                        while (pos >= 0) {
                            val after = pos + delim.size
                            if (after + 1 < raw.size && raw[after] == '-'.code.toByte() && raw[after + 1] == '-'.code.toByte()) break
                            val next = indexOfBytes(raw, delim, after)
                            if (next < 0) break
                            val end = if (next >= 2 && raw[next - 2] == '\r'.code.toByte() && raw[next - 1] == '\n'.code.toByte()) next - 2 else next
                            val headerEnd = indexOfBytes(raw, sep, after)
                            if (headerEnd in after until end) {
                                parts += raw.copyOfRange(headerEnd + sep.size, end)
                            }
                            pos = next
                        }
                        if (parts.size != 2) { reply(ex, 400); return }
                        val body = Json.parseToJsonElement(parts[0].toString(Charsets.UTF_8)).jsonObject
                        val name = (body["name"] as? JsonPrimitive)?.contentOrNull.orEmpty()
                        val desc = (body["description"] as? JsonPrimitive)?.contentOrNull
                        val parents = (body["parents"] as? JsonArray)?.firstOrNull()?.let { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
                        val props = parseAppProperties(body["appProperties"] as? JsonObject)
                        val seq = nextId.getAndIncrement()
                        val id = "drv-$seq"
                        val omitUploadOnly = omitSha256OnNextUploadOnly
                        omitSha256OnNextUploadOnly = false
                        val omitAlways = omitSha256AlwaysOnNextUpload
                        omitSha256AlwaysOnNextUpload = false
                        val stored = Stored(
                            id = id,
                            parentId = parents,
                            name = name,
                            description = desc,
                            bytes = parts[1],
                            createdTime = "2026-11-30T12:00:%02dZ".format(seq % 60),
                            appProperties = props,
                            omitSha256OnUploadOnly = omitUploadOnly,
                            omitSha256Always = omitAlways,
                        )
                        synchronized(files) { files[id] = stored; this.created += id }
                        replyJson(ex, 200, fileJson(stored, forUploadResponse = true).toString())
                        return
                    }
                    val body = Json.parseToJsonElement(raw.toString(Charsets.UTF_8)).jsonObject
                    val name = (body["name"] as? JsonPrimitive)?.contentOrNull.orEmpty()
                    val desc = (body["description"] as? JsonPrimitive)?.contentOrNull
                    val parents = (body["parents"] as? JsonArray)?.firstOrNull()?.let { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
                    val props = parseAppProperties(body["appProperties"] as? JsonObject)
                    val totalSize = ex.requestHeaders.getFirst("X-Upload-Content-Length")?.toLongOrNull() ?: 0L
                    val sid = "s${nextId.getAndIncrement()}"
                    synchronized(sessions) {
                        sessions[sid] = Session(parents, name, desc, props, totalSize)
                    }
                    reply(ex, 200, headers = mapOf("Location" to "$baseUrl/upload-session/$sid"))
                }

                method == "PUT" && path.startsWith("/upload-session/") -> {
                    val sid = path.removePrefix("/upload-session/")
                    val session = synchronized(sessions) { sessions[sid] }
                    if (session == null) {
                        ex.requestBody.readBytes()
                        reply(ex, 404)
                        return
                    }
                    val range = ex.requestHeaders.getFirst("Content-Range") ?: ""
                    val chunk = ex.requestBody.readBytes()
                    if (range.startsWith("bytes */") && session.totalSize > 0L) {
                        val size = session.buffer.size()
                        if (size == 0) reply(ex, 308) else reply(ex, 308, headers = mapOf("Range" to "bytes=0-${size - 1}"))
                        return
                    }
                    session.buffer.write(chunk)
                    val cur = session.buffer.size().toLong()
                    if (cur < session.totalSize) {
                        reply(ex, 308, headers = mapOf("Range" to "bytes=0-${cur - 1}"))
                    } else {
                        val bytes = session.buffer.toByteArray()
                        val seq = nextId.getAndIncrement()
                        val id = "drv-$seq"
                        val omitUploadOnly = omitSha256OnNextUploadOnly
                        omitSha256OnNextUploadOnly = false
                        val omitAlways = omitSha256AlwaysOnNextUpload
                        omitSha256AlwaysOnNextUpload = false
                        val stored = Stored(
                            id = id,
                            parentId = session.folderId,
                            name = session.name,
                            description = session.description,
                            bytes = bytes,
                            createdTime = "2026-11-30T12:00:%02dZ".format(seq % 60),
                            appProperties = session.appProperties,
                            omitSha256OnUploadOnly = omitUploadOnly,
                            omitSha256Always = omitAlways,
                        )
                        synchronized(files) { files[id] = stored; this.created += id }
                        synchronized(sessions) { sessions.remove(sid) }
                        replyJson(ex, 200, fileJson(stored, forUploadResponse = true).toString())
                    }
                }

                method == "GET" && path == "/drive/v3/files" -> {
                    query["orderBy"]?.let { seenListOrderBy += it }
                    val q = query["q"].orEmpty()
                    val pageSize = query["pageSize"]?.toIntOrNull() ?: 100
                    val offset = query["pageToken"]?.toIntOrNull() ?: 0
                    val list = if (forceEmptyList) {
                        emptyList()
                    } else {
                        val wantTrashed = when {
                            "trashed = true" in q -> true
                            "trashed = false" in q -> false
                            else -> null
                        }
                        val parentFilter = Regex("""'([^']+)' in parents""").find(q)?.groupValues?.get(1)
                        val nameFilter = Regex("""name = '([^']+)'""").find(q)?.groupValues?.get(1)
                        val propMatch = Regex("""appProperties has \{ key='([^']+)' and value='([^']+)' \}""").find(q)
                        val propKey = propMatch?.groupValues?.get(1)
                        val propVal = propMatch?.groupValues?.get(2)

                        synchronized(files) {
                            files.values.filter { f ->
                                val parentOk = parentFilter == null || f.parentId == parentFilter
                                val trashedOk = wantTrashed == null || f.trashed == wantTrashed
                                val matchOk = if (" or name = '" in q && nameFilter != null && propKey != null) {
                                    f.appProperties[propKey] == propVal || f.name == nameFilter
                                } else {
                                    (nameFilter == null || f.name == nameFilter) &&
                                        (propKey == null || f.appProperties[propKey] == propVal)
                                }
                                // If parent folder itself is trashed, Drive hides its children from trashed=false listings.
                                val parentTrashed = f.parentId?.let { files[it]?.trashed } == true
                                val effectiveTrashedOk = if (wantTrashed == false && parentFilter != null && parentTrashed) false else trashedOk
                                parentOk && matchOk && effectiveTrashedOk
                            }.sortedBy { DriveFormat.date(it.createdTime) ?: Instant.EPOCH }
                        }
                    }
                    val slice = list.drop(offset).take(pageSize)
                    val nextOffset = offset + slice.size
                    val nextToken = if (nextOffset < list.size) nextOffset.toString() else null
                    val obj = linkedMapOf<String, JsonElement>(
                        "files" to JsonArray(slice.map { fileJson(it, forUploadResponse = false) }),
                    )
                    if (nextToken != null) obj["nextPageToken"] = JsonPrimitive(nextToken)
                    replyJson(ex, 200, JsonObject(obj).toString())
                }

                method == "GET" && path.startsWith("/drive/v3/files/") -> {
                    val id = path.removePrefix("/drive/v3/files/")
                    val stored = synchronized(files) { files[id] }
                    if (stored == null) {
                        reply(ex, 404)
                        return
                    }
                    if (query["alt"] == "media") {
                        val rangeHeader = ex.requestHeaders.getFirst("Range")
                        if (rangeHeader != null && rangeHeader.startsWith("bytes=")) {
                            val parts = rangeHeader.removePrefix("bytes=").split("-")
                            val start = parts[0].toInt()
                            val end = parts[1].toInt().coerceAtMost(stored.bytes.size - 1)
                            reply(ex, 206, stored.bytes.copyOfRange(start, end + 1))
                        } else {
                            reply(ex, 200, stored.bytes)
                        }
                    } else {
                        var json = fileJson(stored, forUploadResponse = false)
                        if (checksumLateForReads > 0 && stored.mimeType != "application/vnd.google-apps.folder") {
                            checksumLateForReads -= 1
                            json = JsonObject(json - "sha256Checksum")
                        }
                        replyJson(ex, 200, json.toString())
                    }
                }

                method == "POST" && path.startsWith("/drive/v3/files/") &&
                    ex.requestHeaders.getFirst("X-HTTP-Method-Override") == "PATCH" -> {
                    val id = path.removePrefix("/drive/v3/files/")
                    val body = Json.parseToJsonElement(ex.requestBody.readBytes().toString(Charsets.UTF_8)).jsonObject
                    synchronized(files) {
                        val f = files[id] ?: return reply(ex, 404)
                        (body["name"] as? JsonPrimitive)?.contentOrNull?.let { f.name = it }
                        (body["appProperties"] as? JsonObject)?.let { props ->
                            val next = f.appProperties.toMutableMap()
                            for ((k, v) in props) {
                                val value = (v as? JsonPrimitive)?.contentOrNull
                                if (value == null) next.remove(k) else next[k] = value
                            }
                            f.appProperties = next
                        }
                    }
                    replyJson(ex, 200, """{"id":"$id"}""")
                }

                method == "GET" && path == "/drive/v3/changes/startPageToken" -> {
                    val token = synchronized(snapshots) { snapshots += state() to synchronized(files) { created.size }; snapshots.size - 1 }
                    replyJson(ex, 200, """{"startPageToken":"$token"}""")
                }

                method == "GET" && path == "/drive/v3/changes" -> {
                    val snap = synchronized(snapshots) { query["pageToken"]?.toIntOrNull()?.let { snapshots.getOrNull(it) } }
                    if (snap == null || forgetChangeTokens) return reply(ex, 404)
                    val (old, madeBefore) = snap
                    val now = state()
                    val madeSince = synchronized(files) { created.drop(madeBefore) }
                    val changes = ArrayList<String>()
                    for (id in (old.keys + madeSince) - now.keys) changes += """{"fileId":"$id","removed":true}"""
                    for ((id, st) in now) if (old[id] != st) {
                        changes += """{"fileId":"$id","removed":false,"file":{"trashed":${st.first},"parents":["${st.second}"]}}"""
                    }
                    val token = synchronized(snapshots) { snapshots += now to synchronized(files) { created.size }; snapshots.size - 1 }
                    replyJson(ex, 200, """{"changes":[${changes.joinToString(",")}],"newStartPageToken":"$token"}""")
                }

                method == "DELETE" && path.startsWith("/drive/v3/files/") -> {
                    val id = path.removePrefix("/drive/v3/files/")
                    val removed = synchronized(files) { files.remove(id) }
                    reply(ex, if (removed != null) 204 else 404)
                }

                else -> reply(ex, 404)
            }
        }

        private fun parseAppProperties(obj: JsonObject?): Map<String, String> =
            obj?.entries?.mapNotNull { (k, v) -> (v as? JsonPrimitive)?.contentOrNull?.let { k to it } }?.toMap().orEmpty()

        private fun fileJson(s: Stored, forUploadResponse: Boolean): JsonObject {
            val map = linkedMapOf<String, JsonElement>(
                "id" to JsonPrimitive(s.id),
                "name" to JsonPrimitive(s.name),
                "createdTime" to JsonPrimitive(s.createdTime),
                "trashed" to JsonPrimitive(s.trashed),
            )
            if (s.mimeType != "application/vnd.google-apps.folder") {
                map["size"] = JsonPrimitive(s.bytes.size.toString())
                val omitSha = s.omitSha256Always || (forUploadResponse && s.omitSha256OnUploadOnly)
                if (!omitSha) {
                    map["sha256Checksum"] = JsonPrimitive(sha256Hex(s.bytes))
                }
            }
            if (s.description != null) {
                map["description"] = JsonPrimitive(s.description)
            }
            if (s.appProperties.isNotEmpty()) {
                map["appProperties"] = JsonObject(s.appProperties.mapValues { JsonPrimitive(it.value) })
            }
            if (s.parentId != null) {
                map["parents"] = JsonArray(listOf(JsonPrimitive(s.parentId!!)))
            }
            return JsonObject(map)
        }

        private fun parseQuery(raw: String?): Map<String, String> {
            if (raw.isNullOrBlank()) return emptyMap()
            return raw.split("&").mapNotNull { pair ->
                val idx = pair.indexOf('=')
                if (idx < 0) null
                else URLDecoder.decode(pair.substring(0, idx), "UTF-8") to URLDecoder.decode(pair.substring(idx + 1), "UTF-8")
            }.toMap()
        }

        private fun reply(ex: HttpExchange, code: Int, body: ByteArray = ByteArray(0), headers: Map<String, String> = emptyMap()) {
            for ((k, v) in headers) ex.responseHeaders.set(k, v)
            if (body.isEmpty()) {
                ex.sendResponseHeaders(code, -1)
                ex.close()
            } else {
                ex.sendResponseHeaders(code, body.size.toLong())
                ex.responseBody.use { it.write(body) }
            }
        }

        private fun sha256Hex(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        private fun replyJson(ex: HttpExchange, code: Int, json: String, headers: Map<String, String> = emptyMap()) =
            reply(
                ex,
                code,
                json.toByteArray(Charsets.UTF_8),
                headers + ("Content-Type" to "application/json; charset=UTF-8"),
            )
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun unhex(s: String): ByteArray {
        val out = ByteArray(s.length / 2)
        for (i in out.indices) {
            out[i] = s.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
        return out
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }

    private fun parseError(name: String): StorageError = when (name) {
        "authExpired" -> StorageError.AuthExpired
        "authRevoked" -> StorageError.AuthRevoked
        "quotaExceeded" -> StorageError.QuotaExceeded
        "networkUnavailable" -> StorageError.NetworkUnavailable
        "transientServerError" -> StorageError.TransientServerError
        "integrityMismatch" -> StorageError.IntegrityMismatch
        "notFound" -> StorageError.NotFound
        "refused" -> StorageError.Refused
        "noLibrary" -> StorageError.NoLibrary
        "libraryUnavailable" -> StorageError.LibraryUnavailable
        else -> StorageError.Cancelled
    }

    @Test
    fun passesSharedProviderConformanceVectors() = runBlocking<Unit> {
        val file = File(System.getProperty("lelvo.vectors"), "provider-conformance.json")
        val root = Json.parseToJsonElement(file.readText()).jsonObject
        val scenarios = root.getValue("scenarios").jsonArray

        for (element in scenarios) {
            val scenario = element.jsonObject
            if (scenario["fakeOnly"]?.jsonPrimitive?.booleanOrNull == true) continue
            FakeDriveServer().use { server ->
                server.seedFolder("folder-conf")
                val auth = FakeDriveAuth()
                val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl, chunkSizeBytes = 1024)
                val provider = DriveProvider(http = http, auth = auth, folderId = "folder-conf")
                playScenario(scenario, provider)
            }
        }
    }

    private suspend fun playScenario(scenario: JsonObject, provider: DriveProvider) {
        val scenarioName = scenario.getValue("name").jsonPrimitive.content
        val steps = scenario.getValue("steps").jsonArray
        val refs = LinkedHashMap<String, ObjectRef>()
        val sent = LinkedHashMap<String, Pair<OutgoingObject, StoredObject>>()

        fun namesOf(found: Collection<ObjectRef>): List<String> =
            found.mapNotNull { ref -> refs.entries.firstOrNull { it.value == ref }?.key }

        for (stepElement in steps) {
            val step = stepElement.jsonObject
            val op = step.getValue("op").jsonPrimitive.content
            val where = "$scenarioName / $op"
            when (op) {
                "put" -> {
                    val data = unhex(step["hex"]?.jsonPrimitive?.content ?: "")
                    val tmp = tempDir.resolve("drv-${UUID.randomUUID()}.cg").toFile()
                    tmp.writeBytes(data)
                    try {
                        val out = OutgoingObject(
                            name = DriveFormat.newObjectName(),
                            file = tmp,
                            size = data.size.toLong(),
                            meta = ObjectMeta.Caption("CG1E:test"),
                            sha256 = sha256Hex(data),
                        )
                        val stored = provider.put(out) {}
                        assertEquals(StorageKind.OwnCloud, stored.ref.provider, where)
                        val alias = step.getValue("as").jsonPrimitive.content
                        refs[alias] = stored.ref
                        sent[alias] = out to stored
                    } finally {
                        tmp.delete()
                    }
                }

                "confirm" -> {
                    val refName = step.getValue("ref").jsonPrimitive.content
                    val pair = assertNotNull(sent[refName], where)
                    val want = step.getValue("expect").jsonPrimitive.boolean
                    assertEquals(want, StorageConfirmation.confirms(pair.second, pair.first, requireChecksum = provider.limits.requiresChecksum), where)
                }

                "listAll" -> {
                    val pageSize = step["pageSize"]?.jsonPrimitive?.int ?: 100
                    val all = mutableListOf<ObjectRef>()
                    var cursor: ListCursor? = null
                    do {
                        val page = provider.list(after = cursor, pageSize = pageSize)
                        all += page.objects.map { it.ref }
                        cursor = page.next
                    } while (cursor != null)
                    val want = step.getValue("expect").jsonArray.map { it.jsonPrimitive.content }
                    assertEquals(want, namesOf(all), where)
                }

                "read" -> {
                    val refName = step.getValue("ref").jsonPrimitive.content
                    val ref = assertNotNull(refs[refName], where)
                    val from = step.getValue("from").jsonPrimitive.long
                    val to = step.getValue("to").jsonPrimitive.long
                    val expectError = step["expectError"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.content
                    try {
                        val got = provider.read(ref, range = from until to, priority = 32)
                        assertNull(expectError, where)
                        assertEquals(step.getValue("expectHex").jsonPrimitive.content, hex(got), where)
                    } catch (e: StorageError) {
                        assertEquals(parseError(expectError ?: ""), e, where)
                    }
                }

                "delete" -> {
                    val toDelete = (step["refs"] as? JsonArray).orEmpty().mapNotNull { refs[it.jsonPrimitive.content] }
                    provider.delete(toDelete)
                }

                "exists" -> {
                    val toCheck = (step["refs"] as? JsonArray).orEmpty().mapNotNull { refs[it.jsonPrimitive.content] }
                    val found = provider.exists(toCheck)
                    val want = step.getValue("expect").jsonArray.map { it.jsonPrimitive.content }.toSet()
                    assertEquals(want, namesOf(found).toSet(), where)
                }

                "describe" -> {
                    val refName = step.getValue("ref").jsonPrimitive.content
                    val ref = assertNotNull(refs[refName], where)
                    val expectSize = step["expectSize"]?.takeUnless { it is JsonNull }?.jsonPrimitive?.long
                    val info = provider.describe(ref)
                    assertEquals(expectSize, info?.size, where)
                }

                else -> fail("$where: unknown op")
            }
        }
    }

    @Test
    fun libraryLayoutCreatesRootLibraryColorAndReadmeAndReusesRoot() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl)
            val staging = tempDir.resolve("staging").toFile()

            val lib1 = DriveProvider.createLibrary(http, "Family Photos", staging)
            val lib2 = DriveProvider.createLibrary(http, "", staging)

            assertEquals("Family Photos", lib1.title)
            assertEquals(DriveFormat.DEFAULT_LIBRARY_TITLE, lib2.title)
            assertTrue(DriveFormat.isLibraryId(lib1.libraryId))
            assertTrue(DriveFormat.isLibraryId(lib2.libraryId))
            assertTrue(lib1.libraryId != lib2.libraryId)

            val roots = server.files.values.filter { it.appProperties[DriveFormat.Tag.KIND] == DriveFormat.Tag.ROOT }
            assertEquals(1, roots.size, "Root Lelvo folder must be created once and reused")
            val root = roots.single()
            assertEquals(DriveFormat.ROOT_FOLDER_NAME, root.name)
            assertEquals(DriveFormat.FOLDER_COLOR, root.folderColorRgb)

            val libFolder1 = assertNotNull(server.files[lib1.folderId])
            assertEquals(root.id, libFolder1.parentId)
            assertEquals(DriveFormat.FOLDER_COLOR, libFolder1.folderColorRgb)
            assertEquals(DriveFormat.Tag.LIBRARY, libFolder1.appProperties[DriveFormat.Tag.KIND])
            assertEquals(lib1.libraryId, libFolder1.appProperties[DriveFormat.Tag.LIBRARY_ID])

            val readmes = server.files.values.filter {
                it.parentId == lib1.folderId && it.appProperties[DriveFormat.Tag.KIND] == DriveFormat.Tag.README
            }
            assertEquals(1, readmes.size)
            assertEquals(DriveFormat.READ_ME_NAME, readmes.single().name)

            // Read-me has lelvoKind=readme so it must never appear in object listings.
            val provider = DriveProvider(http, auth, folderId = lib1.folderId)
            assertTrue(provider.list(null, 100).objects.isEmpty())
            assertTrue(server.seenListOrderBy.all { it == "createdTime" })

            assertEquals(listOf(lib1, lib2), DriveProvider.libraries(http))
        }
    }

    @Test
    fun renamedOrMovedLibraryIsStillFoundByAppPropertiesAndUntaggedFoldersIgnored() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl)
            val staging = tempDir.resolve("staging").toFile()

            val lib = DriveProvider.createLibrary(http, "My Photos", staging)
            // User renames and moves the library folder anywhere in My Drive.
            val folder = assertNotNull(server.files[lib.folderId])
            folder.name = "Renamed Archive"
            folder.parentId = "some-other-user-folder"

            // Untagged folder with the default name, and a folder missing a valid libraryId, must be ignored.
            server.seedFolder("untagged-1", name = DriveFormat.DEFAULT_LIBRARY_TITLE, appProperties = emptyMap())
            server.seedFolder("bad-id-1", name = DriveFormat.DEFAULT_LIBRARY_TITLE, appProperties = mapOf(DriveFormat.Tag.KIND to DriveFormat.Tag.LIBRARY))
            server.seedFolder(
                "bad-id-2",
                name = DriveFormat.DEFAULT_LIBRARY_TITLE,
                appProperties = mapOf(DriveFormat.Tag.KIND to DriveFormat.Tag.LIBRARY, DriveFormat.Tag.LIBRARY_ID to "NOT-HEX"),
            )

            val found = DriveProvider.libraries(http)
            assertEquals(1, found.size)
            assertEquals(lib.folderId, found.single().folderId)
            assertEquals(lib.libraryId, found.single().libraryId)
            assertEquals("Renamed Archive", found.single().title)

            val provider = DriveProvider(http, auth, folderId = lib.folderId)
            assertEquals("Renamed Archive", provider.title())
        }
    }

    @Test
    fun trashedLibraryStopsUploadsAndListsInLibrariesInTrash() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl)
            val staging = tempDir.resolve("staging").toFile()

            val lib = DriveProvider.createLibrary(http, "Holiday", staging)
            var now = Instant.parse("2026-11-30T12:00:00Z")
            val provider = DriveProvider(
                http = http,
                auth = auth,
                folderId = lib.folderId,
                hadItemsPreviously = { true },
                clock = { now },
            )

            // Upload succeeds while folder is usable (caches check for 60 s).
            val f1 = tempDir.resolve("a.cg").toFile().apply { writeBytes(byteArrayOf(1, 2, 3)) }
            provider.put(OutgoingObject(DriveFormat.newObjectName(), f1, 3, ObjectMeta.Caption("CG1E:a")))

            // User trashes the library folder in Drive.
            server.files[lib.folderId]!!.trashed = true

            // librariesInTrash finds it; libraries does not.
            assertTrue(DriveProvider.libraries(http).isEmpty())
            val trashedLibs = DriveProvider.librariesInTrash(http)
            assertEquals(1, trashedLibs.size)
            assertEquals(lib.folderId, trashedLibs.single().folderId)

            // Advance clock past 60 s TTL -> put must throw LibraryUnavailable and NOT upload anything.
            now = now.plusSeconds(61)
            val countBefore = server.files.size
            val f2 = tempDir.resolve("b.cg").toFile().apply { writeBytes(byteArrayOf(4, 5, 6)) }
            assertFailsWith<StorageError.LibraryUnavailable> {
                provider.put(OutgoingObject(DriveFormat.newObjectName(), f2, 3, ObjectMeta.Caption("CG1E:b")))
            }
            assertEquals(countBefore, server.files.size, "No file may land in a trashed library folder")

            // Listing a trashed library that had items throws LibraryUnavailable (never "all deleted").
            assertFailsWith<StorageError.LibraryUnavailable> {
                provider.list(null, 100)
            }
        }
    }

    @Test
    fun headerRoundTripCrlfOldestWinsAndNeverReplaced() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-hdr")
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl)
            val provider = DriveProvider(http = http, auth = auth, folderId = "folder-hdr")

            assertNull(provider.readHeader())
            val lines = listOf("#cloudgallery-library cg:2;e2e:1;a2:3,65536,1;s:AA==;wk:BB==;rk:CC==")
            val stored = provider.writeHeader(lines, tempDir.toFile())
            assertEquals(DriveFormat.Tag.HEADER, server.files[stored.id]?.appProperties?.get(DriveFormat.Tag.KIND))

            assertEquals(lines, provider.readHeader()?.lines)

            // Header must never be replaced (§10.1).
            assertFailsWith<StorageError.Refused> {
                provider.writeHeader(lines, tempDir.toFile())
            }

            // library.cg must not show up in object listings.
            val page = provider.list(after = null, pageSize = 100)
            assertTrue(page.objects.isEmpty())
            assertNull(page.next)

            // CRLF + oldest-in-object-order test: seed an earlier tagged header with CRLF lines.
            server.seedFile(
                id = "hdr-oldest",
                parentId = "folder-hdr",
                name = "renamed-header.cg",
                bytes = "#cloudgallery-library cg:2;e2e:1;old\r\n\n  #cloudgallery-library cg:1;e2e:1;legacy  \r\n".toByteArray(),
                createdTime = "2026-11-30T09:00:00Z",
                appProperties = mapOf(DriveFormat.Tag.KIND to DriveFormat.Tag.HEADER),
            )
            assertEquals(
                listOf("#cloudgallery-library cg:2;e2e:1;old", "#cloudgallery-library cg:1;e2e:1;legacy"),
                provider.readHeader()?.lines,
            )
        }
    }

    // F9: deleted in Drive outside Lelvo.

    @Test
    fun changesFindFilesDeletedTrashedOrMovedOutsideThisApp() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-f9")
            val auth = FakeDriveAuth()
            val provider = DriveProvider(
                http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl), auth = auth,
                folderId = "folder-f9", ownDeletes = java.util.Collections.synchronizedSet(HashSet()),
            )
            val (none, start) = provider.goneSince(null)!!
            assertTrue(none.isEmpty())
            val refs = (0 until 5).map { i ->
                val f = File(tempDir.toFile(), "f9-$i").apply { writeBytes(byteArrayOf(i.toByte())) }
                provider.put(OutgoingObject(DriveFormat.newObjectName(), f, 1, ObjectMeta.Caption("CG1E:x"), sha256 = sha256Hex(f.readBytes()))) {}.ref
            }
            synchronized(server.files) { server.files.remove(refs[0].id) }
            server.files[refs[1].id]!!.trashed = true
            server.files[refs[2].id]!!.parentId = "somewhere-else"
            provider.delete(listOf(refs[3]))
            val (gone, next) = provider.goneSince(start)!!
            assertEquals(setOf(refs[0].id, refs[1].id, refs[2].id), gone)
            assertTrue(provider.goneSince(next)!!.first.isEmpty())
            server.forgetChangeTokens = true
            assertNull(provider.goneSince(next))
        }
    }

    // F8: many files checked in a few calls.

    @Test
    fun manyFilesAreDescribedWithOneListingNotACallEach() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val provider = f1Provider(server, "folder-f8")
            val refs = (0 until 60).map { i ->
                val f = File(tempDir.toFile(), "f8-$i").apply { writeBytes(byteArrayOf(i.toByte(), 1, 2)) }
                provider.put(OutgoingObject(DriveFormat.newObjectName(), f, 3, ObjectMeta.Caption("CG1E:x"), sha256 = sha256Hex(f.readBytes()))) {}.ref
            }
            synchronized(server.files) { server.files.remove(refs[7].id) }
            server.files[refs[40].id]!!.trashed = true
            val before = server.requests.size
            val found = provider.describeAll(refs)
            assertEquals(1, server.requests.size - before)
            assertEquals(58, found.size)
            assertNull(found[refs[7]])
            assertNull(found[refs[40]])
            assertEquals(3L, found[refs[0]]?.size)
            assertEquals(refs.toSet() - refs[7] - refs[40], provider.exists(refs))
            assertEquals(2, server.requests.size - before)
        }
    }

    // F1: the header's second copy (CLOUD_FORMAT §10.1).

    private val f1Lines = listOf("#cloudgallery-library cg:2;e2e:1;a2:2,19456,1;s:QUFB;wk:" + "Qk".repeat(40) + ";rk:" + "Q0".repeat(40))

    private fun FakeDriveServer.headerFileId(): String? = synchronized(files) {
        files.values.firstOrNull { it.appProperties[DriveFormat.Tag.KIND] == DriveFormat.Tag.HEADER && !it.trashed }?.id
    }

    private fun f1Provider(server: FakeDriveServer, folder: String): DriveProvider {
        server.seedFolder(folder)
        val auth = FakeDriveAuth()
        return DriveProvider(http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl), auth = auth, folderId = folder)
    }

    @Test
    fun libraryStillOpensAfterTheUserDeletesTheHeaderFile() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val provider = f1Provider(server, "folder-f1a")
            provider.writeHeader(f1Lines, tempDir.toFile())
            assertEquals(f1Lines, DriveFormat.HeaderCopy.lines(server.files["folder-f1a"]!!.appProperties))
            synchronized(server.files) { server.files.remove(server.headerFileId()!!) }
            assertEquals(f1Lines, provider.readHeader()?.lines)
            assertFailsWith<StorageError.Refused> { provider.writeHeader(listOf("cg:2;e2e:1;other"), tempDir.toFile()) }
        }
    }

    @Test
    fun trashedHeaderFileIsPutBackAndAnEditedCopyIsNeverRead() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val provider = f1Provider(server, "folder-f1b")
            provider.writeHeader(f1Lines, tempDir.toFile())
            server.files[server.headerFileId()!!]!!.trashed = true
            assertEquals(DriveProvider.HeaderRepair(file = true, copy = false), provider.repairHeader(f1Lines, tempDir.toFile()))
            assertEquals(f1Lines, provider.readHeader()?.lines)
            assertEquals(DriveProvider.HeaderRepair(file = false, copy = false), provider.repairHeader(f1Lines, tempDir.toFile()))
            // An edited chunk is never read as a shorter header.
            synchronized(server.files) { server.files.remove(server.headerFileId()!!) }
            val folder = server.files["folder-f1b"]!!
            folder.appProperties = folder.appProperties + (DriveFormat.HeaderCopy.key(1) to "changed")
            assertNull(provider.readHeader())
        }
    }

    @Test
    fun olderLibraryGetsTheCopyAndAnotherHeaderIsNeverWritten() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val provider = f1Provider(server, "folder-f1c")
            provider.writeHeader(f1Lines, tempDir.toFile())
            val folder = server.files["folder-f1c"]!!
            folder.appProperties = folder.appProperties.filterKeys { !it.startsWith(DriveFormat.HeaderCopy.KEY_PREFIX) }
            assertEquals(DriveProvider.HeaderRepair(file = false, copy = true), provider.repairHeader(f1Lines, tempDir.toFile()))
            assertEquals(f1Lines, DriveFormat.HeaderCopy.lines(folder.appProperties))
            // File gone, copy holds another header: keep out.
            synchronized(server.files) { server.files.remove(server.headerFileId()!!) }
            assertEquals(DriveProvider.HeaderRepair(file = false, copy = false), provider.repairHeader(listOf("cg:2;e2e:1;other"), tempDir.toFile()))
            assertNull(server.headerFileId())
        }
    }

    @Test
    fun repairWithARealHeaderPutsBackTheSameText() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val provider = f1Provider(server, "folder-f1d")
            // Any bytes do for the key derivation here: only the header's shape matters.
            val argon = app.lelvo.core.crypto.Argon2id { _, salt, _, _, _, length -> ByteArray(length) { salt[it % salt.size] } }
            val header = app.lelvo.core.format.LibraryHeader.newLibrary("made up", argon).header
            val written = header.messageText.lines().filter { it.isNotBlank() }
            provider.writeHeader(written, tempDir.toFile())
            synchronized(server.files) { server.files.remove(server.headerFileId()!!) }
            val held = header.messageText.lines().filter { it.isNotBlank() }
            assertTrue(held != written)
            assertEquals(DriveProvider.HeaderRepair(file = true, copy = false), provider.repairHeader(held, tempDir.toFile()))
            assertEquals(written, DriveFormat.headerLines(server.files[server.headerFileId()!!]!!.bytes))
        }
    }

    @Test
    fun missingSha256AsksForAboutSevenSecondsElseDeletesAndThrowsIntegrityMismatch() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-sha")
            val auth = FakeDriveAuth()
            val waits = CopyOnWriteArrayList<Long>()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl, sleeper = { waits.add(it) })
            val provider = DriveProvider(http, auth, folderId = "folder-sha")

            // Case 1: upload response omits sha256Checksum, but immediate GET /files/{id} returns it -> confirmed!
            server.omitSha256OnNextUploadOnly = true
            val data1 = byteArrayOf(10, 20, 30, 40)
            val f1 = tempDir.resolve("ok.cg").toFile().apply { writeBytes(data1) }
            val out1 = OutgoingObject(DriveFormat.newObjectName(), f1, 4, ObjectMeta.Caption("CG1E:ok"), sha256 = sha256Hex(data1))
            val stored1 = provider.put(out1)
            assertEquals(sha256Hex(data1), stored1.sha256)
            assertTrue(StorageConfirmation.confirms(stored1, out1, requireChecksum = true))

            // Case 2: both upload response and re-fetch omit sha256Checksum -> delete and throw IntegrityMismatch!
            server.omitSha256AlwaysOnNextUpload = true
            val data2 = byteArrayOf(50, 60, 70, 80)
            val f2 = tempDir.resolve("missing.cg").toFile().apply { writeBytes(data2) }
            val out2 = OutgoingObject(DriveFormat.newObjectName(), f2, 4, ObjectMeta.Caption("CG1E:no"), sha256 = sha256Hex(data2))
            assertFailsWith<StorageError.IntegrityMismatch> {
                provider.put(out2)
            }
            assertEquals(listOf(1_000L, 2_000L, 4_000L), waits.toList(), "Asked again for about 7 s before giving up")
            // The unconfirmed file must have been deleted from Drive.
            val listed = provider.list(null, 100).objects
            assertEquals(listOf(stored1.ref), listed.map { it.ref })
        }
    }

    /** EDGE_CASES F3: Drive can take a few seconds to work the checksum out. A good upload is never deleted for that. */
    @Test
    fun lateChecksumIsWaitedForNotDeleted() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-late")
            val auth = FakeDriveAuth()
            val waits = CopyOnWriteArrayList<Long>()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl, sleeper = { waits.add(it) })
            val provider = DriveProvider(http, auth, folderId = "folder-late")
            server.omitSha256OnNextUploadOnly = true
            server.checksumLateForReads = 2
            val data = byteArrayOf(1, 2, 3, 4, 5)
            val f = tempDir.resolve("late.cg").toFile().apply { writeBytes(data) }
            val out = OutgoingObject(DriveFormat.newObjectName(), f, 5, ObjectMeta.Caption("CG1E:late"), sha256 = sha256Hex(data))
            val stored = provider.put(out)
            assertEquals(sha256Hex(data), stored.sha256)
            assertEquals(listOf(1_000L, 2_000L), waits.toList())
            assertEquals(listOf(stored.ref), provider.list(null, 100).objects.map { it.ref })
        }
    }

    /**
     * EDGE_CASES F2: the network drops after Drive made the folder but before the answer arrived. The create is sent
     * again and must not make a second folder (rclone: duplicate folders).
     */
    @Test
    fun lostAnswerOnCreateMakesNoDuplicateFolder() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl, sleeper = {})
            server.loseFolderCreateAnswers = 2
            val lib = DriveProvider.createLibrary(http, "Family", tempDir.resolve("staging").toFile())
            val roots = server.files.values.filter { it.appProperties[DriveFormat.Tag.KIND] == DriveFormat.Tag.ROOT }
            val libraries = server.files.values.filter { it.appProperties[DriveFormat.Tag.KIND] == DriveFormat.Tag.LIBRARY }
            assertEquals(1, roots.size)
            assertEquals(listOf(lib.folderId), libraries.map { it.id })
            assertEquals(listOf(lib), DriveProvider.libraries(http))
        }
    }

    @Test
    fun priorArtDuplicateFileNamesAreIndependentByObjectId() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-dup")
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl)
            val provider = DriveProvider(http = http, auth = auth, folderId = "folder-dup")

            val f1 = tempDir.resolve("one.cg").toFile().apply { writeBytes(byteArrayOf(1, 2, 3)) }
            val f2 = tempDir.resolve("two.cg").toFile().apply { writeBytes(byteArrayOf(4, 5, 6, 7)) }

            val s1 = provider.put(OutgoingObject("same.cg", f1, 3, ObjectMeta.Caption("CG1E:first")))
            val s2 = provider.put(OutgoingObject("same.cg", f2, 4, ObjectMeta.Caption("CG1E:second")))

            assertTrue(s1.ref.id != s2.ref.id)
            val listed = provider.list(after = null, pageSize = 100).objects
            assertEquals(setOf(s1.ref, s2.ref), listed.map { it.ref }.toSet())
            assertContentEquals(byteArrayOf(1, 2, 3), provider.read(s1.ref, 0L..2L, 32))
            assertContentEquals(byteArrayOf(4, 5, 6, 7), provider.read(s2.ref, 0L..3L, 32))

            provider.delete(listOf(s1.ref))
            assertEquals(setOf(s2.ref), provider.exists(listOf(s1.ref, s2.ref)))
        }
    }

    @Test
    fun priorArtEmptyListingGuardThrowsTransientWhenFolderStillUsable() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-1")
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl)
            server.forceEmptyList = true

            val emptyNew = DriveProvider(http, auth, folderId = "folder-1", hadItemsPreviously = { false })
            assertTrue(emptyNew.list(after = null, pageSize = 100).objects.isEmpty())

            val glitch = DriveProvider(http, auth, folderId = "folder-1", hadItemsPreviously = { true })
            assertFailsWith<StorageError.TransientServerError> {
                glitch.list(after = null, pageSize = 100)
            }
        }
    }

    @Test
    fun captionOver16KbIsRefusedAndBlankFolderThrowsNoLibrary() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-cap")
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl)
            val provider = DriveProvider(http, auth, folderId = "folder-cap")

            val f = tempDir.resolve("cap.cg").toFile().apply { writeBytes(byteArrayOf(1)) }
            val hugeCaption = "CG1E:" + "a".repeat(DriveFormat.MAX_CAPTION_BYTES + 1)
            assertFailsWith<StorageError.Refused> {
                provider.put(OutgoingObject(DriveFormat.newObjectName(), f, 1, ObjectMeta.Caption(hugeCaption)))
            }

            val unconfigured = DriveProvider(http, auth, folderId = "")
            assertFailsWith<StorageError.NoLibrary> {
                unconfigured.list(after = null, pageSize = 10)
            }
        }
    }

    @Test
    fun downloadAccountServerTimeAndSignOut() = runBlocking<Unit> {
        FakeDriveServer().use { server ->
            server.seedFolder("folder-ops")
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl, maxRetries = 0)
            val provider = DriveProvider(http, auth, folderId = "folder-ops")

            val payload = ByteArray(1234) { (it % 199).toByte() }
            val src = tempDir.resolve("src.cg").toFile().apply { writeBytes(payload) }
            val stored = provider.put(OutgoingObject(DriveFormat.newObjectName(), src, payload.size.toLong(), ObjectMeta.Caption("CG1E:dl")))

            val dst = tempDir.resolve("dst.cg").toFile()
            provider.download(stored.ref, dst)
            assertContentEquals(payload, dst.readBytes())

            val acct = provider.account()
            assertEquals("Test User", acct.displayName)
            assertEquals(16_106_127_360L - 1_073_741_824L, acct.freeBytes)

            val now = provider.serverTime(timeoutMs = 2_000L)
            assertNotNull(now)
            assertTrue(now.isAfter(Instant.EPOCH))

            server.failAbout = true
            assertNull(provider.serverTime(timeoutMs = 1_000L))

            provider.signOut()
            assertEquals(1, auth.signOutCount)
            assertFalse(auth.token != null)
        }
    }

    @Test
    fun writeInitialHeaderAndFastDiscoveryMinimizeRoundTrips() = runBlocking {
        FakeDriveServer().use { server ->
            val auth = FakeDriveAuth()
            val http = DriveHttp(auth, apiBaseUrl = server.baseUrl, uploadBaseUrl = server.baseUrl, maxRetries = 0)
            val staging = tempDir.resolve("staging-fast").toFile()

            val lib = DriveProvider.createLibrary(http, "FastCreate", staging, writeReadMe = false)
            // Pooled generateIds: 1 call covers both root and library folder creation.
            assertEquals(1, server.requests.count { it == "GET /drive/v3/files/generateIds" })

            val provider = DriveProvider(http, auth, folderId = lib.folderId)
            val f1Lines = listOf("#cloudgallery-library cg:1;e2e:1;it:600000;s:AAAAAAAAAAAAAAAAAAAAAA==;kc:BBBBBBBBBBBBBBBBBBBBBB==")
            server.requests.clear()
            provider.writeInitialHeader(f1Lines, staging)
            // Skips ensureFolderUsable() and readHeader(): only upload + PATCH appProperties.
            assertTrue(server.requests.none { it.startsWith("GET /drive/v3/files") })
            assertEquals(1, server.requests.count { it == "POST /upload/drive/v3/files" })
            assertEquals(1, server.requests.count { it.startsWith("POST /drive/v3/files/") })

            val discovered = DriveProvider.librariesWithDiscoveryInfo(http)
            assertEquals(1, discovered.size)
            assertEquals(true, discovered.first().header?.encrypted)

            // Empty/orphan folder checked with knownAppProperties makes only 1 combined header query.
            val orphan = DriveProvider.createLibrary(http, "Orphan", staging, writeReadMe = false)
            val orphanProvider = DriveProvider(http, auth, folderId = orphan.folderId)
            server.requests.clear()
            assertNull(orphanProvider.readHeader(knownAppProperties = emptyMap()))
            assertEquals(listOf("GET /drive/v3/files"), server.requests)
        }
    }
}

private fun indexOfBytes(haystack: ByteArray, needle: ByteArray, from: Int): Int {
    if (needle.isEmpty()) return from
    val limit = haystack.size - needle.size
    outer@ for (i in from.coerceAtLeast(0)..limit) {
        for (j in needle.indices) {
            if (haystack[i + j] != needle[j]) continue@outer
        }
        return i
    }
    return -1
}
