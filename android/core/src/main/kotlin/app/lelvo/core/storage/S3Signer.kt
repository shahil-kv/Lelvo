package app.lelvo.core.storage

import java.io.ByteArrayOutputStream
import java.io.StringReader
import java.net.URI
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import javax.xml.XMLConstants
import javax.xml.parsers.DocumentBuilderFactory
import org.w3c.dom.Element
import org.xml.sax.InputSource

/** Presets for popular S3-compatible clouds so users don't have to guess regions or path-style settings. */
enum class S3Preset(
    val title: String,
    val defaultRegion: String,
    val endpointPlaceholder: String,
    val defaultUsePathStyle: Boolean,
) {
    CloudflareR2("Cloudflare R2", "auto", "https://<account-id>.r2.cloudflarestorage.com", true),
    BackblazeB2("Backblaze B2", "us-west-004", "https://s3.us-west-004.backblazeb2.com", true),
    AwsS3("Amazon S3", "us-east-1", "https://s3.us-east-1.amazonaws.com", false),
    Wasabi("Wasabi", "us-east-1", "https://s3.wasabisys.com", true),
    Custom("Custom S3 / MinIO", "us-east-1", "https://minio.example.com", true),
}

/** Non-secret S3 connection settings. Credentials stay strictly in SecretStore (never plain prefs or logs). */
data class S3Config(
    val preset: S3Preset,
    val endpoint: String,
    val region: String,
    val bucket: String,
    val prefix: String = "lelvo/",
    val usePathStyle: Boolean = preset.defaultUsePathStyle,
) {
    val cleanEndpoint: String get() = endpoint.trim().trimEnd('/')
    val cleanRegion: String get() = region.trim().ifEmpty { preset.defaultRegion }
    val cleanBucket: String get() = bucket.trim()
    val cleanPrefix: String get() = prefix.trim().trim('/').let { if (it.isEmpty()) "" else "$it/" }

    val isValid: Boolean
        get() {
            if (cleanBucket.isEmpty() || cleanRegion.isEmpty()) return false
            val uri = runCatching { URI(cleanEndpoint) }.getOrNull() ?: return false
            val scheme = uri.scheme?.lowercase() ?: return false
            return (scheme == "https" || scheme == "http") && !uri.host.isNullOrEmpty()
        }

    val isHttps: Boolean
        get() = runCatching { URI(cleanEndpoint).scheme?.equals("https", ignoreCase = true) == true }.getOrDefault(false)

    fun objectUrl(key: String = "", query: List<Pair<String, String>> = emptyList()): String? {
        val uri = runCatching { URI(cleanEndpoint) }.getOrNull() ?: return null
        val scheme = uri.scheme ?: return null
        val rawHost = uri.host ?: return null
        val portPart = if (uri.port != -1) ":${uri.port}" else ""
        val cleanKey = key.trim('/')

        val encodedKeySegments = if (cleanKey.isEmpty()) {
            emptyList()
        } else {
            cleanKey.split('/').map { S3Signer.awsUriEncode(it) }
        }

        val (host, path) = if (usePathStyle) {
            val baseSegments = (uri.path ?: "")
                .split('/')
                .filter { it.isNotEmpty() }
                .map { S3Signer.awsUriEncode(it) }
            val parts = baseSegments + S3Signer.awsUriEncode(cleanBucket) + encodedKeySegments
            rawHost to ("/" + parts.joinToString("/"))
        } else {
            val encodedPath = if (encodedKeySegments.isEmpty()) "/" else "/" + encodedKeySegments.joinToString("/")
            "$cleanBucket.$rawHost" to encodedPath
        }
        val queryPart = if (query.isEmpty()) "" else "?" + query.joinToString("&") { (k, v) ->
            "${S3Signer.awsUriEncode(k)}=${S3Signer.awsUriEncode(v)}"
        }
        return "$scheme://$host$portPart$path$queryPart"
    }
}

