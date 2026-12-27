package app.lelvo.core.storage

import app.lelvo.core.onboarding.StorageKind
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ShareLinkTest {
    @Test
    fun rejectsTelegramAsShareHost() {
        assertNull(ShareHostKind.fromStorageKind(StorageKind.Telegram))
        assertEquals(ShareHostKind.Drive, ShareHostKind.fromStorageKind(StorageKind.OwnCloud))
    }

    @Test
    fun urlRoundTripsWithKeyStrictlyInFragment() {
        val key = ShareLink.generateKey()
        assertEquals(32, key.size)
        val url = ShareLink.buildUrl(ShareHostKind.Drive, "1aBcDeFgHiJk", key)
        assertTrue(url.contains("#"))
        assertTrue(!url.contains("?"))

        val parsed = ShareLink.parseUrl(url)
        assertEquals(ShareHostKind.Drive, parsed.host)
        assertEquals("1aBcDeFgHiJk", parsed.manifestObjectId)
        assertContentEquals(key, parsed.key)
    }

    @Test
    fun parseRejectsMissingFragmentOrWrongKeyLength() {
        assertFailsWith<ShareLinkException> { ShareLink.parseUrl("https://lelvo.app/s/d/abc123") }
        assertFailsWith<ShareLinkException> { ShareLink.parseUrl("https://lelvo.app/s/d/abc123#AAAA") }
    }

    @Test
    fun manifestEncryptsDecryptsAndEnforcesExpiryAndWrongKey() {
        val key = ShareLink.generateKey()
        val wrongKey = ShareLink.generateKey()
        val now = 1_766_700_000L
        val manifest = ShareManifest(
            id = "share-1",
            title = "Goa Trip",
            createdAt = now,
            expiresAt = ShareExpiry.Hours24.expiresAtSec(now),
            allowDownload = true,
            items = listOf(
                SharedMediaEntry(
                    id = "i1", name = "sunset.heic", mime = "image/heic",
                    size = 2_400_000L, width = 4032, height = 3024, objectId = "obj1", thumbId = "t1",
                ),
            ),
        )

        val sealed = ShareLink.encryptManifest(manifest, key)
        val opened = ShareLink.decryptManifest(sealed, key, nowSec = now + 3600L)
        assertEquals(manifest, opened)

        assertFailsWith<ShareLinkException> { ShareLink.decryptManifest(sealed, wrongKey, nowSec = now) }
        assertFailsWith<ShareLinkException> { ShareLink.decryptManifest(sealed, key, nowSec = now + 25L * 3600L) }
    }

    @Test
    fun blobEncryptionRoundTripsAndBindsToItemId() {
        val key = ShareLink.generateKey()
        val payload = "fake-jpeg-bytes-12345".toByteArray(Charsets.UTF_8)
        val sealed = ShareLink.encryptBlob(payload, key, "item-A")
        val opened = ShareLink.decryptBlob(sealed, key, "item-A")
        assertContentEquals(payload, opened)

        assertFailsWith<ShareLinkException> { ShareLink.decryptBlob(sealed, key, "item-B") }
    }

    @Test
    fun parseRejectsNonHttpsSchemeAndThumbBlobUsesIsolatedAad() {
        val key = ShareLink.generateKey()
        val keyB64 = ShareLink.base64UrlEncode(key)
        assertFailsWith<ShareLinkException> { ShareLink.parseUrl("http://lelvo.app/s/d/1aBcDeFgHiJk#$keyB64") }

        val thumbPayload = "jpeg-preview".toByteArray(Charsets.UTF_8)
        val thumbId = ShareLink.thumbItemId("item-A")
        val sealedThumb = ShareLink.encryptBlob(thumbPayload, key, thumbId)
        assertContentEquals(thumbPayload, ShareLink.decryptBlob(sealedThumb, key, thumbId))
        assertFailsWith<ShareLinkException> { ShareLink.decryptBlob(sealedThumb, key, "item-A") }

        assertTrue(ShareLink.isWebDisplayableImage("image/jpeg"))
        assertTrue(ShareLink.isWebDisplayableImage("IMAGE/PNG; charset=utf-8"))
        assertTrue(!ShareLink.isWebDisplayableImage("image/heic"))
        assertTrue(!ShareLink.isWebDisplayableImage("image/svg+xml"))
        assertEquals(100L * 1024L * 1024L, ShareLink.MAX_ITEM_BYTES)
    }
}
