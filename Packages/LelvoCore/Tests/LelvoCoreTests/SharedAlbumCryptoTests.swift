import Foundation
import Testing
@testable import LelvoCore

@Suite("SharedAlbumCrypto & StorageCapabilities")
struct SharedAlbumCryptoTests {
    @Test("StorageCapabilities rejects public & collaborative sharing on Telegram, allows on Drive")
    func capabilitiesMatrix() {
        let tg = StorageCapabilities.forKind(.telegram)
        #expect(!tg.supportsPublicShareLinks)
        #expect(!tg.supportsCollaborativeAlbums)
        #expect(!tg.supportsSystemBackgroundUploads)
        #expect(tg.supportsMultiCopy)

        let drive = StorageCapabilities.forKind(.drive)
        #expect(drive.supportsPublicShareLinks)
        #expect(drive.supportsCollaborativeAlbums)
        #expect(drive.supportsSystemBackgroundUploads)
        #expect(drive.supportsMultiCopy)

        #expect(throws: SharedAlbumCrypto.AlbumCryptoError.unsupportedProvider) {
            try SharedAlbumCrypto.validateProvider(.telegram)
        }
        #expect(throws: Never.self) {
            try SharedAlbumCrypto.validateProvider(.drive)
        }
    }

    @Test("Tier 1 -> Tier 2: owner wrap/unwrap round-trips and rejects wrong masterKey or albumId")
    func ownerWrapRoundTrip() throws {
        let masterKey = SharedAlbumCrypto.generateAlbumKey()
        let wrongMaster = SharedAlbumCrypto.generateAlbumKey()
        let albumKey = SharedAlbumCrypto.generateAlbumKey()

        let wrapped = try SharedAlbumCrypto.wrapForOwner(albumKey: albumKey, albumId: "alb-1", masterKey: masterKey)
        let unwrapped = try SharedAlbumCrypto.unwrapForOwner(wrapped, masterKey: masterKey)
        #expect(unwrapped == albumKey)

        #expect(throws: SharedAlbumCrypto.AlbumCryptoError.decryptionFailed) {
            try SharedAlbumCrypto.unwrapForOwner(wrapped, masterKey: wrongMaster)
        }

        let tamperedAlbumId = SharedAlbumCrypto.WrappedAlbumKey(
            albumId: "alb-2",
            sealedBoxBase64: wrapped.sealedBoxBase64
        )
        #expect(throws: SharedAlbumCrypto.AlbumCryptoError.decryptionFailed) {
            try SharedAlbumCrypto.unwrapForOwner(tamperedAlbumId, masterKey: masterKey)
        }
    }

    @Test("Tier 2 X25519 partner key exchange: partner unwraps albumKey, stranger fails")
    func partnerKeyExchange() throws {
        let partner = SharedAlbumCrypto.PartnerKeyPair()
        let stranger = SharedAlbumCrypto.PartnerKeyPair()
        let albumKey = SharedAlbumCrypto.generateAlbumKey()

        let wrapped = try SharedAlbumCrypto.wrapForPartner(
            albumKey: albumKey,
            albumId: "trip-kyoto",
            partnerPublicKeyBytes: partner.publicKeyBytes
        )
        let partnerKey = try SharedAlbumCrypto.unwrapForPartner(wrapped, partnerPrivateKey: partner.privateKey)
        #expect(partnerKey == albumKey)

        #expect(throws: SharedAlbumCrypto.AlbumCryptoError.decryptionFailed) {
            try SharedAlbumCrypto.unwrapForPartner(wrapped, partnerPrivateKey: stranger.privateKey)
        }
    }

    @Test("Tier 3 per-item encryption isolates items and binds itemId AAD")
    func itemEncryption() throws {
        let albumKey = SharedAlbumCrypto.generateAlbumKey()
        let salt = Data(repeating: 0xAB, count: 16)
        let photo = Data("original-jpeg-bytes".utf8)

        let ct = try SharedAlbumCrypto.encryptItem(photo, albumKey: albumKey, itemId: "item-1", itemSalt: salt)
        #expect(ct != photo)
        let pt = try SharedAlbumCrypto.decryptItem(ct, albumKey: albumKey, itemId: "item-1", itemSalt: salt)
        #expect(pt == photo)

        // Swapping itemId must fail AAD check.
        #expect(throws: SharedAlbumCrypto.AlbumCryptoError.decryptionFailed) {
            try SharedAlbumCrypto.decryptItem(ct, albumKey: albumKey, itemId: "item-2", itemSalt: salt)
        }
    }
}
