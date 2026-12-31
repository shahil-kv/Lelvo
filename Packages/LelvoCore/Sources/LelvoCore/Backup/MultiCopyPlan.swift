import Foundation

/// Role of a storage destination within a library's 3-2-1 backup configuration.
public enum CopyRole: String, Codable, Equatable, Sendable {
    case primary
    case secondary
}

/// Health state of a single destination. One destination pausing or hitting quota never blocks the other.
public enum CopyDestinationState: String, Codable, Equatable, Sendable {
    case active
    case syncing
    case rateLimited
    case quotaFull
    case needsReconnect
    case pausedByExpiration
}

/// One configured cloud destination for a library.
public struct CopyDestination: Equatable, Codable, Sendable, Identifiable {
    public var id: String { location.key }
    public var location: LibraryLocation
    public var displayName: String
    public var role: CopyRole
    public var state: CopyDestinationState

    public init(location: LibraryLocation, displayName: String, role: CopyRole, state: CopyDestinationState = .active) {
        self.location = location
        self.displayName = displayName
        self.role = role
        self.state = state
    }
}

/// Per-item verification record across configured destinations.
public struct ItemCopyRecord: Equatable, Sendable {
    public var itemId: String
    public var expectedPartCount: Int
    /// Confirmed part indices (0..<expectedPartCount) per destination key.
    public var confirmedParts: [String: Set<Int>]

    public init(itemId: String, expectedPartCount: Int, confirmedParts: [String: Set<Int>]) {
        self.itemId = itemId
        self.expectedPartCount = expectedPartCount
        self.confirmedParts = confirmedParts
    }

    public func isComplete(on destinationKey: String) -> Bool {
        guard expectedPartCount > 0 else { return false }
        guard let parts = confirmedParts[destinationKey] else { return false }
        return parts.count >= expectedPartCount && (0..<expectedPartCount).allSatisfy { parts.contains($0) }
    }

    public func missingPartIndices(on destinationKey: String) -> [Int] {
        guard expectedPartCount > 0 else { return [] }
        let present = confirmedParts[destinationKey] ?? []
        return (0..<expectedPartCount).filter { !present.contains($0) }
    }
}

/// Aggregate protection counts across a library's configured destinations.
public struct MultiCopySummary: Equatable, Sendable {
    public var totalItems: Int
    /// Items confirmed with all expected parts on EVERY required destination.
    public var fullyProtectedCount: Int
    /// Items confirmed on at least one destination, but waiting on another.
    public var partialCount: Int
    /// Per-destination verified item counts.
    public var verifiedByDestination: [String: Int]
    /// Per-destination remaining item counts.
    public var pendingByDestination: [String: Int]

    public init(
        totalItems: Int,
        fullyProtectedCount: Int,
        partialCount: Int,
        verifiedByDestination: [String: Int],
        pendingByDestination: [String: Int]
    ) {
        self.totalItems = totalItems
        self.fullyProtectedCount = fullyProtectedCount
        self.partialCount = partialCount
        self.verifiedByDestination = verifiedByDestination
        self.pendingByDestination = pendingByDestination
    }
}

/// A single repair action copying missing encrypted parts from a healthy destination to a degraded one.
public struct CopyRepairAction: Equatable, Sendable, Identifiable {
    public var id: String { "\(itemId):\(targetDestinationKey)" }
    public var itemId: String
    public var sourceDestinationKey: String
    public var targetDestinationKey: String
    public var missingPartIndices: [Int]

    public init(itemId: String, sourceDestinationKey: String, targetDestinationKey: String, missingPartIndices: [Int]) {
        self.itemId = itemId
        self.sourceDestinationKey = sourceDestinationKey
        self.targetDestinationKey = targetDestinationKey
        self.missingPartIndices = missingPartIndices
    }
}

/// Result of comparing expected parts against what each destination currently holds.
public struct IntegrityAuditReport: Equatable, Sendable {
    public var checkedAt: Date
    public var checkedItemCount: Int
    public var healthyItemCount: Int
    public var repairActions: [CopyRepairAction]
    /// Items missing parts on ALL destinations (cannot be auto-repaired from cloud).
    public var unrecoverableItemIds: [String]

    public var isHealthy: Bool { repairActions.isEmpty && unrecoverableItemIds.isEmpty }
    public var missingPartTotal: Int { repairActions.reduce(0) { $0 + $1.missingPartIndices.count } }

