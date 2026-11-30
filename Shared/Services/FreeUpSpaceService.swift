import Foundation
import Photos
import LelvoCore

/// Finds items that are provably safe to delete from the phone and deletes them via PhotoKit
/// (iOS always shows its own confirmation). Nothing unverified or larger than 20 MB is ever offered.
final class FreeUpSpaceService: @unchecked Sendable {
    private unowned let env: AppEnvironment
    /// A verification older than this is redone before deletion.
    static let verificationLifetime: TimeInterval = 24 * 60 * 60

    init(environment: AppEnvironment) { self.env = environment }

    /// Backed-up items still on the phone (and unchanged since their backup), so they can be downloaded again.
    func candidates() -> [MediaItem] {
        guard !DemoMode.isActive else { return [] }
        // Locked Folder (#129): Free Up’s list excludes locked. Explicit “remove after lock” still uses `delete`.
        let items = ((try? env.store.items(status: .backedUp)) ?? []).filter {
            $0.sizeClass == .normal && $0.localIdentifier != nil && $0.locked != true
        }
        let assets = env.photos.assets(localIdentifiers: items.compactMap(\.localIdentifier))
        return items.filter { item in
            guard let id = item.localIdentifier, let asset = assets[id] else { return false }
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

    /// Confirms every part of every required resource is still in the channel with the recorded size.
    func verify(_ item: MediaItem) async -> Bool {
        guard item.status == .backedUp, item.sizeClass == .normal, let storage = env.storage else { return false }
        var parts: [RemoteFile] = []
        if item.cloudParts != nil {
            for role in item.requiredCaptionRoles where role != "t" {
                let p = item.parts(role)
                guard !p.isEmpty, p.count == (item.expectedParts?[role] ?? 1) else { return false }
                parts += p
            }
        } else {
            parts = [item.original, item.pairedVideo].compactMap { $0 }
            if item.kind == .livePhoto && item.pairedVideo == nil { return false }
        }
        guard !parts.isEmpty else { return false }
        do {
            if storage.kind == .telegram { try await env.td.waitUntilReady(timeout: 20) }
            for part in parts {
                // Each part is checked where it is stored. A part from another storage than the library's can't be
                // checked here, so the phone copy stays.
                guard part.provider == storage.kind else {
                    AppLog.shared.warn("Verification: a part of \(item.filename) is in another storage; keeping the photo")
                    return false
                }
                guard let info = try await storage.describe(part.ref) else {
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
    func delete(_ items: [MediaItem]) async throws -> Set<String> {
        // A photo may have been deleted from the backup on another device since this list was made. If that can't be
        // checked, nothing goes, and the current state of each item decides, not the state when it was listed.
        do { try await env.library.catchUp() } catch { throw TrashError.needsConnection }
        guard !env.library.needsRepairScan else { throw TrashError.needsConnection }
        let current = (try? env.store.items(ids: items.map(\.id))) ?? []
        var safe: [MediaItem] = []
        for item in current {
            guard isFreshlyVerified(item), item.sizeClass == .normal, item.status == .backedUp else { continue }
            guard let id = item.localIdentifier, let asset = env.photos.asset(localIdentifier: id),
                  !hasUnbackedChanges(item, asset: asset) else { continue }
            // Checked in Telegram again right now: a check from earlier (up to a day old) isn't enough to delete on.
            guard await verify(item) else {
                AppLog.shared.warn("Free up space: kept \(item.filename), it couldn't be confirmed in Telegram just now")
                continue
            }
            safe.append(item)
        }
        let ids = safe.compactMap(\.localIdentifier)
        guard !ids.isEmpty else { return [] }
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
