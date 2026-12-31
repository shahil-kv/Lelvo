package app.lelvo.core.storage

import app.lelvo.core.format.JsonFields
import app.lelvo.core.format.JsonIO
import app.lelvo.core.onboarding.StorageKind
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.net.URI
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Supported storage backends for zero-knowledge encrypted share links.
 * Telegram is intentionally excluded (Telegram API terms prohibit using Telegram as a public share host).
 */
enum class ShareHostKind(val code: String) {
    Drive("d"),
    S3("s");

    companion object {
        fun fromCode(code: String): ShareHostKind? = entries.firstOrNull { it.code == code }
        fun fromStorageKind(kind: StorageKind): ShareHostKind? = when (kind) {
            StorageKind.OwnCloud -> Drive
            StorageKind.S3 -> S3
            StorageKind.Telegram, StorageKind.WebDAV, StorageKind.LelvoCloud -> null
        }
    }
}

enum class ShareExpiry(val label: String, private val durationSec: Long?) {
    Hours24("24 hours", 24L * 3600L),
    Days7("7 days", 7L * 24L * 3600L),
    Days30("30 days", 30L * 24L * 3600L),
    Never("No expiry", null);

    fun expiresAtSec(nowSec: Long = System.currentTimeMillis() / 1000L): Long? =
        durationSec?.let { nowSec + it }
}

data class SharedMediaEntry(
    val id: String,
    val name: String,
    val mime: String,
    val size: Long,
    val width: Int = 0,
    val height: Int = 0,
    val objectId: String,
    val thumbId: String? = null,
) {
    fun toJson(): JsonObject = JsonIO.obj(
        "id" to JsonIO.str(id),
        "name" to JsonIO.str(name),
        "mime" to JsonIO.str(mime),
        "size" to JsonIO.num(size),
        "width" to JsonIO.num(width),
        "height" to JsonIO.num(height),
        "objectId" to JsonIO.str(objectId),
        "thumbId" to thumbId?.let { JsonIO.str(it) },
    )

    companion object {
        fun fromJson(obj: JsonObject): SharedMediaEntry {
            val f = JsonFields(obj)
            return SharedMediaEntry(
                id = f.string("id"),
                name = f.string("name"),
                mime = f.string("mime"),
                size = f.long("size"),
                width = f.intOrNull("width") ?: 0,
                height = f.intOrNull("height") ?: 0,
                objectId = f.string("objectId"),
                thumbId = f.stringOrNull("thumbId"),
            )
        }
    }
}

data class ShareManifest(
    val v: Int = CURRENT_VERSION,
    val id: String = UUID.randomUUID().toString().lowercase(),
    val title: String,
    val createdAt: Long = System.currentTimeMillis() / 1000L,
    val expiresAt: Long? = null,
    val allowDownload: Boolean = true,
    val items: List<SharedMediaEntry>,
) {
    fun isExpired(nowSec: Long = System.currentTimeMillis() / 1000L): Boolean =
        expiresAt != null && nowSec >= expiresAt

    fun toJsonString(): String = JsonIO.obj(
        "v" to JsonIO.num(v),
        "id" to JsonIO.str(id),
        "title" to JsonIO.str(title),
        "createdAt" to JsonIO.num(createdAt),
        "expiresAt" to expiresAt?.let { JsonIO.num(it) },
        "allowDownload" to JsonPrimitive(allowDownload),
        "items" to JsonArray(items.map { it.toJson() }),
    ).toString()

    companion object {
        const val CURRENT_VERSION = 1

        fun fromJsonString(text: String): ShareManifest {
            val obj = JsonIO.parseObject(text) ?: throw IllegalArgumentException("Expected JSON object")
            val f = JsonFields(obj)
            val arr = (obj["items"] as? JsonArray) ?: JsonArray(emptyList())
            val entries = arr.map { elem ->
                SharedMediaEntry.fromJson(elem as? JsonObject ?: throw IllegalArgumentException("Expected item object"))
            }
            return ShareManifest(
                v = f.int("v"),
                id = f.string("id"),
                title = f.string("title"),
                createdAt = f.long("createdAt"),
                expiresAt = f.longOrNull("expiresAt"),
                allowDownload = f.boolOrNull("allowDownload") ?: true,
                items = entries,
            )
        }
    }
}