    public init(
        checkedAt: Date,
        checkedItemCount: Int,
        healthyItemCount: Int,
        repairActions: [CopyRepairAction],
        unrecoverableItemIds: [String]
    ) {
        self.checkedAt = checkedAt
        self.checkedItemCount = checkedItemCount
        self.healthyItemCount = healthyItemCount
        self.repairActions = repairActions
        self.unrecoverableItemIds = unrecoverableItemIds
    }
}

/// One concrete cloud part to mirror onto a secondary destination, paired with its standard Format-1 `CaptionMeta`
/// so the secondary cloud folder is a 100% self-contained, restorable Lelvo library (CLOUD_FORMAT §3, §10).
public struct MirrorPartPlan: Equatable, Sendable {
    public var flatIndex: Int
    public var role: CaptionMeta.Role
    public var partIndexInRole: Int
    public var partCountInRole: Int
    public var file: RemoteFile
    public var meta: CaptionMeta

    public init(
        flatIndex: Int,
        role: CaptionMeta.Role,
        partIndexInRole: Int,
        partCountInRole: Int,
        file: RemoteFile,
        meta: CaptionMeta
    ) {
        self.flatIndex = flatIndex
        self.role = role
        self.partIndexInRole = partIndexInRole
        self.partCountInRole = partCountInRole
        self.file = file
        self.meta = meta
    }
}

/// Pure, cross-platform rules for Multi-Copy Backup (3-2-1 Safety) and Integrity Audit.
/// Mirrors `app.lelvo.core.backup.MultiCopyPlan` on Android.
public enum MultiCopyPlan {
    /// Stable role ordering used when enumerating parts to mirror and verify.
    /// `.smoothPreview` (`sp`) is intentionally last so toggling per-provider Fast video copies on or off
    /// never shifts indices of originals, edits, thumbnails, or metadata in existing confirmation ledgers.
    public static let mirrorRoleOrder: [CaptionMeta.Role] = [
        .original, .pairedVideo, .edited, .thumbnail, .screenCopy,
        .adjustment, .adjustmentSecondary, .rawAlternate, .editedPairedVideo, .metadata,
        .smoothPreview,
    ]

    /// Builds the ordered list of parts + standard Format-1 `CaptionMeta` to mirror `item` to a secondary cloud
    /// (e.g. Google Drive Copy 2 or Telegram Copy 2) so the secondary library restores identically through `LibraryIndexer`.
    /// Set `includeSmoothPreview` to `false` when the user turned Fast video copies off for the secondary provider.
    public static func mirrorParts(
        for item: MediaItem,
        src: String = "ios",
        includeSmoothPreview: Bool = true
    ) -> [MirrorPartPlan] {
        let kind: CaptionMeta.Kind = item.kind == .livePhoto ? .live : (item.kind == .video ? .video : .photo)
        var out: [MirrorPartPlan] = []
        var flatIndex = 0

        for role in mirrorRoleOrder {
            if role == .smoothPreview && !includeSmoothPreview { continue }
            let roleParts: [RemoteFile]
            if item.cloudParts != nil {
                roleParts = item.parts(role.rawValue)
            } else {
                switch role {
                case .original: roleParts = item.original.map { [$0] } ?? []
                case .pairedVideo: roleParts = item.pairedVideo.map { [$0] } ?? []
                case .thumbnail: roleParts = item.thumbnail.map { [$0] } ?? []
                default: roleParts = []
                }
            }
            guard !roleParts.isEmpty else { continue }

            let roleHash = normalizedHash(item.roleHashes?[role.rawValue], fallback: item.sha256)
            let roleName = filename(for: role, item: item)
            let roleSize = plaintextSize(for: role, item: item, roleParts: roleParts)
            let isSplit = roleParts.count > 1

            for (partIdx, file) in roleParts.enumerated() {
                var meta = CaptionMeta(
                    id: item.id,
                    role: role,
                    kind: kind,
                    sha256: roleHash,
                    name: roleName,
                    size: roleSize
                )
                meta.m = role == .original ? item.mimeType : (role == .thumbnail ? "image/jpeg" : nil)
                meta.t = item.creationDate.map { Int64($0.timeIntervalSince1970) }
                meta.tz = item.tzOffsetMinutes
                if let lat = item.latitude, let lon = item.longitude {
                    meta.g = CaptionMeta.roundedGPS(lat, lon)
                }
                if item.pixelWidth > 0 { meta.wh = [item.pixelWidth, item.pixelHeight] }
                meta.d = role == .thumbnail ? nil : item.duration
                meta.c = item.codec
                meta.hdr = item.hdr
                meta.a = item.albums?.isEmpty == false ? item.albums : nil
                meta.fav = item.favorite == true ? 1 : nil
                meta.l = item.sourceLocalIdentifier ?? item.localIdentifier
                meta.ed = (role == .original && item.hasEdit == true) ? 1 : nil
                meta.hid = item.hidden == true ? 1 : nil
                meta.th = role == .original ? item.thumbHash : nil
                meta.e = item.encrypted ? 1 : nil
                meta.src = src
                if isSplit {
                    let nominalPartSize = partIdx == 0 ? file.size : roleParts[0].size
                    meta.p = [Int64(partIdx), Int64(roleParts.count), nominalPartSize]
                }

                out.append(MirrorPartPlan(
                    flatIndex: flatIndex,
                    role: role,
                    partIndexInRole: partIdx,
                    partCountInRole: roleParts.count,
                    file: file,
                    meta: meta
                ))
                flatIndex += 1
            }
        }
        return out
    }

