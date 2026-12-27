import Foundation
import Photos
import LelvoCore

/// Finds items that are provably safe to delete from the phone and deletes them via PhotoKit
/// (iOS always shows its own confirmation). Nothing unverified or larger than 20 MB is ever offered.
final class FreeUpSpaceService: @unchecked Sendable {
    private unowned let env: AppEnvironment
    /// A verification older than this is redone before deletion.
    static let verificationLifetime: TimeInterval = 24 * 60 * 60
    /// Items verified within this window (e.g. right before tapping Remove) don't need a second item-by-item Telegram
    /// round-trip after `catchUp()` confirms the channel is current.
    static let recentVerificationGrace: TimeInterval = 10 * 60

    enum DeleteProgress: Sendable, Equatable {
        case catchingUp
        case confirming(done: Int, total: Int)
        case waitingForSystem
    }

    init(environment: AppEnvironment) { self.env = environment }

    /// Backed-up items still on the phone (and unchanged since their backup), so they can be downloaded again.
    func candidates() -> [MediaItem] {
        guard !DemoMode.isActive else { return [] }
        // Locked Folder (#129): Free Up’s list excludes locked. Explicit “remove after lock” still uses `delete`.
        let items = ((try? env.store.items(status: .backedUp)) ?? []).filter {
            $0.sizeClass == .normal && $0.localIdentifier != nil && $0.locked != true
        }
        let assets = env.photos.assets(localIdentifiers: items.compactMap(\.localIdentifier))
        let primaryKey = env.library.location?.key ?? "default"
        let secondarySizes = MultiCopyService.activeSecondaryPartSizes(primaryKey: primaryKey, isPlus: PlusStore.isPlusSnapshot)
        return items.filter { item in
            guard let id = item.localIdentifier, let asset = assets[id] else { return false }
            if let secondarySizes {
                guard MultiCopyService.isItemProtectedOnSecondary(item, secondarySizesByItem: secondarySizes) else {
                    return false
                }
            }
            return !hasUnbackedChanges(item, asset: asset)
        }
    }

    /// Edited (or otherwise changed) on the phone after the backup, or edited with no edit in the cloud:
    /// deleting the phone copy would lose those changes, so such items are never offered.
    func hasUnbackedChanges(_ item: MediaItem, asset: PHAsset) -> Bool {
        EditCheck.mayLoseEdit(cloudHasEdit: item.hasEdit == true && !item.parts("e").isEmpty,
                              phoneHasEdit: env.photos.editedResource(for: asset) != nil,
                              modified: asset.modificationDate, backedUpAt: item.assetModifiedAt ?? item.uploadedAt)
    }

    func isFreshlyVerified(_ item: MediaItem) -> Bool {
        guard let at = item.verifiedAt else { return false }
        return Date().timeIntervalSince(at) < Self.verificationLifetime
    }

    func isJustVerified(_ item: MediaItem) -> Bool {
        guard let at = item.verifiedAt else { return false }
        return Date().timeIntervalSince(at) < Self.recentVerificationGrace
    }

    /// Every part `verify` must find, or nil when the item can't pass (a part never uploaded).
    private func requiredParts(_ item: MediaItem) -> [RemoteFile]? {
        var parts: [RemoteFile] = []
        if item.cloudParts != nil {
            for role in item.requiredCaptionRoles where role != "t" {
                let p = item.parts(role)
                guard !p.isEmpty, p.count == (item.expectedParts?[role] ?? 1) else { return nil }
                parts += p
            }
        } else {
            parts = [item.original, item.pairedVideo].compactMap { $0 }
            if item.kind == .livePhoto && item.pairedVideo == nil { return nil }
        }
        return parts.isEmpty ? nil : parts
    }

    /// What the storage says about every part of `items`, asked in one go where that takes a few calls instead of one
    /// per part (Drive lists the folder: EDGE_CASES F8). nil where asking part by part is the way (Telegram). Fresh:
    /// call it right before the checks it feeds, never keep it.
    func describeParts(of items: [MediaItem], skippingFresh: Bool = true) async throws -> [ObjectRef: ObjectInfo]? {
        guard let storage = env.storage, storage.kind == .drive else { return nil }
        let refs = items.filter { !skippingFresh || !isFreshlyVerified($0) }.flatMap { requiredParts($0) ?? [] }
            .filter { $0.provider == storage.kind }.map(\.ref)
        guard !refs.isEmpty else { return [:] }
        return try await storage.describeAll(refs)
    }