class ShareLinkException(val kind: Kind) : Exception(kind.name) {
    enum class Kind { InvalidKeyLength, InvalidUrl, DecryptionFailed, Expired }
}

/**
 * Zero-knowledge encrypted share link builder, parser, and AES-256-GCM manifest codec (`lelvo-share-v1`).
 * Bit-identical with Swift `ShareLink`. Every share link uses an isolated 256-bit key in the URL `#fragment`.
 */
object ShareLink {
    const val BASE_ORIGIN = "https://lelvo.app/s"
    const val KEY_BYTE_COUNT = 32
    /** Practical upper bound for single-blob in-browser WebCrypto decryption and mobile RAM safety (100 MiB). */
    const val MAX_ITEM_BYTES: Long = 100L * 1024L * 1024L
    private const val NONCE_BYTES = 12
    private const val TAG_BITS = 128
    private val AAD = "lelvo-share-v1".toByteArray(Charsets.UTF_8)
    private val WEB_DISPLAYABLE_IMAGE_MIMES = setOf(
        "image/jpeg", "image/jpg", "image/png", "image/webp", "image/gif", "image/avif",
    )
    private val rng = SecureRandom()

    /** Item-scoped AAD identifier for an item's web-viewable preview blob (`thumbId`). */
    fun thumbItemId(itemId: String): String = "$itemId:thumb"

    /** True when standard browsers render this image inline; HEIC/DNG/TIFF need a companion JPEG preview (`thumbId`). */
    fun isWebDisplayableImage(mime: String): Boolean {
        val normalized = mime.substringBefore(';').trim().lowercase()
        return normalized in WEB_DISPLAYABLE_IMAGE_MIMES
    }

    data class Parsed(
        val host: ShareHostKind,
        val manifestObjectId: String,
        val key: ByteArray,
    ) {
        override fun equals(other: Any?): Boolean =
            other is Parsed && host == other.host && manifestObjectId == other.manifestObjectId && key.contentEquals(other.key)
        override fun hashCode(): Int = 31 * (31 * host.hashCode() + manifestObjectId.hashCode()) + key.contentHashCode()
    }

    fun generateKey(): ByteArray = ByteArray(KEY_BYTE_COUNT).also { rng.nextBytes(it) }

    fun base64UrlEncode(bytes: ByteArray): String =
        Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    fun base64UrlDecode(text: String): ByteArray? =
        runCatching { Base64.getUrlDecoder().decode(text) }.getOrNull()

    fun buildUrl(host: ShareHostKind, manifestObjectId: String, key: ByteArray): String {
        if (key.size != KEY_BYTE_COUNT) throw ShareLinkException(ShareLinkException.Kind.InvalidKeyLength)
        val cleanId = manifestObjectId.trim()
        if (cleanId.isEmpty() || cleanId.contains('/') || cleanId.contains('#') || cleanId.contains('?')) {
            throw ShareLinkException(ShareLinkException.Kind.InvalidUrl)
        }
        return "$BASE_ORIGIN/${host.code}/$cleanId#${base64UrlEncode(key)}"
    }

    fun parseUrl(rawUrl: String): Parsed {
        val uri = runCatching { URI(rawUrl) }.getOrNull()
            ?: throw ShareLinkException(ShareLinkException.Kind.InvalidUrl)
        if (!uri.scheme.equals("https", ignoreCase = true)) {
            throw ShareLinkException(ShareLinkException.Kind.InvalidUrl)
        }
        val fragment = uri.rawFragment?.takeIf { it.isNotEmpty() }
            ?: throw ShareLinkException(ShareLinkException.Kind.InvalidUrl)
        val key = base64UrlDecode(fragment)?.takeIf { it.size == KEY_BYTE_COUNT }
            ?: throw ShareLinkException(ShareLinkException.Kind.InvalidUrl)
        val parts = (uri.path ?: "").split('/').filter { it.isNotEmpty() }
        if (parts.size != 3 || parts[0] != "s") {
            throw ShareLinkException(ShareLinkException.Kind.InvalidUrl)
        }
        val host = ShareHostKind.fromCode(parts[1])
            ?: throw ShareLinkException(ShareLinkException.Kind.InvalidUrl)
        return Parsed(host = host, manifestObjectId = parts[2], key = key)
    }

