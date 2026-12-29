import CryptoKit
import XCTest
@testable import LelvoCore

final class MultiCopyPlanTests: XCTestCase {
    private let telegram = LibraryLocation.telegram(chatId: -1001234567890)
    private let telegramOther = LibraryLocation.telegram(chatId: -1009999999999)
    private let drive = LibraryLocation.drive(folderId: "folder-abc", libraryId: "0123456789abcdef0123456789abcdef")

    func testSecondCopyRequiresDifferentProviderKind() {
        XCTAssertTrue(MultiCopyPlan.isEligibleSecondCopy(primary: telegram, candidate: drive))
        XCTAssertTrue(MultiCopyPlan.isEligibleSecondCopy(primary: drive, candidate: telegram))
        XCTAssertFalse(MultiCopyPlan.isEligibleSecondCopy(primary: telegram, candidate: telegram))
        // Telegram API rule: never spread one library across multiple Telegram channels/accounts.
        XCTAssertFalse(MultiCopyPlan.isEligibleSecondCopy(primary: telegram, candidate: telegramOther))
    }

    func testFullyProtectedRequiresAllDestinationsAndAllParts() {
        let partial = ItemCopyRecord(
            itemId: "item-1",
            expectedPartCount: 2,
            confirmedParts: [telegram.key: [0, 1], drive.key: [0]]
        )
        XCTAssertFalse(MultiCopyPlan.isFullyProtected(item: partial, requiredDestinationKeys: [telegram.key, drive.key]))

        let complete = ItemCopyRecord(
            itemId: "item-2",
            expectedPartCount: 2,
            confirmedParts: [telegram.key: [0, 1], drive.key: [0, 1]]
        )
        XCTAssertTrue(MultiCopyPlan.isFullyProtected(item: complete, requiredDestinationKeys: [telegram.key, drive.key]))
    }

    func testSummarizeCountsProtectedPartialAndPendingPerDestination() {
        let destinations = [
            CopyDestination(location: telegram, displayName: "Telegram Library", role: .primary),
            CopyDestination(location: drive, displayName: "Google Drive", role: .secondary),
        ]
        let items = [
            ItemCopyRecord(itemId: "a", expectedPartCount: 1, confirmedParts: [telegram.key: [0], drive.key: [0]]),
            ItemCopyRecord(itemId: "b", expectedPartCount: 1, confirmedParts: [telegram.key: [0]]),
            ItemCopyRecord(itemId: "c", expectedPartCount: 2, confirmedParts: [telegram.key: [0]]),
        ]
        let summary = MultiCopyPlan.summarize(items: items, destinations: destinations)
        XCTAssertEqual(summary.totalItems, 3)
        XCTAssertEqual(summary.fullyProtectedCount, 1)
        XCTAssertEqual(summary.partialCount, 1)
        XCTAssertEqual(summary.verifiedByDestination[telegram.key], 2)
        XCTAssertEqual(summary.pendingByDestination[telegram.key], 1)
        XCTAssertEqual(summary.verifiedByDestination[drive.key], 1)
        XCTAssertEqual(summary.pendingByDestination[drive.key], 2)
    }

    func testAuditDetectsRepairableMissingPartsAndUnrecoverableItems() {
        let items = [
            ItemCopyRecord(itemId: "ok", expectedPartCount: 2, confirmedParts: [telegram.key: [0, 1], drive.key: [0, 1]]),
            ItemCopyRecord(itemId: "tg-missing", expectedPartCount: 2, confirmedParts: [telegram.key: [0], drive.key: [0, 1]]),
            ItemCopyRecord(itemId: "drive-missing", expectedPartCount: 1, confirmedParts: [telegram.key: [0], drive.key: []]),
            ItemCopyRecord(itemId: "both-missing", expectedPartCount: 2, confirmedParts: [telegram.key: [0], drive.key: [1]]),
        ]
        let report = MultiCopyPlan.audit(items: items, primaryKey: telegram.key, secondaryKey: drive.key)
        XCTAssertEqual(report.checkedItemCount, 4)
        XCTAssertEqual(report.healthyItemCount, 1)
        XCTAssertFalse(report.isHealthy)
        XCTAssertEqual(report.repairActions.count, 2)
        XCTAssertEqual(report.repairActions[0], CopyRepairAction(
            itemId: "tg-missing",
            sourceDestinationKey: drive.key,
            targetDestinationKey: telegram.key,
            missingPartIndices: [1]
        ))
        XCTAssertEqual(report.repairActions[1], CopyRepairAction(
            itemId: "drive-missing",
            sourceDestinationKey: telegram.key,
            targetDestinationKey: drive.key,
            missingPartIndices: [0]
        ))
        XCTAssertEqual(report.unrecoverableItemIds, ["both-missing"])
    }

