package app.lelvo.core.storage

import app.lelvo.core.onboarding.StorageKind
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Provider-aware capability flags so UI only surfaces features supported by the user's active cloud.
 * Mirrors Swift `StorageCapabilities`.
 */
data class StorageCapabilities(
    val kind: StorageKind,
    val supportsPublicShareLinks: Boolean,
    val supportsCollaborativeAlbums: Boolean,
    val supportsSystemBackgroundUploads: Boolean,
    val supportsMultiCopy: Boolean,
) {
    companion object {
        fun forKind(kind: StorageKind): StorageCapabilities = when (kind) {
            StorageKind.Telegram -> StorageCapabilities(
                kind = kind,
                supportsPublicShareLinks = false,
                supportsCollaborativeAlbums = false,
                supportsSystemBackgroundUploads = false,
                supportsMultiCopy = true,
            )
            StorageKind.OwnCloud, StorageKind.S3, StorageKind.WebDAV, StorageKind.LelvoCloud -> StorageCapabilities(
                kind = kind,
                supportsPublicShareLinks = kind != StorageKind.WebDAV,
                supportsCollaborativeAlbums = kind == StorageKind.OwnCloud || kind == StorageKind.LelvoCloud,
                supportsSystemBackgroundUploads = true,
                supportsMultiCopy = true,
            )
        }
    }
}

/**
 * Ente-style 3-tier key hierarchy for Collaborative & Partner Shared Albums (Drive / S3 only — never Telegram).
 * Mirrors Swift `SharedAlbumCrypto.swift` (Tier 1 masterKey -> Tier 2 albumKey -> Tier 3 per-item HKDF key).
 */
object SharedAlbumCrypto {
    private val rng = SecureRandom()

    data class WrappedAlbumKey(
        val albumId: String,
        val sealedBoxBase64: String,
    )

    fun validateProvider(kind: StorageKind) {
        if (!StorageCapabilities.forKind(kind).supportsCollaborativeAlbums) {
            throw IllegalArgumentException("Collaborative albums require Google Drive or S3, never Telegram.")
        }
    }

    fun generateAlbumKey(): ByteArray = ByteArray(32).also(rng::nextBytes)

    fun wrapForOwner(albumKey: ByteArray, albumId: String, masterKey: ByteArray): WrappedAlbumKey {
        require(albumKey.size == 32 && masterKey.size == 32) { "Keys must be 32 bytes" }
        val sealed = sealGcm(albumKey, masterKey, "lelvo-album-key-v1:$albumId".toByteArray(Charsets.UTF_8))
        return WrappedAlbumKey(albumId, Base64.getEncoder().encodeToString(sealed))
    }

    fun unwrapForOwner(wrapped: WrappedAlbumKey, masterKey: ByteArray): ByteArray {
        require(masterKey.size == 32) { "Key must be 32 bytes" }
        val combined = Base64.getDecoder().decode(wrapped.sealedBoxBase64)
        return openGcm(combined, masterKey, "lelvo-album-key-v1:${wrapped.albumId}".toByteArray(Charsets.UTF_8))
    }

    /** Tier 3: Derives a unique per-item 256-bit key via HKDF-SHA256 from albumKey + itemSalt + itemId. */
    fun deriveItemKey(albumKey: ByteArray, itemId: String, itemSalt: ByteArray): ByteArray {
        require(albumKey.size == 32 && itemSalt.size >= 16) { "Invalid key or salt length" }
        val prk = hmacSha256(itemSalt, albumKey)
        val info = "lelvo-shared-item-v1:$itemId".toByteArray(Charsets.UTF_8)
        return hmacSha256(prk, info + byteArrayOf(1))
    }

    fun encryptItem(plaintext: ByteArray, albumKey: ByteArray, itemId: String, itemSalt: ByteArray): ByteArray {
        val itemKey = deriveItemKey(albumKey, itemId, itemSalt)
        return sealGcm(plaintext, itemKey, "lelvo-shared-item-v1:$itemId".toByteArray(Charsets.UTF_8))
    }

    fun decryptItem(ciphertext: ByteArray, albumKey: ByteArray, itemId: String, itemSalt: ByteArray): ByteArray {
        val itemKey = deriveItemKey(albumKey, itemId, itemSalt)
        return openGcm(ciphertext, itemKey, "lelvo-shared-item-v1:$itemId".toByteArray(Charsets.UTF_8))
    }

    private fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    private fun sealGcm(plaintext: ByteArray, key: ByteArray, aad: ByteArray): ByteArray {
        val nonce = ByteArray(12).also(rng::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        val ct = cipher.doFinal(plaintext)
        return nonce + ct
    }

    private fun openGcm(combined: ByteArray, key: ByteArray, aad: ByteArray): ByteArray {
        require(combined.size >= 28) { "Ciphertext too short" }
        val nonce = combined.copyOfRange(0, 12)
        val ct = combined.copyOfRange(12, combined.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        return cipher.doFinal(ct)
    }
}
