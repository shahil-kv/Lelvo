package app.lelvo.core.storage

import kotlinx.coroutines.runBlocking
import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class S3ProviderTest {
    private class FakeS3Transport : S3Provider.Transport {
        data class Entry(val bytes: ByteArray, val headers: Map<String, String>)
        val objects = LinkedHashMap<String, Entry>()

        private fun keyFromUrl(url: String): String {
            val withoutQuery = url.substringBefore("?")
            val afterBucket = withoutQuery.substringAfter("/photos/", "")
            return afterBucket
        }

        override suspend fun send(
            method: String,
            url: String,
            headers: Map<String, String>,
            body: ByteArray?,
        ): S3Provider.Transport.Response {
            val key = keyFromUrl(url)
            return when (method) {
                "PUT" -> {
                    objects[key] = Entry(body ?: ByteArray(0), headers.mapKeys { it.key.lowercase() })
                    S3Provider.Transport.Response(200, emptyMap(), ByteArray(0))
                }
                "HEAD" -> {
                    val entry = objects[key] ?: return S3Provider.Transport.Response(404, emptyMap(), ByteArray(0))
                    val out = LinkedHashMap(entry.headers)
                    out["content-length"] = entry.bytes.size.toString()
                    S3Provider.Transport.Response(200, out, ByteArray(0))
                }
                "GET" -> {
                    if (url.contains("list-type=2")) {
                        val contents = objects.entries.joinToString("") { (k, v) ->
                            "<Contents><Key>$k</Key><Size>${v.bytes.size}</Size><LastModified>2026-12-27T10:00:00Z</LastModified></Contents>"
                        }
                        val xml = "<ListBucketResult><IsTruncated>false</IsTruncated>$contents</ListBucketResult>"
                        S3Provider.Transport.Response(200, emptyMap(), xml.toByteArray(Charsets.UTF_8))
                    } else {
                        val entry = objects[key] ?: return S3Provider.Transport.Response(404, emptyMap(), ByteArray(0))
                        S3Provider.Transport.Response(200, entry.headers, entry.bytes)
                    }
                }
                "DELETE" -> {
                    objects.remove(key)
                    S3Provider.Transport.Response(204, emptyMap(), ByteArray(0))
                }
                else -> S3Provider.Transport.Response(405, emptyMap(), ByteArray(0))
            }
        }
    }

    private fun makeProvider(): Pair<S3Provider, FakeS3Transport> {
        val cfg = S3Config(
            preset = S3Preset.CloudflareR2,
            endpoint = "https://acct.r2.cloudflarestorage.com",
            region = "auto",
            bucket = "photos",
            prefix = "lelvo/",
            usePathStyle = true,
        )
        val creds = S3Credentials("AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
        val fake = FakeS3Transport()
        return S3Provider(cfg, creds, fake) to fake
    }

    @Test
    fun putListDescribeDownloadDeleteRoundTrip() = runBlocking {
        val (provider, _) = makeProvider()
        val payload = "encrypted-cgfe-bytes".toByteArray(Charsets.UTF_8)
        val src = File.createTempFile("s3-src", ".cgfe").apply { writeBytes(payload); deleteOnExit() }
        val dst = File.createTempFile("s3-dst", ".cgfe").apply { deleteOnExit() }

        val stored = provider.put(
            OutgoingObject(
                name = "obj1.cgfe",
                file = src,
                size = payload.size.toLong(),
                meta = ObjectMeta.Caption("CG1E:testcaption"),
            ),
        )
        assertEquals("lelvo/obj1.cgfe", stored.ref.id)
        assertEquals(payload.size.toLong(), stored.size)

        val page = provider.list(pageSize = 100)
        assertEquals(1, page.objects.size)
        assertEquals("CG1E:testcaption", page.objects.first().meta.caption)

        val info = provider.describe(stored.ref)
        assertNotNull(info)
        assertEquals(payload.size.toLong(), info.size)

        val all = provider.describeAll(listOf(stored.ref))
        assertEquals(1, all.size)

        provider.download(stored.ref, dst)
        assertContentEquals(payload, dst.readBytes())

        provider.delete(listOf(stored.ref))
        assertNull(provider.describe(stored.ref))
    }

    @Test
    fun writeAndReadHeaderRoundTrip() = runBlocking {
        val (provider, _) = makeProvider()
        assertNull(provider.readHeader())
        provider.writeHeader(listOf("CGH2:header-line-1"))
        val read = provider.readHeader()
        assertNotNull(read)
        assertEquals(listOf("CGH2:header-line-1"), read.lines)
        assertTrue(provider.title().contains("photos"))
    }
}
