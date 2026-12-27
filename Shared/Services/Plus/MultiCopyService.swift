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

/// Manages Multi-Copy Backup (second independent cloud copy) and copy verification on iOS and macOS.
/// - Connects a secondary `StorageProvider` (Google Drive via `GoogleSignIn` + `DriveProvider.createLibrary`)
///   carrying the same `LibraryHeader` so one recovery key unlocks both clouds.
/// - Transfers encrypted CGFE parts directly between providers and confirms every part via
///   `StorageConfirmation.confirms(...)` before recording it (AGENTS.md Rule 1).
/// - Audits secondary health via `StorageProvider.describeAll(...)`, treating
///   `authExpired`/`authRevoked` as `.needsReconnect` rather than deletion.
@MainActor
final class MultiCopyService: ObservableObject {
    static let shared = MultiCopyService()

    @Published private(set) var secondaryDestination: CopyDestination?
    @Published private(set) var confirmedPartsByItem: [String: [ConfirmedSecondaryPart]] = [:]
    /// Items whose secondary parts match EVERY expected primary part index and byte size.
    @Published private(set) var verifiedSecondaryItemCount: Int = 0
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
    private var reloadGeneration: UInt64 = 0
    private var saveTask: Task<Void, Never>?

    private var currentPrimaryKey: String {
        AppEnvironment.shared.library.location?.key ?? "default"
    }

    private init() {
        reloadForCurrentLibrary()
    }

    var primaryDestination: CopyDestination? {
        guard let loc = AppEnvironment.shared.library.location else { return nil }
        let name: String
        switch loc {
        case .telegram: name = "Telegram Library"
        case .drive: name = "Google Drive"
        case .s3(let bucket, _): name = bucket.isEmpty ? "S3 Storage" : "S3 · \(bucket)"
        }
        return CopyDestination(location: loc, displayName: name, role: .primary, state: .active)
    }

    var allDestinations: [CopyDestination] {
        [primaryDestination, secondaryDestination].compactMap { $0 }
    }

    var hasActiveSecondCopy: Bool {
        guard let secondary = secondaryDestination else { return false }
        return MultiCopyPlan.effectiveState(for: secondary, isPlus: PlusStore.shared.isPlus) != .pausedByExpiration
    }

    var canAddSecondCopy: Bool {
        guard let primary = primaryDestination else { return false }
        return MultiCopyPlan.supportsAutomaticSecondCopy(from: primary.location.kind)
    }

    /// Loads confirmed secondary part sizes by index once for a Free Up Space pass (AGENTS.md Rule 1).
    /// Returns `nil` when no active second copy is configured (so Free Up Space is not gated).
    nonisolated static func activeSecondaryPartSizes(primaryKey: String, isPlus: Bool) -> [String: [Int: Int64]]? {
        guard isPlus else { return nil }
        guard let data = Prefs.defaults.data(forKey: destPrefix + primaryKey),
              let dest = try? JSONDecoder().decode(CopyDestination.self, from: data),
              MultiCopyPlan.effectiveState(for: dest, isPlus: isPlus) != .pausedByExpiration else {
            return nil
        }
        let map = loadLedger(for: primaryKey)
        var sizesByItem: [String: [Int: Int64]] = [:]
        sizesByItem.reserveCapacity(map.count)
        for (itemId, parts) in map where !parts.isEmpty {
            var byIndex: [Int: Int64] = [:]
            for part in parts {
                byIndex[part.partIndex] = part.size
            }
            sizesByItem[itemId] = byIndex
        }
        return sizesByItem
    }

