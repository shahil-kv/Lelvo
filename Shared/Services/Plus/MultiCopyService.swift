import CryptoKit
import Foundation
import LelvoCore

/// Persisted confirmation record for one mirrored part on the secondary provider.
struct ConfirmedSecondaryPart: Codable, Equatable, Sendable {
    var partIndex: Int
    var ref: ObjectRef
    var size: Int64
    var sha256: String?
}

/// Manages Step 1 Multi-Copy Backup (3-2-1 Safety) and Integrity Audit on iOS and macOS.
/// - Connects a real secondary `StorageProvider` (Google Drive via `GoogleSignIn` + `DriveProvider.createLibrary`)
///   carrying the same `LibraryHeader` so one recovery key unlocks both clouds.
/// - Transfers encrypted CGFE parts directly between providers and confirms every part via
///   `StorageConfirmation.confirms(...)` before recording it (AGENTS.md Rule 1).
/// - Audits secondary health via `StorageProvider.describeAll(...)` (restic check pattern), treating
///   `authExpired`/`authRevoked` as `.needsReconnect` rather than deletion (Duplicati/rclone lesson).
@MainActor
final class MultiCopyService: ObservableObject {
    static let shared = MultiCopyService()

    @Published private(set) var secondaryDestination: CopyDestination?
    @Published private(set) var confirmedPartsByItem: [String: [ConfirmedSecondaryPart]] = [:]
    @Published private(set) var lastAuditReport: IntegrityAuditReport?
    @Published private(set) var isConnecting = false
    @Published private(set) var isAuditing = false
    @Published private(set) var isRepairing = false
    @Published private(set) var mirrorProgress: (done: Int, total: Int)?
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private nonisolated static let destPrefix = "multiCopy.secondary."
    private nonisolated static let lastAuditPrefix = "multiCopy.lastAuditAt."
    private var repairTask: Task<Void, Never>?

    private var currentPrimaryKey: String {
        AppEnvironment.shared.library.location?.key ?? "default"
    }

    private init() {
        reloadForCurrentLibrary()
    }

    var confirmedSecondaryItemIds: Set<String> {
        Set(confirmedPartsByItem.compactMap { $0.value.isEmpty ? nil : $0.key })
    }

    var primaryDestination: CopyDestination? {
        guard let loc = AppEnvironment.shared.library.location else { return nil }
        let name = loc.kind == .telegram ? "Telegram Library" : "Google Drive"
        return CopyDestination(location: loc, displayName: name, role: .primary, state: .active)
    }

    var allDestinations: [CopyDestination] {
        [primaryDestination, secondaryDestination].compactMap { $0 }
    }

    var hasActiveSecondCopy: Bool {
        guard let secondary = secondaryDestination else { return false }
        return MultiCopyPlan.effectiveState(for: secondary, isPlus: PlusStore.shared.isPlus) != .pausedByExpiration
    }

    /// Loads confirmed secondary part counts once for a Free Up Space pass (AGENTS.md Rule 1).
    /// Returns `nil` when no active second copy is configured (so Free Up Space is not gated).
    nonisolated static func activeSecondaryPartCounts(primaryKey: String, isPlus: Bool) -> [String: Int]? {
        guard isPlus else { return nil }
        guard let data = Prefs.defaults.data(forKey: destPrefix + primaryKey),
              let dest = try? JSONDecoder().decode(CopyDestination.self, from: data),
              MultiCopyPlan.effectiveState(for: dest, isPlus: isPlus) != .pausedByExpiration else {
            return nil
        }
        let map = loadLedger(for: primaryKey)
        var counts: [String: Int] = [:]
        counts.reserveCapacity(map.count)
        for (itemId, parts) in map where !parts.isEmpty {
            counts[itemId] = Set(parts.map(\.partIndex)).count
        }
        return counts
    }

    /// Free Up Space safety gate (AGENTS.md Rule 1): when an active second copy is configured,
    /// an item is eligible for local removal only after both destinations have confirmed every part.
    nonisolated static func expectedPartCount(for item: MediaItem) -> Int {
        max(primaryParts(of: item).count, 1)
    }

    func reloadForCurrentLibrary() {
        repairTask?.cancel()
        repairTask = nil
        let key = currentPrimaryKey
        if let data = Prefs.defaults.data(forKey: Self.destPrefix + key),
           let decoded = try? JSONDecoder().decode(CopyDestination.self, from: data) {
            secondaryDestination = decoded
        } else {
            secondaryDestination = nil
        }
        confirmedPartsByItem = Self.loadLedger(for: key)
        lastAuditReport = nil
        mirrorProgress = nil
        statusMessage = nil
        errorMessage = nil
    }

