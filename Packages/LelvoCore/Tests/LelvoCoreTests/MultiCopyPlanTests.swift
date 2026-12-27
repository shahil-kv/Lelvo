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
        XCTAssertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 1, isPlus: false))
        XCTAssertFalse(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 3, isPlus: false))
        XCTAssertTrue(MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: 1, isPlus: true))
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
        XCTAssertFalse(MultiCopyPlan.supportsAutomaticSecondCopy(from: .drive))
    }
}