    /// Free Up Space safety gate (AGENTS.md Rule 1): verifies every expected primary part index
    /// exists on the secondary destination with the exact same byte size.
    nonisolated static func isItemProtectedOnSecondary(
        _ item: MediaItem,
        secondarySizesByItem: [String: [Int: Int64]]
    ) -> Bool {
        let expected = MultiCopyPlan.mirrorParts(for: item).map(\.file.size)
        guard let confirmed = secondarySizesByItem[item.id] else { return false }
        return MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: confirmed, expectedSizes: expected)
    }

    func reloadForCurrentLibrary() {
        repairTask?.cancel()
        repairTask = nil
        reloadGeneration &+= 1
        let gen = reloadGeneration
        let key = currentPrimaryKey
        if let data = Prefs.defaults.data(forKey: Self.destPrefix + key),
           let decoded = try? JSONDecoder().decode(CopyDestination.self, from: data) {
            secondaryDestination = decoded
        } else {
            secondaryDestination = nil
        }
        confirmedPartsByItem = [:]
        verifiedSecondaryItemCount = 0
        lastAuditReport = nil
        mirrorProgress = nil
        statusMessage = nil
        errorMessage = nil

        let store = AppEnvironment.shared.store
        Task.detached(priority: .utility) {
            let loaded = Self.loadLedger(for: key)
            let count = Self.countVerifiedCompleteItems(ledger: loaded, store: store)
            await MainActor.run {
                guard self.reloadGeneration == gen else { return }
                self.confirmedPartsByItem = loaded
                self.verifiedSecondaryItemCount = count
            }
        }
    }

    /// Connects a secondary cloud destination (Google Drive for a Telegram primary library),
    /// copies the primary `LibraryHeader` so one recovery key unlocks both clouds, and optionally
    /// starts auditing and mirroring immediately.
    func connectGoogleDriveSecondCopy(startMirroring: Bool = true) async {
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
        guard MultiCopyPlan.supportsAutomaticSecondCopy(from: primary.kind) else {
            errorMessage = "Automatic second-copy mirroring currently supports Telegram libraries to Google Drive."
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

            if startMirroring {
                Task { @MainActor in
                    await self.runIntegrityAudit()
                    if let report = self.lastAuditReport, !report.repairActions.isEmpty {
                        await self.repairMissingParts()
                    }
                }
            }
        } catch GoogleOAuth.SignInError.cancelled {
            // Quietly cancel without showing an error banner.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't connect Google Drive. Try again."
            AppLog.shared.warn("MultiCopy: failed to connect Google Drive (\(error.localizedDescription))")
        }
    }

    /// Re-authenticates Google Drive when the secondary destination is in `.needsReconnect`.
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
            await runIntegrityAudit()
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
        saveTask?.cancel()
        saveTask = nil
        let key = currentPrimaryKey
        Prefs.defaults.removeObject(forKey: Self.destPrefix + key)
        Prefs.defaults.removeObject(forKey: Self.lastAuditPrefix + key)
        let url = Self.ledgerURL(for: key)
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }
        secondaryDestination = nil
        confirmedPartsByItem = [:]
        verifiedSecondaryItemCount = 0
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

    /// Runs a real verification pass against the secondary `StorageProvider` via `describeAll(...)`
    /// (or `title()` when no items have been mirrored yet). Never deletes or forgets items on
    /// auth/network errors: marks `.needsReconnect` instead.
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

        if let secondaryProvider {
            let allRefs = ledger.values.flatMap { $0.map(\.ref) }
            do {
                if allRefs.isEmpty {
                    // Verify the secondary folder is reachable and authorized before reporting ready items.
                    _ = try await secondaryProvider.title()
                } else {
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
                        scheduleSaveLedger(ledger, for: key)
                    }
                }
                updateSecondaryState(.active)
            } catch StorageError.authExpired, StorageError.authRevoked {
                updateSecondaryState(.needsReconnect)
                errorMessage = "Google Drive access expired. Reconnect to check your second copy."
                return
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't reach Google Drive right now. Try again."
                return
            }
        } else {
            updateSecondaryState(.needsReconnect)
            errorMessage = "Reconnect Google Drive to check your second copy."
            return
        }

        let finalLedger = ledger
        let store = AppEnvironment.shared.store
        let (report, verifiedCount): (IntegrityAuditReport, Int) = await Task.detached(priority: .utility) {
            let backedUp = (try? store.items(status: .backedUp)) ?? []
            var completeCount = 0
            let records = backedUp.map { item -> ItemCopyRecord in
                let mirrorPlans = MultiCopyPlan.mirrorParts(for: item)
                let expectedCount = max(mirrorPlans.count, 1)
                let primaryIndices = Set(0..<expectedCount)
                // Only count secondary parts whose byte size matches the current primary part (catches edits).
                let secondaryIndices = Set((finalLedger[item.id] ?? []).compactMap { confirmed -> Int? in
                    guard confirmed.partIndex >= 0, confirmed.partIndex < mirrorPlans.count else { return nil }
                    return confirmed.size == mirrorPlans[confirmed.partIndex].file.size ? confirmed.partIndex : nil
                })
                if !mirrorPlans.isEmpty && secondaryIndices.count == mirrorPlans.count {
                    completeCount += 1
                }
                var map: [String: Set<Int>] = [primary.id: primaryIndices]
                if !secondaryIndices.isEmpty {
                    map[secondary.id] = secondaryIndices
                }
                return ItemCopyRecord(itemId: item.id, expectedPartCount: expectedCount, confirmedParts: map)
            }
            let audit = MultiCopyPlan.audit(items: records, primaryKey: primary.id, secondaryKey: secondary.id)
            return (audit, completeCount)
        }.value

        verifiedSecondaryItemCount = verifiedCount
        lastAuditReport = report
        Prefs.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastAuditPrefix + primary.id)
        if report.isHealthy {
            statusMessage = "Both copies verified · \(report.healthyItemCount.formatted()) items confirmed."
        } else {
            let n = report.repairActions.count
            statusMessage = "\(n.formatted()) \(n == 1 ? "item" : "items") ready to copy."
        }
    }

    /// Automatically audits and mirrors newly backed-up items in the background right after a primary backup finishes.
    func triggerAutoMirrorIfNeeded() {
        guard hasActiveSecondCopy, !isAuditing, !isRepairing, !isConnecting else { return }
        guard secondaryDestination?.state == .active || secondaryDestination?.state == .syncing else { return }
        Task { @MainActor in
            await self.runIntegrityAudit()
            if let report = self.lastAuditReport, !report.repairActions.isEmpty {
                await self.repairMissingParts()
            }
        }
    }

    /// Runs an audit if needed and copies any missing encrypted parts to the secondary cloud.
    func startMirroringNow() async {
        if lastAuditReport == nil {
            await runIntegrityAudit()
        }
        await repairMissingParts()
    }

    /// Transfers encrypted CGFE parts from the healthy primary `StorageProvider` to the secondary `StorageProvider`,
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
            errorMessage = "Reconnect Google Drive before copying."
            return
        }

        let actions = report.repairActions.filter { $0.targetDestinationKey == secondary.id }
        guard !actions.isEmpty else { return }

        isRepairing = true
        errorMessage = nil
        statusMessage = nil

        let total = actions.count
        mirrorProgress = (0, total)
        let primaryKey = currentPrimaryKey
        let store = AppEnvironment.shared.store
        let staging = AppEnvironment.shared.stagingDirectory
        let captionKey = AppEnvironment.shared.library.keys?.captionKey

        let task = Task { @MainActor in
            defer {
                self.isRepairing = false
                self.mirrorProgress = nil
            }
            var completed = 0
            for action in actions {
                if Task.isCancelled { break }
                guard let item = await Task.detached(priority: .utility, operation: { try? store.item(id: action.itemId) }).value else {
                    continue
                }
                let mirrorPlans = MultiCopyPlan.mirrorParts(for: item, src: "ios")
                guard !mirrorPlans.isEmpty else { continue }

                var itemConfirmed = self.confirmedPartsByItem[item.id] ?? []
                var itemFailed = false

                for idx in action.missingPartIndices {
                    if Task.isCancelled { break }
                    guard idx < mirrorPlans.count else { continue }
                    let plan = mirrorPlans[idx]
                    let part = plan.file
                    let tempURL = staging.appendingPathComponent("mc-\(UUID().uuidString).cgfe")
                    defer { try? FileManager.default.removeItem(at: tempURL) }

                    do {
                        try await primaryProvider.download(part.ref, to: tempURL) { _ in }
                        let (byteSize, sha256) = try await Task.detached(priority: .utility) {
                            try Self.fileSizeAndSHA256(at: tempURL)
                        }.value
                        guard byteSize == part.size else {
                            throw StorageError.integrityMismatch
                        }
                        // Standard Format-1 caption + opaque name so Drive Copy 2 restores natively via LibraryIndexer.
                        let encodedCaption = try CaptionCodec.encode(plan.meta, captionKey: captionKey)
                        let opaqueName = KeptPart.opaqueName()
                        let outgoing = OutgoingObject(
                            name: opaqueName,
                            file: tempURL,
                            size: byteSize,
                            meta: .caption(encodedCaption),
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
                        if self.secondaryDestination?.state != .active {
                            self.updateSecondaryState(.active)
                        }
                    } catch StorageError.authExpired, StorageError.authRevoked {
                        self.updateSecondaryState(.needsReconnect)
                        self.errorMessage = "Google Drive access expired. Reconnect to continue mirroring."
                        return
                    } catch StorageError.quotaExceeded {
                        self.updateSecondaryState(.quotaFull)
                        self.errorMessage = "Google Drive is full. Free up space there to continue mirroring."
                        return
                    } catch let err as StorageError where err.isRetryable {
                        if case .rateLimited = err {
                            self.updateSecondaryState(.rateLimited)
                        }
                        if let wait = StorageRetry.delay(for: err, attempt: 1, jitter: 0.25) {
                            try? await Task.sleep(for: .seconds(min(wait, 10)))
                        }
                        itemFailed = true
                        break
                    } catch {
                        if error is CancellationError { return }
                        AppLog.shared.warn("MultiCopy: part mirror failed (\(error.localizedDescription))")
                        itemFailed = true
                        break
                    }
                }

                if !itemConfirmed.isEmpty {
                    self.confirmedPartsByItem[item.id] = itemConfirmed
                    self.scheduleSaveLedger(self.confirmedPartsByItem, for: primaryKey)
                }
                if !itemFailed && !Task.isCancelled {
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

    /// Serializes ledger JSON writes off the main actor (AGENTS.md Rule 5).
    private func scheduleSaveLedger(_ ledger: [String: [ConfirmedSecondaryPart]], for primaryKey: String) {
        let snapshot = ledger
        let previous = saveTask
        saveTask = Task.detached(priority: .utility) {
            _ = await previous?.value
            Self.saveLedger(snapshot, for: primaryKey)
        }
    }

    nonisolated private static func countVerifiedCompleteItems(
        ledger: [String: [ConfirmedSecondaryPart]],
        store: LibraryStore
    ) -> Int {
        guard !ledger.isEmpty, let backedUp = try? store.items(status: .backedUp) else { return 0 }
        var complete = 0
        for item in backedUp {
            guard let confirmed = ledger[item.id], !confirmed.isEmpty else { continue }
            let expected = MultiCopyPlan.mirrorParts(for: item).map(\.file.size)
            var byIndex: [Int: Int64] = [:]
            for part in confirmed { byIndex[part.partIndex] = part.size }
            if MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: byIndex, expectedSizes: expected) {
                complete += 1
            }
        }
        return complete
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