    func testExpirationPausesSecondaryButKeepsPrimaryActive() {
        let primary = CopyDestination(location: telegram, displayName: "Telegram", role: .primary, state: .active)
        let secondary = CopyDestination(location: drive, displayName: "Google Drive", role: .secondary, state: .active)
        XCTAssertEqual(MultiCopyPlan.effectiveState(for: primary, isPlus: false), .active)
        XCTAssertEqual(MultiCopyPlan.effectiveState(for: secondary, isPlus: false), .pausedByExpiration)
        XCTAssertEqual(MultiCopyPlan.effectiveState(for: secondary, isPlus: true), .active)
    }

    func testMultipleLibrariesFirstFreeAdditionalRequiresPlus() {
        XCTAssertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 0, isPlus: false))
        XCTAssertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: -1, isPlus: false))
        XCTAssertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 1, isPlus: false))
        // Expiration promise: expired Plus users with multiple existing libraries can still open them,
        // while creating further libraries requires Plus again.
        XCTAssertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 2, isPlus: false))
        XCTAssertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 3, isPlus: false))
        XCTAssertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 0, isPlus: true))
        XCTAssertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 1, isPlus: true))
        XCTAssertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 5, isPlus: true))
    }

    func testArePartsVerifiedRejectsPartialOrMismatchedSizes() {
        XCTAssertTrue(MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: [0: 100, 1: 200], expectedSizes: [100, 200]))
        // Missing part 1 even if count looks right via bogus index 2
        XCTAssertFalse(MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: [0: 100, 2: 200], expectedSizes: [100, 200]))
        // Size changed after edit
        XCTAssertFalse(MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: [0: 100, 1: 199], expectedSizes: [100, 200]))
        // Partial multi-part video
        XCTAssertFalse(MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: [0: 100], expectedSizes: [100, 200]))
        // Empty expectations never pass
        XCTAssertFalse(MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: [0: 100], expectedSizes: []))
    }

    func testSupportsAutomaticSecondCopyMatchesImplementedProviders() {
        XCTAssertTrue(MultiCopyPlan.supportsAutomaticSecondCopy(from: .telegram))
        XCTAssertTrue(MultiCopyPlan.supportsAutomaticSecondCopy(from: .drive))
        XCTAssertEqual(MultiCopyPlan.defaultSecondaryKind(for: .telegram), .drive)
        XCTAssertEqual(MultiCopyPlan.defaultSecondaryKind(for: .drive), .telegram)
    }

    func testMirrorPartsRespectsIncludeSmoothPreviewWithoutShiftingOriginalIndices() {
        var video = MediaItem(
            id: UUID().uuidString.lowercased(),
            localIdentifier: "local-vid",
            sha256: String(repeating: "a", count: 64),
            filename: "IMG_4K.MOV",
            kind: .video,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            fileSize: 80_000_000,
            encrypted: true,
            status: .backedUp
        )
        video.cloudParts = [
            CaptionMeta.Role.original.rawValue: [RemoteFile(messageId: 1, fileId: "f1", fileUniqueId: "u1", size: 80_000_512)],
            CaptionMeta.Role.thumbnail.rawValue: [RemoteFile(messageId: 2, fileId: "f2", fileUniqueId: "u2", size: 24_000)],
            CaptionMeta.Role.adjustment.rawValue: [RemoteFile(messageId: 3, fileId: "f3", fileUniqueId: "u3", size: 1_200)],
            CaptionMeta.Role.smoothPreview.rawValue: [RemoteFile(messageId: 4, fileId: "f4", fileUniqueId: "u4", size: 3_200_000)],
        ]

        let withFastCopy = MultiCopyPlan.mirrorParts(for: video, includeSmoothPreview: true)
        let withoutFastCopy = MultiCopyPlan.mirrorParts(for: video, includeSmoothPreview: false)

        XCTAssertEqual(withFastCopy.map(\.role), [.original, .thumbnail, .adjustment, .smoothPreview])
        XCTAssertEqual(withoutFastCopy.map(\.role), [.original, .thumbnail, .adjustment])
        // Indices of original, thumbnail, and adjustment stay identical when fast copy is toggled off.
        XCTAssertEqual(withFastCopy.prefix(3).map(\.flatIndex), withoutFastCopy.map(\.flatIndex))
    }

    func testMirroredPartsDecodeIntoRestorableLibraryItem() throws {
        let keys = E2EKeys(master: CryptoKit.SymmetricKey(size: .bits256))
        let itemId = UUID().uuidString.lowercased()
        let origHash = String(repeating: "a", count: 64)
        let pvHash = String(repeating: "b", count: 64)
        let thumbHash = String(repeating: "c", count: 64)
        var item = MediaItem(
            id: itemId,
            localIdentifier: "local-1",
            sha256: origHash,
            filename: "IMG_1001.HEIC",
            kind: .livePhoto,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            latitude: 37.3349,
            longitude: -122.0090,
            pixelWidth: 4032,
            pixelHeight: 3024,
            fileSize: 3_500_000,
            encrypted: true,
            status: .backedUp
        )
        item.pairedVideoFilename = "IMG_1001.MOV"
        item.pairedVideoSize = 1_200_000
        item.cloudParts = [
            "o": [
                RemoteFile(messageId: 10, fileId: "f1", fileUniqueId: "u1", size: 2_000_000),
                RemoteFile(messageId: 11, fileId: "f2", fileUniqueId: "u2", size: 1_500_512),
            ],
            "pv": [RemoteFile(messageId: 12, fileId: "f3", fileUniqueId: "u3", size: 1_200_256)],
            "t": [RemoteFile(messageId: 13, fileId: "f4", fileUniqueId: "u4", size: 24_576)],
        ]
        item.roleHashes = ["o": origHash, "pv": pvHash, "t": thumbHash]
        item.expectedParts = ["o": 2, "pv": 1, "t": 1]
        item.albums = ["Trips"]
        item.favorite = true
        item.mimeType = "image/heic"
        item.sourceLocalIdentifier = "orig-device-asset-42"

        let plans = MultiCopyPlan.mirrorParts(for: item)
        XCTAssertEqual(plans.count, 4)

        // Simulate writing to Google Drive and scanning the Drive folder back with LibraryIndexer.
        var scanned: [CloudMessage] = []
        for (i, plan) in plans.enumerated() {
            let encoded = try CaptionCodec.encode(plan.meta, captionKey: keys.captionKey)
            XCTAssertTrue(encoded.hasPrefix(CaptionCodec.encryptedPrefix))
            let decoded = try CaptionCodec.decode(encoded, captionKey: keys.captionKey)
            scanned.append(CloudMessage(
                messageId: Int64(100 + i),
                meta: decoded,
                fileId: "drive-file-\(i)",
                uniqueId: "sha-\(i)",
                size: plan.file.size,
                objectRef: ObjectRef(provider: .drive, id: "drive-file-\(i)")
            ))
        }

        let rebuilt = LibraryIndexer.build(scanned)
        XCTAssertEqual(rebuilt.items.count, 1)
        let restored = try XCTUnwrap(rebuilt.items.first)
        XCTAssertEqual(restored.id, itemId)
        XCTAssertEqual(restored.status, .backedUp)
        XCTAssertEqual(restored.filename, "IMG_1001.HEIC")
        XCTAssertEqual(restored.mimeType, "image/heic")
        XCTAssertEqual(restored.sourceLocalIdentifier, "orig-device-asset-42")
        XCTAssertEqual(restored.kind, .livePhoto)
        XCTAssertEqual(restored.parts("o").count, 2)
        XCTAssertEqual(restored.parts("pv").count, 1)
        XCTAssertEqual(restored.parts("t").count, 1)
        XCTAssertEqual(restored.albums, ["Trips"])
        XCTAssertEqual(restored.favorite, true)
    }

    func testCanMirrorItemEnforcesE2EOnDriveAndRequiresCloudParts() {
        var encryptedItem = MediaItem(
            id: UUID().uuidString.lowercased(),
            localIdentifier: "local-1",
            sha256: String(repeating: "a", count: 64),
            filename: "IMG_1.HEIC",
            kind: .photo,
            creationDate: nil,
            fileSize: 1000,
            encrypted: true,
            status: .backedUp
        )
        // Missing cloud parts -> cannot mirror
        XCTAssertFalse(MultiCopyPlan.canMirrorItem(encryptedItem, libraryEncrypted: true, destinationKind: .drive))

        encryptedItem.original = RemoteFile(messageId: 1, fileId: "f1", fileUniqueId: "u1", size: 1060)
        XCTAssertTrue(MultiCopyPlan.canMirrorItem(encryptedItem, libraryEncrypted: true, destinationKind: .drive))
        // Unencrypted library -> refused for Drive (D-010)
        XCTAssertFalse(MultiCopyPlan.canMirrorItem(encryptedItem, libraryEncrypted: false, destinationKind: .drive))

        var plainItem = encryptedItem
        plainItem.encrypted = false
        // Plain item in mixed library -> refused for Drive (D-010)
        XCTAssertFalse(MultiCopyPlan.canMirrorItem(plainItem, libraryEncrypted: true, destinationKind: .drive))
    }
}
