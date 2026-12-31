package app.lelvo.core.storage

import app.lelvo.core.onboarding.StorageKind
import kotlinx.coroutines.runBlocking
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.File
import java.nio.file.Files

class WebDAVProviderTest {

    private class FakeWebDAVTransport : S3Provider.Transport {
        val files = LinkedHashMap<String, ByteArray>()

        override suspend fun send(
            method: String,
            url: String,
            headers: Map<String, String>,
            body: ByteArray?,
            timeoutMs: Int?,
        ): S3Provider.Transport.Response {
            return when (method.uppercase()) {
                "MKCOL" -> S3Provider.Transport.Response(201, emptyMap(), ByteArray(0))
                "PUT" -> {
                    files[url] = body ?: ByteArray(0)
                    S3Provider.Transport.Response(201, emptyMap(), ByteArray(0))
                }
                "GET" -> {
                    val data = files[url] ?: return S3Provider.Transport.Response(404, emptyMap(), ByteArray(0))
                    val range = headers["Range"]
                    if (range != null && range.startsWith("bytes=")) {
                        val parts = range.removePrefix("bytes=").split("-")
                        val start = parts[0].toInt()
                        val end = minOf(parts[1].toInt(), data.size - 1)
                        val slice = data.copyOfRange(start, end + 1)
                        S3Provider.Transport.Response(206, mapOf("content-length" to slice.size.toString()), slice)
                    } else {
                        S3Provider.Transport.Response(200, mapOf("content-length" to data.size.toString()), data)
                    }
                }
                "HEAD" -> {
                    val data = files[url] ?: return S3Provider.Transport.Response(404, emptyMap(), ByteArray(0))
                    S3Provider.Transport.Response(200, mapOf("content-length" to data.size.toString()), ByteArray(0))
                }
                "DELETE" -> {
                    val existed = files.remove(url) != null
                    S3Provider.Transport.Response(if (existed) 204 else 404, emptyMap(), ByteArray(0))
                }
                "PROPFIND" -> {
                    val base = url.trimEnd('/')
                    val sb = StringBuilder()
                    sb.append("""<?xml version="1.0" encoding="utf-8"?><d:multistatus xmlns:d="DAV:">""")
                    sb.append("""<d:response><d:href>/dav/Lelvo/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>""")
                    for ((k, v) in files) {
                        if (k.startsWith("$base/")) {
                            val rel = k.removePrefix("$base/")
                            if (!rel.contains('/')) {
                                sb.append("""<d:response><d:href>/dav/Lelvo/$rel</d:href><d:propstat><d:prop><d:getcontentlength>${v.size}</d:getcontentlength><d:resourcetype/></d:prop></d:propstat></d:response>""")
                            }
                        }
                    }
                    sb.append("</d:multistatus>")
                    S3Provider.Transport.Response(207, emptyMap(), sb.toString().toByteArray(Charsets.UTF_8))
                }
                else -> S3Provider.Transport.Response(405, emptyMap(), ByteArray(0))
            }
        }
    }

    @Test
    fun `S3ClipboardParser extracts Cloudflare R2 fields without confusing secret and access key`() {
        val clip = """
            Endpoint: https://abc123.r2.cloudflarestorage.com
            Bucket: my-photos
            Access Key ID: AKIA1234567890
            Secret Access Key: SUPER_SECRET_VALUE_999
        """.trimIndent()
        val parsed = S3ClipboardParser.parse(clip)
        assertTrue(parsed.hasAnyField)
        assertEquals(S3Preset.CloudflareR2, parsed.preset)
        assertEquals("https://abc123.r2.cloudflarestorage.com", parsed.endpoint)
        assertEquals("my-photos", parsed.bucket)
        assertEquals("AKIA1234567890", parsed.accessKeyId)
        assertEquals("SUPER_SECRET_VALUE_999", parsed.secretAccessKey)
    }

    @Test
    fun `LibraryLocation WebDAV round-trips through JSON`() {
        val loc = LibraryLocation.WebDAV(endpoint = "https://nas.example.com:5006", folder = "Lelvo")
        assertEquals(StorageKind.WebDAV, loc.kind)
        val decoded = LibraryLocation.fromJson(loc.toJson())
        assertEquals(loc, decoded)
    }

    @Test
    fun `WebDAVProvider round-trips header, put, list, read, range, describe, and delete`() = runBlocking {
        val transport = FakeWebDAVTransport()
        val cfg = WebDAVConfig(WebDAVPreset.Nextcloud, "https://cloud.example.com/dav", "Lelvo")
        val provider = WebDAVProvider(cfg, WebDAVCredentials("alice", "app-pass"), transport)

        assertNull(provider.readHeader())
        provider.writeHeader(listOf("CG2:header-line"))
        assertEquals(listOf("CG2:header-line"), provider.readHeader()?.lines)

        val tmpDir = Files.createTempDirectory("webdav-test").toFile()
        try {
            val payload = "encrypted-cgfe-bytes-0123456789".toByteArray(Charsets.UTF_8)
            val src = File(tmpDir, "abc.cgfe").apply { writeBytes(payload) }
            val stored = provider.put(
                OutgoingObject(
                    name = "abc.cgfe",
                    file = src,
                    size = payload.size.toLong(),
                    meta = ObjectMeta.Caption("CG1E:cipher"),
                ),
            )
            assertEquals(StorageKind.WebDAV, stored.ref.provider)
            assertEquals("abc.cgfe", stored.ref.id)

            val page = provider.list(after = null, pageSize = 50)
            assertEquals(1, page.objects.size)
            assertEquals("CG1E:cipher", page.objects[0].meta.caption)

            val info = provider.describe(stored.ref)
            assertNotNull(info)
            assertEquals(payload.size.toLong(), info!!.size)

            val out = File(tmpDir, "out.cgfe")
            provider.download(stored.ref, out)
            assertArrayEquals(payload, out.readBytes())

            val slice = provider.read(stored.ref, 10L..13L, priority = 1)
            assertEquals("cgfe", String(slice, Charsets.UTF_8))

            provider.delete(listOf(stored.ref))
            assertNull(provider.describe(stored.ref))
            assertFalse(transport.files.keys.any { it.endsWith("abc.cgfe.cgm") })
        } finally {
            tmpDir.deleteRecursively()
        }
    }
}