    /// Connects a real secondary cloud destination (Google Drive for a Telegram primary library).
    /// Runs `GoogleSignIn` if needed, creates a real Drive library folder, and copies the primary library's
    /// `LibraryHeader` so the same passphrase / recovery key unlocks both clouds.
    func connectGoogleDriveSecondCopy() async {
        errorMessage = nil
        statusMessage = nil
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to add a second copy."
            return
        }
        guard let primary = AppEnvironment.shared.library.location else {
            errorMessage = "Set up a primary library before adding a second copy."
            return
        }
        guard primary.kind == .telegram else {
            errorMessage = "Your primary library is already on Google Drive."
            return
        }
        guard GoogleSignIn.oauth != nil else {
            errorMessage = "Google Drive sign-in is not configured in this build."
            return
        }
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }

        do {
            if !GoogleSignIn.isSignedIn {
                _ = try await GoogleSignIn.shared.signIn()
            }
            guard let client = AppEnvironment.shared.driveClient() else {
                throw StorageError.authExpired
            }
            let staging = AppEnvironment.shared.stagingDirectory
            let primaryTitle = (try? await AppEnvironment.shared.storage?.title()) ?? LibraryService.titleDefault
            let made = try await DriveProvider.createLibrary(client, title: "\(LibraryNames.plain(primaryTitle)) (Copy 2)", staging: staging)
            guard let provider = AppEnvironment.shared.driveProvider(folderId: made.folderId) else {
                throw StorageError.authExpired
            }
            if let header = AppEnvironment.shared.library.header {
                let lines = header.messageText.split(whereSeparator: \.isNewline).map(String.init)
                try await provider.writeHeader(lines, staging: staging)
            }
            let location = LibraryLocation.drive(folderId: made.folderId, libraryId: made.libraryId)
            guard MultiCopyPlan.isEligibleSecondCopy(primary: primary, candidate: location) else {
                errorMessage = "Choose a different cloud provider for your second copy."
                return
            }
            let dest = CopyDestination(location: location, displayName: "Google Drive", role: .secondary, state: .active)
            persistDestination(dest, for: primary.key)
            secondaryDestination = dest
            statusMessage = "Google Drive connected as your second copy."
            AppLog.shared.log("MultiCopy: created and attached Google Drive second copy")
        } catch GoogleOAuth.SignInError.cancelled {
            // Quietly cancel without showing an error banner.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't connect Google Drive. Try again."
            AppLog.shared.warn("MultiCopy: failed to connect Google Drive (\(error.localizedDescription))")
        }
    }

    /// Re-authenticates Google Drive when the secondary destination is in `.needsReconnect` (Duplicati/rclone lesson).
    func reconnectSecondary() async {
        errorMessage = nil
        statusMessage = nil
        do {
            _ = try await GoogleSignIn.shared.signIn()
            if var dest = secondaryDestination {
                dest.state = .active
                persistDestination(dest, for: currentPrimaryKey)
                secondaryDestination = dest
            }
            statusMessage = "Google Drive reconnected."
        } catch GoogleOAuth.SignInError.cancelled {
            // Quiet
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't reconnect Google Drive. Try again."
        }
    }

    /// Disconnects the second-copy pairing without deleting any files from either cloud.
    func disconnectSecondary() {
        repairTask?.cancel()
        repairTask = nil
        let key = currentPrimaryKey
        Prefs.defaults.removeObject(forKey: Self.destPrefix + key)
        try? FileManager.default.removeItem(at: Self.ledgerURL(for: key))
        secondaryDestination = nil
        confirmedPartsByItem = [:]
        lastAuditReport = nil
        mirrorProgress = nil
        statusMessage = "Second copy disconnected. Existing files in both clouds were not deleted."
        errorMessage = nil
    }

    func stopMirroring() {
        repairTask?.cancel()
        repairTask = nil
        isRepairing = false
        mirrorProgress = nil
        statusMessage = "Mirroring paused."
    }

    /// Runs a real integrity audit against the secondary `StorageProvider` via `describeAll(...)`.
    /// Never deletes or forgets items on auth/network errors (Duplicati/rclone lesson): marks `.needsReconnect` instead.
    func runIntegrityAudit() async {
        guard let primary = primaryDestination, let secondary = secondaryDestination else { return }
        guard !isAuditing else { return }
        isAuditing = true
        errorMessage = nil
        statusMessage = nil
        defer { isAuditing = false }

        let key = primary.id
        var ledger = confirmedPartsByItem
        let secondaryProvider = resolveSecondaryProvider(for: secondary.location)

        // Verify recorded secondary refs still exist with the exact expected byte size.
        if let secondaryProvider {
            let allRefs = ledger.values.flatMap { $0.map(\.ref) }
            if !allRefs.isEmpty {
                do {
                    let remoteInfo = try await secondaryProvider.describeAll(allRefs)
                    var changed = false
                    for (itemId, parts) in ledger {
                        let stillValid = parts.filter { part in
                            guard let info = remoteInfo[part.ref] else { return false }
                            return info.size == part.size
                        }
                        if stillValid.count != parts.count {
                            ledger[itemId] = stillValid.isEmpty ? nil : stillValid
                            changed = true
                        }
                    }
                    if changed {
                        confirmedPartsByItem = ledger
                        Self.saveLedger(ledger, for: key)
                    }
                    updateSecondaryState(.active)
                } catch StorageError.authExpired, StorageError.authRevoked {
                    updateSecondaryState(.needsReconnect)
                    errorMessage = "Google Drive access expired. Reconnect to verify your second copy."
                    return
                } catch {
                    errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't reach Google Drive right now. Try again."
                    return
                }
            }
        } else {
            updateSecondaryState(.needsReconnect)
        }

        let finalLedger = ledger
        let store = AppEnvironment.shared.store
        let report: IntegrityAuditReport = await Task.detached {
            let backedUp = (try? store.items(status: .backedUp)) ?? []
            let records = backedUp.map { item -> ItemCopyRecord in
                let expectedParts = Self.primaryParts(of: item)
                let expectedCount = max(expectedParts.count, 1)
                let primaryIndices = Set(0..<expectedCount)
                let secondaryIndices = Set((finalLedger[item.id] ?? []).map(\.partIndex))
                var map: [String: Set<Int>] = [primary.id: primaryIndices]
                if !secondaryIndices.isEmpty {
                    map[secondary.id] = secondaryIndices
                }
                return ItemCopyRecord(itemId: item.id, expectedPartCount: expectedCount, confirmedParts: map)
            }
            return MultiCopyPlan.audit(items: records, primaryKey: primary.id, secondaryKey: secondary.id)
        }.value

        lastAuditReport = report
        Prefs.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastAuditPrefix + primary.id)
        if report.isHealthy {
            statusMessage = "Integrity check passed · \(report.healthyItemCount.formatted()) items verified on both clouds."
        } else {
            statusMessage = "\(report.repairActions.count.formatted()) items ready to copy or repair."
        }
    }

    /// Transfers real encrypted CGFE parts from the healthy primary `StorageProvider` to the secondary `StorageProvider`,
    /// confirming every part via `StorageConfirmation.confirms(...)` before updating the ledger (AGENTS.md Rule 1).
    func repairMissingParts() async {
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to mirror and repair copies."
            return
        }
        guard let secondary = secondaryDestination else { return }
        guard let report = lastAuditReport, !report.repairActions.isEmpty else { return }
        guard !isRepairing else { return }

        guard let primaryProvider = AppEnvironment.shared.storage else {
            errorMessage = "Primary storage is not connected."
            return
        }
        guard let secondaryProvider = resolveSecondaryProvider(for: secondary.location) else {
            updateSecondaryState(.needsReconnect)
            errorMessage = "Reconnect Google Drive before repairing."
            return
        }

        isRepairing = true
        errorMessage = nil
        statusMessage = nil

        let actions = report.repairActions.filter { $0.targetDestinationKey == secondary.id }
        let total = actions.count
        mirrorProgress = (0, total)
        let primaryKey = currentPrimaryKey
        let store = AppEnvironment.shared.store
        let staging = AppEnvironment.shared.stagingDirectory

        let task = Task { @MainActor in
            defer {
                self.isRepairing = false
                self.mirrorProgress = nil
            }
            var completed = 0
            for action in actions {
                if Task.isCancelled { break }
                guard let item = await Task.detached(operation: { try? store.item(id: action.itemId) }).value else {
                    continue
                }
                let sourceParts = Self.primaryParts(of: item)
                guard !sourceParts.isEmpty else { continue }

                var itemConfirmed = self.confirmedPartsByItem[item.id] ?? []
                var itemFailed = false

                for idx in action.missingPartIndices {
                    guard idx < sourceParts.count else { continue }
                    let part = sourceParts[idx]
                    let tempURL = staging.appendingPathComponent("mc-\(UUID().uuidString).cgfe")
                    defer { try? FileManager.default.removeItem(at: tempURL) }

                    do {
                        // Download encrypted ciphertext bytes directly from the healthy primary copy.
                        try await primaryProvider.download(part.ref, to: tempURL) { _ in }
                        let (byteSize, sha256) = try await Task.detached {
                            try Self.fileSizeAndSHA256(at: tempURL)
                        }.value
                        guard byteSize == part.size else {
                            throw StorageError.integrityMismatch
                        }
                        let opaqueName = "\(item.id)_\(idx).cgfe"
                        let outgoing = OutgoingObject(
                            name: opaqueName,
                            file: tempURL,
                            size: byteSize,
                            meta: .caption("CG1M:\(item.id):\(idx)"),
                            sha256: sha256
                        )
                        let stored = try await secondaryProvider.put(outgoing) { _ in }
                        guard StorageConfirmation.confirms(stored, sent: outgoing, requireChecksum: secondaryProvider.limits.requiresChecksum) else {
                            throw StorageError.integrityMismatch
                        }
                        itemConfirmed.removeAll { $0.partIndex == idx }
                        itemConfirmed.append(ConfirmedSecondaryPart(
                            partIndex: idx,
                            ref: stored.ref,
                            size: stored.size,
                            sha256: stored.sha256 ?? sha256
                        ))
                    } catch StorageError.authExpired, StorageError.authRevoked {
                        self.updateSecondaryState(.needsReconnect)
                        self.errorMessage = "Google Drive access expired. Reconnect to continue mirroring."
                        return
                    } catch StorageError.quotaExceeded {
                        self.updateSecondaryState(.quotaFull)
                        self.errorMessage = "Google Drive is full. Free up space there, and mirroring continues."
                        return
                    } catch let err as StorageError where err.isRetryable {
                        if let wait = StorageRetry.delay(for: err, attempt: 1, jitter: 0.25) {
                            try? await Task.sleep(for: .seconds(min(wait, 10)))
                        }
                        itemFailed = true
                        break
                    } catch {
                        AppLog.shared.warn("MultiCopy: part mirror failed (\(error.localizedDescription))")
                        itemFailed = true
                        break
                    }
                }

                if !itemConfirmed.isEmpty {
                    self.confirmedPartsByItem[item.id] = itemConfirmed
                    Self.saveLedger(self.confirmedPartsByItem, for: primaryKey)
                }
                if !itemFailed {
                    completed += 1
                    self.mirrorProgress = (completed, total)
                }
            }

            await self.runIntegrityAudit()
            if completed > 0 {
                self.statusMessage = "Verified and copied \(completed.formatted()) \(completed == 1 ? "item" : "items") to Google Drive."
            }
        }
        repairTask = task
        await task.value
    }

    var lastCheckedDate: Date? {
        let ts = Prefs.defaults.double(forKey: Self.lastAuditPrefix + currentPrimaryKey)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    // MARK: - Helpers

    private func resolveSecondaryProvider(for location: LibraryLocation) -> (any StorageProvider)? {
        switch location {
        case .drive(let folderId, _):
            return AppEnvironment.shared.driveProvider(folderId: folderId)
        case .s3:
            return AppEnvironment.shared.s3Provider()
        case .telegram:
            return nil
        }
    }

    private func updateSecondaryState(_ state: CopyDestinationState) {
        guard var dest = secondaryDestination, dest.state != state else { return }
        dest.state = state
        secondaryDestination = dest
        persistDestination(dest, for: currentPrimaryKey)
    }

    private func persistDestination(_ dest: CopyDestination, for primaryKey: String) {
        if let encoded = try? JSONEncoder().encode(dest) {
            Prefs.defaults.set(encoded, forKey: Self.destPrefix + primaryKey)
        }
    }

    nonisolated private static func primaryParts(of item: MediaItem) -> [RemoteFile] {
        if item.cloudParts != nil {
            var out: [RemoteFile] = []
            for role in item.requiredCaptionRoles where role != "t" {
                out += item.parts(role)
            }
            return out
        }
        return [item.original, item.pairedVideo].compactMap { $0 }
    }

    nonisolated private static func fileSizeAndSHA256(at url: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            total += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, hex)
    }

    nonisolated private static func ledgerURL(for primaryKey: String) -> URL {
        let safe = primaryKey.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return AppPaths.support.appendingPathComponent("multicopy-ledger-\(safe).json")
    }

    nonisolated private static func loadLedger(for primaryKey: String) -> [String: [ConfirmedSecondaryPart]] {
        let url = ledgerURL(for: primaryKey)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [ConfirmedSecondaryPart]].self, from: data) else {
            return [:]
        }
        return decoded
    }

    nonisolated private static func saveLedger(_ ledger: [String: [ConfirmedSecondaryPart]], for primaryKey: String) {
        let url = ledgerURL(for: primaryKey)
        if let data = try? JSONEncoder().encode(ledger) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