data class S3Credentials(
    val accessKeyId: String,
    val secretAccessKey: String,
) {
    val cleanAccessKeyId: String get() = accessKeyId.trim()
    val cleanSecretAccessKey: String get() = secretAccessKey.trim()
    val isValid: Boolean get() = cleanAccessKeyId.isNotEmpty() && cleanSecretAccessKey.isNotEmpty()
}

/** Pure, dependency-free AWS Signature Version 4 (`AWS4-HMAC-SHA256`) signer. Bit-identical with Swift `S3Signer`. */
object S3Signer {
    const val UNSIGNED_PAYLOAD = "UNSIGNED-PAYLOAD"
    const val EMPTY_PAYLOAD_SHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    private val AMZ_DATE_FMT = DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmss'Z'").withZone(ZoneOffset.UTC)
    private val DATE_STAMP_FMT = DateTimeFormatter.ofPattern("yyyyMMdd").withZone(ZoneOffset.UTC)

    fun sign(
        method: String,
        rawUrl: String,
        region: String,
        credentials: S3Credentials,
        payloadSha256: String = EMPTY_PAYLOAD_SHA256,
        extraHeaders: Map<String, String> = emptyMap(),
        now: Instant = Instant.now(),
    ): Map<String, String> {
        val uri = URI(rawUrl)
        val amzDate = AMZ_DATE_FMT.format(now)
        val dateStamp = DATE_STAMP_FMT.format(now)
        val host = hostHeader(uri)
        val accessKey = credentials.cleanAccessKeyId
        val secretKey = credentials.cleanSecretAccessKey

        val headers = LinkedHashMap<String, String>()
        for ((k, v) in extraHeaders) headers[k.lowercase()] = v.trim()
        headers["host"] = host
        headers["x-amz-content-sha256"] = payloadSha256
        headers["x-amz-date"] = amzDate

        val sortedKeys = headers.keys.sorted()
        val canonicalHeaders = sortedKeys.joinToString("") { "$it:${headers[it]}\n" }
        val signedHeaders = sortedKeys.joinToString(";")

        // Decode already percent-encoded path/query segments first so `%2F`, `%2B`, `%3D`, and spaces are NEVER double-encoded.
        val rawPath = uri.rawPath.orEmpty().ifEmpty { "/" }
        val canonicalUri = rawPath.split('/').joinToString("/") { awsUriEncode(percentDecode(it)) }
        val canonicalQuery = canonicalQueryString(uri.rawQuery)

        val canonicalRequest = listOf(
            method.uppercase(),
            canonicalUri,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadSha256,
        ).joinToString("\n")

        val scope = "$dateStamp/$region/s3/aws4_request"
        val stringToSign = listOf(
            "AWS4-HMAC-SHA256",
            amzDate,
            scope,
            sha256Hex(canonicalRequest.toByteArray(Charsets.UTF_8)),
        ).joinToString("\n")

        val kDate = hmacSha256("AWS4$secretKey".toByteArray(Charsets.UTF_8), dateStamp.toByteArray(Charsets.UTF_8))
        val kRegion = hmacSha256(kDate, region.toByteArray(Charsets.UTF_8))
        val kService = hmacSha256(kRegion, "s3".toByteArray(Charsets.UTF_8))
        val kSigning = hmacSha256(kService, "aws4_request".toByteArray(Charsets.UTF_8))
        val signature = hex(hmacSha256(kSigning, stringToSign.toByteArray(Charsets.UTF_8)))

        val auth = "AWS4-HMAC-SHA256 Credential=$accessKey/$scope, SignedHeaders=$signedHeaders, Signature=$signature"
        val out = LinkedHashMap<String, String>(extraHeaders)
        out["Host"] = host
        out["x-amz-date"] = amzDate
        out["x-amz-content-sha256"] = payloadSha256
        out["Authorization"] = auth
        return out
    }

