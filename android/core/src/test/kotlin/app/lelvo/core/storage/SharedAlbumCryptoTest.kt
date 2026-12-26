package app.lelvo.core.storage

import app.lelvo.core.onboarding.StorageKind
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SharedAlbumCryptoTest {
    @Test
    fun capabilitiesMatrixEnforcesTelegramVsDrive() {
        val tg = StorageCapabilities.forKind(StorageKind.Telegram)
        assertFalse(tg.supportsPublicShareLinks)
        assertFalse(tg.supportsCollaborativeAlbums)
        assertFalse(tg.supportsSystemBackgroundUploads)
        assertTrue(tg.supportsMultiCopy)

        val drive = StorageCapabilities.forKind(StorageKind.OwnCloud)
        assertTrue(drive.supportsPublicShareLinks)
        assertTrue(drive.supportsCollaborativeAlbums)
        assertTrue(drive.supportsSystemBackgroundUploads)
        assertTrue(drive.supportsMultiCopy)

        assertFailsWith<IllegalArgumentException> {
            SharedAlbumCrypto.validateProvider(StorageKind.Telegram)
        }
        SharedAlbumCrypto.validateProvider(StorageKind.OwnCloud)
    }

    @Test
    fun ownerWrapAndItemEncryptionRoundTrip() {
        val master = SharedAlbumCrypto.generateAlbumKey()
        val albumKey = SharedAlbumCrypto.generateAlbumKey()
        val wrapped = SharedAlbumCrypto.wrapForOwner(albumKey, "alb-1", master)
        assertContentEquals(albumKey, SharedAlbumCrypto.unwrapForOwner(wrapped, master))

        val salt = ByteArray(16) { 0x42 }
        val photo = "sample-photo-bytes".toByteArray()
        val ct = SharedAlbumCrypto.encryptItem(photo, albumKey, "item-9", salt)
        assertContentEquals(photo, SharedAlbumCrypto.decryptItem(ct, albumKey, "item-9", salt))
    }
}