    private static func normalizedHash(_ candidate: String?, fallback: String) -> String {
        if let c = candidate, c.count == 64 { return c }
        if fallback.count == 64 { return fallback }
        return String(repeating: "0", count: 64)
    }

    private static func filename(for role: CaptionMeta.Role, item: MediaItem) -> String {
        switch role {
        case .original: return item.filename
        case .pairedVideo: return item.pairedVideoFilename ?? item.filename
        case .edited: return item.editedFilename ?? item.filename
        case .thumbnail: return "thumb.jpg"
        default: return item.roleNames?[role.rawValue] ?? item.filename
        }
    }

    private static func plaintextSize(for role: CaptionMeta.Role, item: MediaItem, roleParts: [RemoteFile]) -> Int64 {
        switch role {
        case .original: return max(item.fileSize, 1)
        case .pairedVideo: return max(item.pairedVideoSize ?? roleParts.reduce(0) { $0 + $1.size }, 1)
        case .edited: return max(item.editedSize ?? roleParts.reduce(0) { $0 + $1.size }, 1)
        default: return max(roleParts.reduce(0) { $0 + $1.size }, 1)
        }
    }
    /// A second copy must live on a different storage provider kind (e.g. Telegram <-> Google Drive):
    /// never mirror a library onto itself and never spread one library across multiple Telegram accounts.
    public static func isEligibleSecondCopy(primary: LibraryLocation, candidate: LibraryLocation) -> Bool {
        guard !primary.isSameLibrary(as: candidate) else { return false }
        return primary.kind != candidate.kind
    }

    /// Whether this build can set up automatic second-copy cloud mirroring from `primaryKind`.
    /// Supports any pair across Telegram, Google Drive, Dropbox, and OneDrive.
    public static func supportsAutomaticSecondCopy(from primaryKind: StorageKind) -> Bool {
        switch primaryKind {
        case .telegram, .drive, .dropbox, .onedrive, .s3, .webdav: true
        case .lelvoCloud: false
        }
    }

    /// Default secondary provider paired with `primaryKind` for automatic two-copy backup.
    public static func defaultSecondaryKind(for primaryKind: StorageKind) -> StorageKind? {
        switch primaryKind {
        case .telegram: return .drive
        case .drive: return .telegram
        case .dropbox, .onedrive, .s3, .webdav: return .drive
        case .lelvoCloud: return nil
        }
    }

    /// All other cloud providers eligible as a second copy for `primaryKind`.
    public static func candidateSecondaryKinds(for primaryKind: StorageKind, available: [StorageKind]) -> [StorageKind] {
        available.filter { $0 != primaryKind && $0 != .lelvoCloud }
    }

    /// Enforces D-010 (end-to-end encryption on every non-Telegram provider) and prevents mirroring
    /// items that have no recorded cloud parts. Never allows plaintext bytes or captions onto Drive/S3.
    public static func canMirrorItem(
        _ item: MediaItem,
        libraryEncrypted: Bool,
        destinationKind: StorageKind
    ) -> Bool {
        guard item.status == .backedUp else { return false }
        if destinationKind != .telegram {
            guard libraryEncrypted && item.encrypted else { return false }
        }
        return !mirrorParts(for: item).isEmpty
    }

