import Foundation
import Testing
@testable import LelvoCore

@Suite("ShareLink")
struct ShareLinkTests {
    @Test func rejectsTelegramAsShareHost() {
        #expect(ShareHostKind.from(storageKind: .telegram) == nil)
        #expect(ShareHostKind.from(storageKind: .drive) == .drive)
    }

    @Test func urlRoundTripsWithKeyStrictlyInFragment() throws {
        let key = ShareLink.generateKey()
        #expect(key.count == 32)
        let url = try ShareLink.buildURL(host: .drive, manifestObjectId: "1aBcDeFgHiJk", key: key)
        #expect(url.absoluteString.contains("#"))
        #expect(url.query == nil)

        let parsed = try ShareLink.parseURL(url)
        #expect(parsed.host == .drive)
        #expect(parsed.manifestObjectId == "1aBcDeFgHiJk")
        #expect(parsed.key == key)
    }

    @Test func parseRejectsMissingFragmentOrWrongKeyLength() {
        let noFragment = URL(string: "https://lelvo.app/s/d/abc123")!
        #expect(throws: ShareLinkError.invalidURL) {
            _ = try ShareLink.parseURL(noFragment)
        }
        let shortKey = URL(string: "https://lelvo.app/s/d/abc123#AAAA")!
        #expect(throws: ShareLinkError.invalidURL) {
            _ = try ShareLink.parseURL(shortKey)
        }
    }

    @Test func manifestEncryptsDecryptsAndEnforcesExpiryAndWrongKey() throws {
        let key = ShareLink.generateKey()
        let wrongKey = ShareLink.generateKey()
        let now = Date(timeIntervalSince1970: 1_766_700_000)
        let manifest = ShareManifest(
            id: "share-1",
            title: "Goa Trip",
            createdAt: now,
            expiresAt: ShareExpiry.hours24.expirationDate(from: now),
            allowDownload: true,
            items: [
                SharedMediaEntry(id: "i1", name: "sunset.heic", mime: "image/heic", size: 2_400_000, width: 4032, height: 3024, objectId: "obj1", thumbId: "t1")
            ]
        )

        let sealed = try ShareLink.encryptManifest(manifest, key: key)
        let opened = try ShareLink.decryptManifest(sealed, key: key, now: now.addingTimeInterval(3600))
        #expect(opened == manifest)

        #expect(throws: ShareLinkError.decryptionFailed) {
            _ = try ShareLink.decryptManifest(sealed, key: wrongKey, now: now)
        }
        #expect(throws: ShareLinkError.expired) {
            _ = try ShareLink.decryptManifest(sealed, key: key, now: now.addingTimeInterval(25 * 3600))
        }
    }

    @Test func blobEncryptionRoundTripsAndBindsToItemId() throws {
        let key = ShareLink.generateKey()
        let payload = Data("fake-jpeg-bytes-12345".utf8)
        let sealed = try ShareLink.encryptBlob(payload, key: key, itemId: "item-A")
        let opened = try ShareLink.decryptBlob(sealed, key: key, itemId: "item-A")
        #expect(opened == payload)

        #expect(throws: ShareLinkError.decryptionFailed) {
            _ = try ShareLink.decryptBlob(sealed, key: key, itemId: "item-B")
        }
    }

    @Test func parseRejectsNonHttpsSchemeAndThumbBlobUsesIsolatedAad() throws {
        let key = ShareLink.generateKey()
        let keyB64 = ShareLink.base64URLEncode(key)
        let httpUrl = URL(string: "http://lelvo.app/s/d/1aBcDeFgHiJk#\(keyB64)")!
        #expect(throws: ShareLinkError.invalidURL) {
            _ = try ShareLink.parseURL(httpUrl)
        }

        let thumbPayload = Data("jpeg-preview".utf8)
        let thumbId = ShareLink.thumbItemId(for: "item-A")
        let sealedThumb = try ShareLink.encryptBlob(thumbPayload, key: key, itemId: thumbId)
        #expect(try ShareLink.decryptBlob(sealedThumb, key: key, itemId: thumbId) == thumbPayload)
        // Preview blob cannot be swapped into the full-item slot (different AAD).
        #expect(throws: ShareLinkError.decryptionFailed) {
            _ = try ShareLink.decryptBlob(sealedThumb, key: key, itemId: "item-A")
        }

        #expect(ShareLink.isWebDisplayableImage(mime: "image/jpeg"))
        #expect(ShareLink.isWebDisplayableImage(mime: "IMAGE/PNG; charset=utf-8"))
        #expect(!ShareLink.isWebDisplayableImage(mime: "image/heic"))
        #expect(!ShareLink.isWebDisplayableImage(mime: "image/svg+xml"))
        #expect(ShareLink.maxItemBytes == 100 * 1024 * 1024)
    }
}