    fun encryptManifest(manifest: ShareManifest, key: ByteArray): ByteArray {
        if (key.size != KEY_BYTE_COUNT) throw ShareLinkException(ShareLinkException.Kind.InvalidKeyLength)
        val plaintext = manifest.toJsonString().toByteArray(Charsets.UTF_8)
        val nonce = ByteArray(NONCE_BYTES).also { rng.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
        cipher.updateAAD(AAD)
        val cipherAndTag = cipher.doFinal(plaintext)
        return ByteArray(NONCE_BYTES + cipherAndTag.size).also { out ->
            System.arraycopy(nonce, 0, out, 0, NONCE_BYTES)
            System.arraycopy(cipherAndTag, 0, out, NONCE_BYTES, cipherAndTag.size)
        }
    }

    fun decryptManifest(
        combined: ByteArray,
        key: ByteArray,
        nowSec: Long = System.currentTimeMillis() / 1000L,
    ): ShareManifest {
        if (key.size != KEY_BYTE_COUNT) throw ShareLinkException(ShareLinkException.Kind.InvalidKeyLength)
        if (combined.size <= NONCE_BYTES + 16) throw ShareLinkException(ShareLinkException.Kind.DecryptionFailed)
        val manifest = try {
            val nonce = combined.copyOfRange(0, NONCE_BYTES)
            val cipherAndTag = combined.copyOfRange(NONCE_BYTES, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
            cipher.updateAAD(AAD)
            val plaintext = cipher.doFinal(cipherAndTag)
            ShareManifest.fromJsonString(String(plaintext, Charsets.UTF_8))
        } catch (_: Exception) {
            throw ShareLinkException(ShareLinkException.Kind.DecryptionFailed)
        }
        if (manifest.isExpired(nowSec)) {
            throw ShareLinkException(ShareLinkException.Kind.Expired)
        }
        return manifest
    }

    /** Encrypts one shared media/thumbnail blob with AES-256-GCM using item-scoped AAD `"lelvo-share-v1:<itemId>"`. */
    fun encryptBlob(plaintext: ByteArray, key: ByteArray, itemId: String): ByteArray {
        if (key.size != KEY_BYTE_COUNT) throw ShareLinkException(ShareLinkException.Kind.InvalidKeyLength)
        val nonce = ByteArray(NONCE_BYTES).also { rng.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
        cipher.updateAAD("lelvo-share-v1:$itemId".toByteArray(Charsets.UTF_8))
        val cipherAndTag = cipher.doFinal(plaintext)
        return ByteArray(NONCE_BYTES + cipherAndTag.size).also { out ->
            System.arraycopy(nonce, 0, out, 0, NONCE_BYTES)
            System.arraycopy(cipherAndTag, 0, out, NONCE_BYTES, cipherAndTag.size)
        }
    }

    /** Decrypts one shared media/thumbnail blob encrypted by [encryptBlob]. */
    fun decryptBlob(combined: ByteArray, key: ByteArray, itemId: String): ByteArray {
        if (key.size != KEY_BYTE_COUNT) throw ShareLinkException(ShareLinkException.Kind.InvalidKeyLength)
        if (combined.size <= NONCE_BYTES + 16) throw ShareLinkException(ShareLinkException.Kind.DecryptionFailed)
        return try {
            val nonce = combined.copyOfRange(0, NONCE_BYTES)
            val cipherAndTag = combined.copyOfRange(NONCE_BYTES, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
            cipher.updateAAD("lelvo-share-v1:$itemId".toByteArray(Charsets.UTF_8))
            cipher.doFinal(cipherAndTag)
        } catch (_: Exception) {
            throw ShareLinkException(ShareLinkException.Kind.DecryptionFailed)
        }
    }
}