    /// Strict part-level verification (AGENTS.md Rule 1): every expected index `0..<expectedSizes.count`
    /// must be confirmed with the exact expected byte size. Partial uploads or edited-size mismatches fail.
    public static func arePartsVerified(
        confirmedSizeByIndex: [Int: Int64],
        expectedSizes: [Int64]
    ) -> Bool {
        guard !expectedSizes.isEmpty else { return false }
        for (idx, expectedSize) in expectedSizes.enumerated() {
            guard expectedSize > 0, confirmedSizeByIndex[idx] == expectedSize else { return false }
        }
        return true
    }

    /// Free Up Space / "Protected" rule (AGENTS.md 1): an item counts as fully protected ONLY when
    /// every active required destination has confirmed every expected part.
    public static func isFullyProtected(
        item: ItemCopyRecord,
        requiredDestinationKeys: [String]
    ) -> Bool {
        guard !requiredDestinationKeys.isEmpty else { return false }
        return requiredDestinationKeys.allSatisfy { item.isComplete(on: $0) }
    }

    /// Computes summary counts for the Backup dashboard and Destinations section.
    public static func summarize(
        items: [ItemCopyRecord],
        destinations: [CopyDestination]
    ) -> MultiCopySummary {
        let keys = destinations.map(\.id)
        var fullyProtected = 0
        var partial = 0
        var verified: [String: Int] = Dictionary(uniqueKeysWithValues: keys.map { ($0, 0) })
        var pending: [String: Int] = Dictionary(uniqueKeysWithValues: keys.map { ($0, 0) })

        for item in items {
            var completeOnCount = 0
            for key in keys {
                if item.isComplete(on: key) {
                    verified[key, default: 0] += 1
                    completeOnCount += 1
                } else {
                    pending[key, default: 0] += 1
                }
            }
            if !keys.isEmpty && completeOnCount == keys.count {
                fullyProtected += 1
            } else if completeOnCount > 0 {
                partial += 1
            }
        }

        return MultiCopySummary(
            totalItems: items.count,
            fullyProtectedCount: fullyProtected,
            partialCount: partial,
            verifiedByDestination: verified,
            pendingByDestination: pending
        )
    }

    /// Runs an integrity audit across two destinations and produces 1-tap repair actions from the healthy copy.
    /// An empty listing from a disconnected/reset provider must be handled as `needsReconnect` BEFORE calling audit,
    /// never as deletions.
    public static func audit(
        items: [ItemCopyRecord],
        primaryKey: String,
        secondaryKey: String,
        now: Date = Date()
    ) -> IntegrityAuditReport {
        var healthy = 0
        var repairs: [CopyRepairAction] = []
        var unrecoverable: [String] = []

        for item in items {
            let primaryMissing = item.missingPartIndices(on: primaryKey)
            let secondaryMissing = item.missingPartIndices(on: secondaryKey)

            if primaryMissing.isEmpty && secondaryMissing.isEmpty {
                healthy += 1
            } else if !primaryMissing.isEmpty && secondaryMissing.isEmpty {
                repairs.append(CopyRepairAction(
                    itemId: item.itemId,
                    sourceDestinationKey: secondaryKey,
                    targetDestinationKey: primaryKey,
                    missingPartIndices: primaryMissing
                ))
            } else if primaryMissing.isEmpty && !secondaryMissing.isEmpty {
                repairs.append(CopyRepairAction(
                    itemId: item.itemId,
                    sourceDestinationKey: primaryKey,
                    targetDestinationKey: secondaryKey,
                    missingPartIndices: secondaryMissing
                ))
            } else {
                unrecoverable.append(item.itemId)
            }
        }

        return IntegrityAuditReport(
            checkedAt: now,
            checkedItemCount: items.count,
            healthyItemCount: healthy,
            repairActions: repairs,
            unrecoverableItemIds: unrecoverable
        )
    }

    /// Expiration Promise: when Plus expires, existing destinations stay readable/exportable,
    /// new secondary mirroring pauses, and primary backup continues uninterrupted.
    public static func effectiveState(
        for destination: CopyDestination,
        isPlus: Bool
    ) -> CopyDestinationState {
        if destination.role == .secondary && !isPlus {
            return .pausedByExpiration
        }
        return destination.state
    }

    /// Multiple Libraries entitlement rule (Step 2): the first library is free forever;
    /// creating additional libraries requires Plus. Switching/reading existing libraries never requires Plus.
    public static func canCreateAdditionalLibrary(existingLibraryCount: Int, isPlus: Bool) -> Bool {
        existingLibraryCount < 1 || isPlus
    }
}