    /// Confirms every part of every required resource is still in the channel with the recorded size. `known`: what
    /// `describeParts` just said; a part missing from it is gone.
    func verify(_ item: MediaItem, known: [ObjectRef: ObjectInfo]? = nil) async -> Bool {
        guard env.library.isUnlocked else { return false }
        guard item.status == .backedUp, item.sizeClass == .normal, let storage = env.storage,
              let parts = requiredParts(item) else { return false }
        do {
            if storage.kind == .telegram { try await env.td.waitUntilReady(timeout: 20) }
            for part in parts {
                // Each part is checked where it is stored. A part from another storage than the library's can't be
                // checked here, so the phone copy stays.
                guard part.provider == storage.kind else {
                    AppLog.shared.warn("Verification: a part of \(item.filename) is in another storage; keeping the photo")
                    return false
                }
                let found = if let known { known[part.ref] } else { try await storage.describe(part.ref) }
                guard let info = found else {
                    AppLog.shared.warn("Verification: a part of \(item.filename) is gone")
                    return false
                }
                guard info.size == part.size else {
                    AppLog.shared.warn("Verification: size mismatch for \(item.filename)")
                    return false
                }
            }
            try env.store.update(id: item.id) { $0.verifiedAt = Date() }
            return true
        } catch {
            AppLog.shared.warn("Verification of \(item.filename) failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Deletes verified items from the photo library. Their records stay, so they remain in the gallery as cloud items.
    /// Returns the local identifiers that are really gone from the photo library.
    func delete(_ items: [MediaItem], requireFreshVerification: Bool = true,
                onProgress: (@Sendable (DeleteProgress) -> Void)? = nil) async throws -> Set<String> {
        guard env.library.isUnlocked else { throw LibraryError.locked }
        // A photo may have been deleted from the backup on another device since this list was made. If that can't be
        // checked, nothing goes, and the current state of each item decides, not the state when it was listed.
        onProgress?(.catchingUp)
        do { try await env.library.catchUp() } catch { throw TrashError.needsConnection }
        guard !env.library.needsRepairScan else { throw TrashError.needsConnection }
        let current = (try? env.store.items(ids: items.map(\.id))) ?? []
        let needsRecheck = current.filter { !isJustVerified($0) }
        // Asked again right now, all at once where the storage can (for items not just verified moments ago).
        let known: [ObjectRef: ObjectInfo]?
        if needsRecheck.isEmpty {
            known = nil
        } else {
            do { known = try await describeParts(of: needsRecheck, skippingFresh: false) } catch {
                AppLog.shared.warn("Free up space: couldn't check \(StorageWords.current.yourLibrary) just now: \(error.localizedDescription)")
                throw TrashError.needsConnection
            }
        }
        // Single batch PhotoKit lookup instead of fetching each asset one by one.
        let assetsById = env.photos.assets(localIdentifiers: current.compactMap(\.localIdentifier))
        let primaryKey = env.library.location?.key ?? "default"
        // Live verification against the secondary cloud right before deletion (AGENTS.md Rule 1).
        let secondaryVerifiedIds = try await MultiCopyService.verifySecondaryItemsLive(
            current,
            primaryKey: primaryKey,
            isPlus: PlusStore.isPlusSnapshot,
            env: env
        )
        var safe: [MediaItem] = []
        var confirmedCount = 0
        for item in current {
            guard (!requireFreshVerification || isFreshlyVerified(item)), item.sizeClass == .normal, item.status == .backedUp else { continue }
            if let secondaryVerifiedIds, !secondaryVerifiedIds.contains(item.id) {
                AppLog.shared.warn("Free up space: kept \(item.filename), it couldn't be confirmed in the second copy just now")
                continue
            }
            guard let id = item.localIdentifier, let asset = assetsById[id],
                  !hasUnbackedChanges(item, asset: asset) else { continue }
            if !isJustVerified(item) {
                confirmedCount += 1
                onProgress?(.confirming(done: confirmedCount, total: needsRecheck.count))
                guard await verify(item, known: known) else {
                    AppLog.shared.warn("Free up space: kept \(item.filename), it couldn't be confirmed in \(StorageWords.current.name) just now")
                    continue
                }
            }
            safe.append(item)
        }
        let ids = safe.compactMap(\.localIdentifier)
        guard !ids.isEmpty else { return [] }
        onProgress?(.waitingForSystem)
        try await env.photos.deleteAssets(ids)
        let stillThere = env.photos.existingIdentifiers(ids)
        let deleted = Set(ids.filter { !stillThere.contains($0) })
        appLog("Freed up space: deleted \(deleted.count) items from the photo library")
        return deleted
    }

    static func bytes(of items: [MediaItem]) -> Int64 {
        items.reduce(0) { $0 + $1.fileSize + ($1.pairedVideoSize ?? 0) }
    }
}
