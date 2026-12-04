package app.lelvo.data.storage.drive

import app.lelvo.core.storage.StorageError
import app.lelvo.core.support.AppLog
import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.InetSocketAddress
import java.nio.file.Files
import java.security.MessageDigest
import java.time.Instant
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class DriveHttpTest {

    private fun withServer(
        handler: (HttpExchange) -> Unit,
        block: suspend (baseUrl: String) -> Unit,
    ) {
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { ex ->
            try {
                handler(ex)
            } catch (e: Throwable) {
                val msg = (e.message ?: "error").toByteArray()
                ex.sendResponseHeaders(500, msg.size.toLong())
                ex.responseBody.use { it.write(msg) }
            }
        }
        server.start()
        try {
            val baseUrl = "http://127.0.0.1:${server.address.port}"
            runBlocking { block(baseUrl) }
        } finally {
            server.stop(0)
        }
    }

    private fun reply(
        ex: HttpExchange,
        code: Int,
        body: ByteArray = ByteArray(0),
        headers: Map<String, String> = emptyMap(),
    ) {
        for ((k, v) in headers) ex.responseHeaders.set(k, v)
        if (body.isEmpty()) {
            ex.sendResponseHeaders(code, -1)
            ex.close()
        } else {
            ex.sendResponseHeaders(code, body.size.toLong())
            ex.responseBody.use { it.write(body) }
        }
    }

    private fun replyJson(
        ex: HttpExchange,
        code: Int,
        json: String,
        headers: Map<String, String> = emptyMap(),
    ) = reply(
        ex,
        code,
        json.toByteArray(Charsets.UTF_8),
        headers + ("Content-Type" to "application/json; charset=UTF-8"),
    )

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    @Test fun defaultChunkSizeIs8MiB() {
        assertEquals(8 * 1024 * 1024, DriveHttp.DEFAULT_CHUNK_SIZE_BYTES)
        assertEquals(0, DriveHttp.DEFAULT_CHUNK_SIZE_BYTES % (256 * 1024))
    }

    @Test fun aboutParsesQuotaDisplayNameAndServerDate() = withServer(
        handler = { ex ->
            assertEquals("GET", ex.requestMethod)
            assertTrue(ex.requestURI.path == "/drive/v3/about")
            assertEquals("Bearer ya29.fake-test-token-initial", ex.requestHeaders.getFirst("Authorization"))
            replyJson(
                ex,
                200,
                """{"user":{"displayName":"Alice"},"storageQuota":{"limit":"16106127360","usage":"4294967296"}}""",
                headers = mapOf("Date" to "Mon, 30 Nov 2026 12:00:00 GMT"),
            )
        },
    ) { baseUrl ->
        val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl)
        val before = Instant.now().minusSeconds(5)
        val about = http.about()
        val after = Instant.now().plusSeconds(5)
        assertEquals("Alice", about.displayName)
        assertEquals(16_106_127_360L, about.limitBytes)
        assertEquals(4_294_967_296L, about.usageBytes)
        assertEquals(16_106_127_360L - 4_294_967_296L, about.freeBytes)
        val serverTime = assertNotNull(about.serverTime)
        assertTrue(!serverTime.isBefore(before) && !serverTime.isAfter(after), "serverTime=$serverTime")
    }

    @Test fun createFolderReturnsFolderMeta() = withServer(
        handler = { ex ->
            if (ex.requestMethod == "GET" && ex.requestURI.path == "/drive/v3/files/generateIds") {
                replyJson(ex, 200, """{"ids":["folder-42"]}""")
            } else {
                assertEquals("POST", ex.requestMethod)
                val body = ex.requestBody.readBytes().toString(Charsets.UTF_8)
                assertTrue(body.contains("Lelvo Library"), body)
                assertTrue(body.contains("application/vnd.google-apps.folder"), body)
                // The create carries the id Drive gave out first, so a resend can't make a second folder.
                assertTrue(body.contains("\"id\":\"folder-42\""), body)
                replyJson(ex, 200, """{"id":"folder-42","name":"Lelvo Library","createdTime":"2026-11-30T10:00:00Z"}""")
            }
        },
    ) { baseUrl ->
        val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl)
        val folder = http.createFolder("Lelvo Library")
        assertEquals("folder-42", folder.id)
        assertEquals("Lelvo Library", folder.name)
        assertEquals(Instant.parse("2026-11-30T10:00:00Z"), folder.createdTime)
    }

    @Test fun resumableUploadMultiChunkAndResumeProbe() {
        val payload = ByteArray(2500) { i -> ((i * 31) and 0xFF).toByte() }
        val expectedSha = sha256Hex(payload)
        val tmpFile = Files.createTempFile("drive-upload", ".cg").toFile()
        tmpFile.writeBytes(payload)
        val received = ByteArrayOutputStream()
        val seenRanges = CopyOnWriteArrayList<String>()
        val caption = "CG1E:test-encrypted-caption-blob"

        try {
            withServer(
                handler = { ex ->
                    val path = ex.requestURI.path
                    when {
                        ex.requestMethod == "POST" && path == "/upload/drive/v3/files" -> {
                            val metaBody = ex.requestBody.readBytes().toString(Charsets.UTF_8)
                            assertTrue(metaBody.contains(caption), metaBody)
                            val sessionUrl = "http://${ex.localAddress.hostString}:${ex.localAddress.port}/upload-session/s1"
                            reply(ex, 200, headers = mapOf("Location" to sessionUrl))
                        }
                        ex.requestMethod == "PUT" && path == "/upload-session/s1" -> {
                            val range = ex.requestHeaders.getFirst("Content-Range") ?: ""
                            seenRanges += range
                            val chunk = ex.requestBody.readBytes()
                            if (range.startsWith("bytes */")) {
                                val current = received.size()
                                if (current == 0) {
                                    reply(ex, 308)
                                } else {
                                    reply(ex, 308, headers = mapOf("Range" to "bytes=0-${current - 1}"))
                                }
                            } else {
                                received.write(chunk)
                                val total = received.size()
                                if (total < payload.size) {
                                    reply(ex, 308, headers = mapOf("Range" to "bytes=0-${total - 1}"))
                                } else {
                                    replyJson(
                                        ex,
                                        200,
                                        """{"id":"file-99","name":"abc.cg","size":"${payload.size}","sha256Checksum":"$expectedSha","description":"$caption","createdTime":"2026-11-30T12:00:00Z"}""",
                                    )
                                }
                            }
                        }
                        else -> reply(ex, 404)
                    }
                },
            ) { baseUrl ->
                val store = InMemoryUploadSessionStore()
                val progress = mutableListOf<Long>()
                val http = DriveHttp(
                    FakeDriveAuth(),
                    apiBaseUrl = baseUrl,
                    uploadBaseUrl = baseUrl,
                    chunkSizeBytes = 1024,
                )
                val meta = http.uploadResumable(
                    folderId = "folder-1",
                    name = "abc.cg",
                    description = caption,
                    file = tmpFile,
                    sessionKey = "job-1",
                    sessionStore = store,
                    progress = { progress += it },
                )
                assertEquals("file-99", meta.id)
                assertEquals(payload.size.toLong(), meta.size)
                assertEquals(expectedSha, meta.sha256Checksum)
                assertEquals(caption, meta.description)
                assertContentEquals(payload, received.toByteArray())
                assertEquals(listOf("bytes 0-1023/2500", "bytes 1024-2047/2500", "bytes 2048-2499/2500"), seenRanges)
                assertEquals(listOf(1024L, 2048L, 2500L), progress)
                assertNull(store.load("job-1"), "Session URI should be cleared after completion")
            }
        } finally {
            tmpFile.delete()
        }
    }

    @Test fun resumableUploadResumesFromSavedSessionUriVia308Probe() {
        val payload = ByteArray(2500) { i -> ((i * 17 + 5) and 0xFF).toByte() }
        val expectedSha = sha256Hex(payload)
        val tmpFile = Files.createTempFile("drive-resume", ".cg").toFile()
        tmpFile.writeBytes(payload)
        // Simulate server already having received the first 1024 bytes before an app kill.
        val received = ByteArrayOutputStream().apply { write(payload, 0, 1024) }
        val seenRanges = CopyOnWriteArrayList<String>()

        try {
            withServer(
                handler = { ex ->
                    if (ex.requestMethod == "PUT" && ex.requestURI.path == "/upload-session/saved-1") {
                        val range = ex.requestHeaders.getFirst("Content-Range") ?: ""
                        seenRanges += range
                        val chunk = ex.requestBody.readBytes()
                        if (range == "bytes */2500") {
                            reply(ex, 308, headers = mapOf("Range" to "bytes=0-1023"))
                        } else {
                            received.write(chunk)
                            val total = received.size()
                            if (total < payload.size) {
                                reply(ex, 308, headers = mapOf("Range" to "bytes=0-${total - 1}"))
                            } else {
                                replyJson(
                                    ex,
                                    200,
                                    """{"id":"file-resumed","name":"res.cg","size":"${payload.size}","sha256Checksum":"$expectedSha"}""",
                                )
                            }
                        }
                    } else {
                        reply(ex, 404)
                    }
                },
            ) { baseUrl ->
                val store = InMemoryUploadSessionStore().apply {
                    save("job-resume", "$baseUrl/upload-session/saved-1")
                }
                val http = DriveHttp(
                    FakeDriveAuth(),
                    apiBaseUrl = baseUrl,
                    uploadBaseUrl = baseUrl,
                    chunkSizeBytes = 1024,
                )
                val meta = http.uploadResumable(
                    folderId = "folder-1",
                    name = "res.cg",
                    description = null,
                    file = tmpFile,
                    sessionKey = "job-resume",
                    sessionStore = store,
                )
                assertEquals("file-resumed", meta.id)
                assertContentEquals(payload, received.toByteArray())
                assertEquals(listOf("bytes */2500", "bytes 1024-2047/2500", "bytes 2048-2499/2500"), seenRanges)
                assertNull(store.load("job-resume"))
            }
        } finally {
            tmpFile.delete()
        }
    }

    @Test fun expiredSavedSession404RestartsFreshUpload() {
        val payload = ByteArray(512) { it.toByte() }
        val tmpFile = Files.createTempFile("drive-expired", ".cg").toFile()
        tmpFile.writeBytes(payload)
        val received = ByteArrayOutputStream()

        try {
            withServer(
                handler = { ex ->
                    when {
                        ex.requestMethod == "PUT" && ex.requestURI.path == "/upload-session/old" -> {
                            ex.requestBody.readBytes()
                            reply(ex, 404)
                        }
                        ex.requestMethod == "POST" && ex.requestURI.path == "/upload/drive/v3/files" -> {
                            ex.requestBody.readBytes()
                            val fresh = "http://${ex.localAddress.hostString}:${ex.localAddress.port}/upload-session/fresh"
                            reply(ex, 200, headers = mapOf("Location" to fresh))
                        }
                        ex.requestMethod == "PUT" && ex.requestURI.path == "/upload-session/fresh" -> {
                            received.write(ex.requestBody.readBytes())
                            replyJson(ex, 200, """{"id":"file-fresh","name":"f.cg","size":"512"}""")
                        }
                        else -> reply(ex, 404)
                    }
                },
            ) { baseUrl ->
                val store = InMemoryUploadSessionStore().apply {
                    save("job-exp", "$baseUrl/upload-session/old")
                }
                val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl, chunkSizeBytes = 1024)
                val meta = http.uploadResumable("folder-1", "f.cg", null, tmpFile, sessionKey = "job-exp", sessionStore = store)
                assertEquals("file-fresh", meta.id)
                assertContentEquals(payload, received.toByteArray())
                assertNull(store.load("job-exp"))
            }
        } finally {
            tmpFile.delete()
        }
    }

    @Test fun rangedReadReturnsExactSliceAnd404ThrowsNotFound() {
        val full = ByteArray(1000) { i -> (i % 251).toByte() }
        withServer(
            handler = { ex ->
                if (ex.requestURI.path == "/drive/v3/files/f1") {
                    assertEquals("bytes=100-199", ex.requestHeaders.getFirst("Range"))
                    reply(ex, 206, full.copyOfRange(100, 200))
                } else {
                    reply(ex, 404)
                }
            },
        ) { baseUrl ->
            val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl)
            val slice = http.readRange("f1", 100L..199L)
            assertContentEquals(full.copyOfRange(100, 200), slice)
            assertFailsWith<StorageError.NotFound> {
                http.readRange("missing", 0L..10L)
            }
        }
    }

    /** EDGE_CASES F7: a server that ignores Range and sends the whole file; only the range is read and kept. */
    @Test fun wholeFileAnswerKeepsOnlyTheRangeAndStopsReading() {
        val full = ByteArray(100_000) { i -> (i % 251).toByte() }
        val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = "http://unused", uploadBaseUrl = "http://unused")
        var read = 0L
        val counting = object : java.io.InputStream() {
            override fun read(): Int = if (read < full.size) full[read++.toInt()].toInt() and 0xff else -1
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                if (read >= full.size) return -1
                val n = minOf(len, 1000, full.size - read.toInt())
                System.arraycopy(full, read.toInt(), b, off, n)
                read += n
                return n
            }
        }
        assertContentEquals(full.copyOfRange(1500, 4200), http.readWindow(counting, 1500L..4199L))
        assertTrue(read <= 5000, "read $read bytes")
        // A range past the end comes back short; the caller turns that into IntegrityMismatch.
        assertEquals(500, http.readWindow(java.io.ByteArrayInputStream(ByteArray(2500)), 2000L..2999L).size)
    }

    @Test fun wholeFileAnswerToARangedReadReturnsTheSlice() {
        val full = ByteArray(10_000) { i -> (i % 251).toByte() }
        withServer(handler = { ex -> reply(ex, 200, full) }) { baseUrl ->
            val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl)
            assertContentEquals(full.copyOfRange(100, 200), http.readRange("f1", 100L..199L))
            assertFailsWith<StorageError.IntegrityMismatch> { http.readRange("f1", 9_900L..10_099L) }
        }
    }

    @Test fun listFilesPagesThroughResultsWithDescriptions() = withServer(
        handler = { ex ->
            val query = ex.requestURI.rawQuery ?: ""
            if (query.contains("pageToken=tok2")) {
                replyJson(
                    ex,
                    200,
                    """{"files":[{"id":"id2","name":"b.cg","size":"200","sha256Checksum":"aa22","description":"CG1E:cap2"}]}""",
                )
            } else {
                replyJson(
                    ex,
                    200,
                    """{"nextPageToken":"tok2","files":[{"id":"id1","name":"a.cg","size":"100","sha256Checksum":"aa11","description":"CG1E:cap1"}]}""",
                    headers = mapOf("Date" to "Mon, 30 Nov 2026 12:30:00 GMT"),
                )
            }
        },
    ) { baseUrl ->
        val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl)
        val p1 = http.listFiles("folder-1", pageToken = null, pageSize = 100)
        assertEquals("tok2", p1.nextPageToken)
        assertEquals(1, p1.files.size)
        assertEquals("CG1E:cap1", p1.files[0].description)
        assertEquals("aa11", p1.files[0].sha256Checksum)
        assertNotNull(p1.serverTime)

        val p2 = http.listFiles("folder-1", pageToken = p1.nextPageToken, pageSize = 100)
        assertNull(p2.nextPageToken)
        assertEquals(1, p2.files.size)
        assertEquals("CG1E:cap2", p2.files[0].description)
    }

    @Test fun deleteFileTreats204And404AsSuccess() = withServer(
        handler = { ex ->
            assertEquals("DELETE", ex.requestMethod)
            when (ex.requestURI.path) {
                "/drive/v3/files/exists" -> reply(ex, 204)
                "/drive/v3/files/gone" -> reply(ex, 404)
                else -> reply(ex, 500)
            }
        },
    ) { baseUrl ->
        val http = DriveHttp(FakeDriveAuth(), apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl)
        http.deleteFile("exists")
        http.deleteFile("gone")
    }

    @Test fun rateLimit403And429And5xxBackOffAsMin2PowNPlusJitterCappedAt64s() {
        val calls = AtomicInteger(0)
        val delays = mutableListOf<Long>()

        withServer(
            handler = { ex ->
                when (calls.getAndIncrement()) {
                    0 -> replyJson(
                        ex,
                        403,
                        """{"error":{"code":403,"message":"Rate limit","errors":[{"reason":"userRateLimitExceeded"}]}}""",
                    )
                    1 -> reply(ex, 429)
                    2 -> reply(ex, 503)
                    else -> replyJson(ex, 200, """{"user":{"displayName":"Ok"},"storageQuota":{"limit":"100","usage":"10"}}""")
                }
            },
        ) { baseUrl ->
            val http = DriveHttp(
                FakeDriveAuth(),
                apiBaseUrl = baseUrl,
                uploadBaseUrl = baseUrl,
                maxRetries = 5,
                jitterProvider = { 0.5 },
                sleeper = { delays += it },
            )
            val about = http.about()
            assertEquals("Ok", about.displayName)
            // Attempt 0: 2^0 + 0.5 = 1.5 s; attempt 1: 2^1 + 0.5 = 2.5 s; attempt 2: 2^2 + 0.5 = 4.5 s.
            assertEquals(listOf(1500L, 2500L, 4500L), delays)
        }
    }

    @Test fun backoffCapsAt64SecondsAndHonorsRetryAfterHeader() {
        val calls = AtomicInteger(0)
        val delays = mutableListOf<Long>()

        withServer(
            handler = { ex ->
                when (calls.getAndIncrement()) {
                    0 -> reply(ex, 429, headers = mapOf("Retry-After" to "7"))
                    else -> reply(ex, 503)
                }
            },
        ) { baseUrl ->
            val http = DriveHttp(
                FakeDriveAuth(),
                apiBaseUrl = baseUrl,
                uploadBaseUrl = baseUrl,
                maxRetries = 8,
                jitterProvider = { 0.5 },
                sleeper = { delays += it },
            )
            assertFailsWith<StorageError.TransientServerError> {
                http.about()
            }
            // Attempt 0: Retry-After 7 s; attempts 1..7: 2^1+0.5=2.5, 4.5, 8.5, 16.5, 32.5, 64.0, 64.0
            assertEquals(listOf(7000L, 2500L, 4500L, 8500L, 16500L, 32500L, 64000L, 64000L), delays)
        }
    }

    @Test fun dailyUploadCap750GbThrows24HourRateLimitedWithoutRetrying() {
        val calls = AtomicInteger(0)
        val delays = mutableListOf<Long>()

        withServer(
            handler = { ex ->
                calls.incrementAndGet()
                replyJson(
                    ex,
                    403,
                    """{"error":{"code":403,"message":"User rate limit exceeded (750 GB daily limit)","errors":[{"reason":"dailyLimitExceeded"}]}}""",
                )
            },
        ) { baseUrl ->
            val http = DriveHttp(
                FakeDriveAuth(),
                apiBaseUrl = baseUrl,
                uploadBaseUrl = baseUrl,
                sleeper = { delays += it },
            )
            val err = assertFailsWith<StorageError.RateLimited> {
                http.about()
            }
            assertEquals(DriveHttp.DAILY_CAP_SECONDS, err.retryAfterSeconds)
            assertEquals(1, calls.get(), "24 h cap must bubble up immediately, not retry inside one HTTP call")
            assertTrue(delays.isEmpty())
        }
    }

    @Test fun storageQuotaExceededThrowsQuotaExceededImmediately() {
        val calls = AtomicInteger(0)
        val delays = mutableListOf<Long>()

        withServer(
            handler = { ex ->
                calls.incrementAndGet()
                replyJson(
                    ex,
                    403,
                    """{"error":{"code":403,"message":"The user's Drive storage quota has been exceeded.","errors":[{"reason":"storageQuotaExceeded"}]}}""",
                )
            },
        ) { baseUrl ->
            val http = DriveHttp(
                FakeDriveAuth(),
                apiBaseUrl = baseUrl,
                uploadBaseUrl = baseUrl,
                sleeper = { delays += it },
            )
            assertFailsWith<StorageError.QuotaExceeded> {
                http.about()
            }
            assertEquals(1, calls.get())
            assertTrue(delays.isEmpty())
        }
    }

    @Test fun unauthorized401RefreshesTokenOnceAndNeverLogsTokens() {
        val logDir = Files.createTempDirectory("drive-http-log").toFile()
        AppLog.install(logDir, secrets = { emptyList() })
        AppLog.clear()
        val auth = FakeDriveAuth(
            initialToken = "ya29.expired-secret-token-12345678",
            refreshedToken = "ya29.fresh-secret-token-87654321",
        )
        val seenTokens = CopyOnWriteArrayList<String>()

        try {
            withServer(
                handler = { ex ->
                    val authHeader = ex.requestHeaders.getFirst("Authorization") ?: ""
                    seenTokens += authHeader
                    if (authHeader.contains("expired-secret-token")) {
                        reply(ex, 401)
                    } else {
                        replyJson(ex, 200, """{"user":{"displayName":"Refreshed"},"storageQuota":{"limit":"100","usage":"0"}}""")
                    }
                },
            ) { baseUrl ->
                val http = DriveHttp(auth, apiBaseUrl = baseUrl, uploadBaseUrl = baseUrl)
                val about = http.about()
                assertEquals("Refreshed", about.displayName)
                assertEquals(1, auth.refreshCount)
                assertEquals(2, seenTokens.size)
                val logText = AppLog.contents()
                assertFalse(logText.contains("ya29."), logText)
                assertFalse(logText.contains("expired-secret-token"), logText)
                assertFalse(logText.contains("fresh-secret-token"), logText)
            }
        } finally {
            AppLog.clear()
            logDir.deleteRecursively()
        }
    }

    @Test fun invalidGrantMapsToAuthRevokedWithoutRetrying() {
        val calls = AtomicInteger(0)
        val delays = mutableListOf<Long>()

        withServer(
            handler = { ex ->
                calls.incrementAndGet()
                replyJson(
                    ex,
                    400,
                    """{"error":"invalid_grant","error_description":"Token has been expired or revoked."}""",
                )
            },
        ) { baseUrl ->
            val http = DriveHttp(
                FakeDriveAuth(),
                apiBaseUrl = baseUrl,
                uploadBaseUrl = baseUrl,
                sleeper = { delays += it },
            )
            assertFailsWith<StorageError.AuthRevoked> {
                http.about()
            }
            assertEquals(1, calls.get())
            assertTrue(delays.isEmpty())
        }
    }

    @Test fun chunkFailureProbesSessionAndContinuesFromDriveOffsetWithoutResendingStaleRange() {
        val payload = ByteArray(1024) { (it % 251).toByte() }
        val file = Files.createTempFile("drive-reprobe-", ".cg").toFile().apply { writeBytes(payload) }
        val rangesSent = CopyOnWriteArrayList<String>()
        val received = ByteArrayOutputStream()
        var injected503 = false

        try {
            withServer(
                handler = { ex ->
                    when {
                        ex.requestMethod == "POST" && ex.requestURI.path == "/upload/drive/v3/files" -> {
                            ex.requestBody.readBytes()
                            reply(ex, 200, headers = mapOf("Location" to "http://127.0.0.1:${ex.localAddress.port}/session/rp"))
                        }
                        ex.requestMethod == "PUT" && ex.requestURI.path == "/session/rp" -> {
                            val cr = ex.requestHeaders.getFirst("Content-Range") ?: ""
                            rangesSent += cr
                            val chunk = ex.requestBody.readBytes()
                            if (cr.startsWith("bytes */")) {
                                val have = received.size()
                                if (have == 0) reply(ex, 308) else reply(ex, 308, headers = mapOf("Range" to "bytes=0-${have - 1}"))
                            } else if (!injected503) {
                                // Simulate Drive keeping the first 256 bytes of a 512-byte chunk before returning 503.
                                injected503 = true
                                received.write(chunk, 0, 256)
                                reply(ex, 503)
                            } else {
                                received.write(chunk)
                                if (received.size() < payload.size) {
                                    reply(ex, 308, headers = mapOf("Range" to "bytes=0-${received.size() - 1}"))
                                } else {
                                    val all = received.toByteArray()
                                    replyJson(
                                        ex,
                                        200,
                                        """{"id":"file-rp","name":"rp.cg","size":"${all.size}","sha256Checksum":"${sha256Hex(all)}","createdTime":"2026-11-30T12:00:00Z"}""",
                                    )
                                }
                            }
                        }
                        else -> reply(ex, 404)
                    }
                },
            ) { baseUrl ->
                val http = DriveHttp(
                    FakeDriveAuth(),
                    apiBaseUrl = baseUrl,
                    uploadBaseUrl = baseUrl,
                    chunkSizeBytes = 512,
                    sleeper = {},
                )
                val meta = http.uploadResumable("folder-1", "rp.cg", "CG1E:rp", file)
                assertEquals("file-rp", meta.id)
                assertEquals(payload.size.toLong(), meta.size)
                assertContentEquals(payload, received.toByteArray())
                // Verify sequence: 0-511 (503, kept 256) -> probe bytes */1024 -> 256-767 -> 768-1023
                assertEquals(
                    listOf("bytes 0-511/1024", "bytes */1024", "bytes 256-767/1024", "bytes 768-1023/1024"),
                    rangesSent,
                )
            }
        } finally {
            file.delete()
        }
    }
}