    fun sha256Hex(bytes: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    private fun hmacSha256(key: ByteArray, message: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(message)
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }

    private fun hostHeader(uri: URI): String {
        val h = uri.host ?: ""
        val p = uri.port
        return if (p != -1 && !((uri.scheme == "https" && p == 443) || (uri.scheme == "http" && p == 80))) "$h:$p" else h
    }

    private fun canonicalQueryString(rawQuery: String?): String {
        if (rawQuery.isNullOrEmpty()) return ""
        return rawQuery.split('&')
            .filter { it.isNotEmpty() }
            .map { pair ->
                val idx = pair.indexOf('=')
                if (idx < 0) awsUriEncode(percentDecode(pair)) to ""
                else awsUriEncode(percentDecode(pair.substring(0, idx))) to awsUriEncode(percentDecode(pair.substring(idx + 1)))
            }
            .sortedWith(compareBy<Pair<String, String>> { it.first }.thenBy { it.second })
            .joinToString("&") { "${it.first}=${it.second}" }
    }

    /** Strict RFC 3986 `%XX` UTF-8 decoder that preserves `+` literally (unlike `URLDecoder`). */
    fun percentDecode(value: String): String {
        if (!value.contains('%')) return value
        val out = ByteArrayOutputStream(value.length)
        var i = 0
        while (i < value.length) {
            val c = value[i]
            if (c == '%' && i + 2 < value.length) {
                val hi = Character.digit(value[i + 1], 16)
                val lo = Character.digit(value[i + 2], 16)
                if (hi >= 0 && lo >= 0) {
                    out.write((hi shl 4) or lo)
                    i += 3
                    continue
                }
            }
            out.write(c.toString().toByteArray(Charsets.UTF_8))
            i += 1
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    fun awsUriEncode(value: String): String {
        val sb = StringBuilder(value.length)
        for (b in value.toByteArray(Charsets.UTF_8)) {
            val u = b.toInt() and 0xFF
            val unreserved = (u in 0x41..0x5A) || (u in 0x61..0x7A) || (u in 0x30..0x39) ||
                u == 0x2D || u == 0x2E || u == 0x5F || u == 0x7E
            if (unreserved) sb.append(u.toChar()) else sb.append("%%%02X".format(u))
        }
        return sb.toString()
    }

    data class ListedObject(
        val key: String,
        val size: Long,
        val lastModified: String?,
    )

    data class ListPage(
        val objects: List<ListedObject>,
        val isTruncated: Boolean,
        val nextContinuationToken: String?,
    )

    /** Parses an S3 `ListObjectsV2` XML response without external dependencies. */
    fun parseListObjectsV2(xml: String): ListPage {
        val trimmed = xml.trim()
        if (trimmed.isEmpty()) return ListPage(emptyList(), false, null)
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = false
            isExpandEntityReferences = false
            runCatching { setFeature(XMLConstants.FEATURE_SECURE_PROCESSING, true) }
            runCatching { setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
        }
        val doc = factory.newDocumentBuilder().parse(InputSource(StringReader(trimmed)))
        val root = doc.documentElement ?: return ListPage(emptyList(), false, null)

        fun childText(parent: Element, tag: String): String? {
            val nodes = parent.childNodes
            for (i in 0 until nodes.length) {
                val n = nodes.item(i)
                if (n is Element && n.tagName == tag) return n.textContent
            }
            return null
        }

        val isTruncatedRaw = childText(root, "IsTruncated")?.trim()
        val rawNextToken = childText(root, "NextContinuationToken")?.trim()?.takeIf { it.isNotEmpty() }
        val isTruncated = isTruncatedRaw?.equals("true", ignoreCase = true) ?: (rawNextToken != null)
        val nextToken = if (isTruncated) rawNextToken else null
        val items = mutableListOf<ListedObject>()
        val children = root.childNodes
        for (i in 0 until children.length) {
            val node = children.item(i)
            if (node is Element && node.tagName == "Contents") {
                val key = childText(node, "Key") ?: continue
                val size = childText(node, "Size")?.trim()?.toLongOrNull() ?: 0L
                val lastModified = childText(node, "LastModified")?.trim()?.takeIf { it.isNotEmpty() }
                items += ListedObject(key = key, size = size, lastModified = lastModified)
            }
        }
        return ListPage(objects = items, isTruncated = isTruncated, nextContinuationToken = nextToken)
    }
}
