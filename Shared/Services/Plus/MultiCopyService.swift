import CryptoKit
import Foundation
import LelvoCore
import os

/// Persisted confirmation record for one mirrored part on the secondary provider.
struct ConfirmedSecondaryPart: Codable, Equatable, Sendable {
    var partIndex: Int
    var ref: ObjectRef
    var size: Int64
    var sha256: String?
    /// `CaptionMeta.Role.rawValue` (e.g. `"o"`, `"sp"`) recorded when mirrored, so optional fast video copies
    /// (`"sp"`) can be safely identified and removed on the secondary cloud without ever touching originals.
    var role: String?
}

/// Manages Multi-Copy Backup (second independent cloud copy) and copy verification on iOS and macOS.
/// - Connects a secondary `StorageProvider` (Google Drive for Telegram primaries, or a private Telegram channel for
///   Google Drive primaries) carrying the same `LibraryHeader` so one recovery key unlocks both clouds.
/// - Enforces D-010: only end-to-end encrypted items with encrypted `CG1E:` captions are ever uploaded to Drive/S3.
/// - Respects per-provider `Prefs.streamingCopies(for:)` so optional fast video copies (`sp`) are only mirrored when
///   enabled for the secondary provider.
/// - Transfers encrypted CGFE parts directly between providers and confirms every part via
///   `StorageConfirmation.confirms(...)` before recording it (AGENTS.md Rule 1).
/// - Audits secondary health via `StorageProvider.describeAll(...)`, treating `authExpired`/`authRevoked`
///   as `.needsReconnect` rather than deletion.
@MainActor
final class MultiCopyService: ObservableObject {
    static let shared = MultiCopyService()

    @Published private(set) var secondaryDestination: CopyDestination?
    @Published private(set) var confirmedPartsByItem: [String: [ConfirmedSecondaryPart]] = [:]
    /// Items whose secondary parts match EVERY expected primary part index and byte size.
    @Published private(set) var verifiedSecondaryItemCount: Int = 0
    /// Total eligible backed-up primary items across the library (single source of truth so Backup hero card,
    /// Photos tab pill, Dynamic Island, and Second Copy detail screen always display identical `X of Y` numbers).
    @Published private(set) var totalEligibleItemCount: Int = 0
    @Published private(set) var lastAuditReport: IntegrityAuditReport?
    @Published private(set) var isConnecting = false
    @Published private(set) var isAuditing = false
    @Published private(set) var isRepairing = false {
        didSet {
            let value = isRepairing
            Self.repairingFlag.withLock { $0 = value }
        }
    }
    @Published private(set) var mirrorProgress: (done: Int, total: Int)?
    @Published private(set) var currentItemName: String?
    /// Per copy lane: active file and live byte progress (2 parallel lanes for Telegram, 3 for Drive),
    /// matching `BackupActivity.lanes` so Step 2 renders the exact same live progress UI as Step 1.
    @Published private(set) var lanes: [String: BackupActivity.LaneProgress] = [:] {
        didSet { updateTimeLeft() }
    }
    /// Per copy lane: estimated seconds remaining for the current file at recent upload speed.
    @Published private(set) var secondsLeft: [String: Int] = [:]
    /// Estimated seconds remaining for the whole active copy run (nil while warming up or idle).
    @Published private(set) var overallSecondsLeft: Int?
    /// Temporary notice while waiting on Telegram FLOOD_WAIT or rate limit; cleared when it ends.
    @Published private(set) var notice: String?
    @Published private(set) var failedInRun: Int = 0
    @Published private(set) var videosWaitingForWiFi: Int = 0
    @Published private(set) var isPausedByUser: Bool = false
    @Published private(set) var isStartingCopy: Bool = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private nonisolated static let destPrefix = "multiCopy.secondary."
    private nonisolated static let lastAuditPrefix = "multiCopy.lastAuditAt."
    private nonisolated static let pausedPrefix = "multiCopy.paused."
    private nonisolated static let repairingFlag = OSAllocatedUnfairLock(initialState: false)
    private nonisolated static let pipelineEnabledFlag = OSAllocatedUnfairLock(initialState: false)
    private nonisolated static let secondaryIncludesSPFlag = OSAllocatedUnfairLock(initialState: false)
    nonisolated static var isMirroringSnapshot: Bool { repairingFlag.withLock { $0 } }
    /// True ONLY when an active, unpaused second copy is attached (always `false` for 1-cloud users).
    /// Checked lock-free by `CloudUploader` and `BackupEngine` so single-cloud backups do zero extra work.
    nonisolated static var isSecondCopyPipelineEnabledSnapshot: Bool { pipelineEnabledFlag.withLock { $0 } }

    /// Whether `CloudUploader` should keep an encrypted `.cgfe` part in `LocalMirrorHandoff` for Copy 2.
    /// Skips optional `"sp"` fast video copies when the secondary cloud has Fast video copies turned off,
    /// keeping 100% of the 500 MB handoff buffer available for originals and edits Copy 2 actually needs.
    nonisolated static func shouldStageRoleForHandoff(_ role: String) -> Bool {
        guard isSecondCopyPipelineEnabledSnapshot else { return false }
        if role == CaptionMeta.Role.smoothPreview.rawValue {
            return secondaryIncludesSPFlag.withLock { $0 }
        }
        return true
    }

    private var cancelCurrentMirror: (() -> Void)?
    private var activeWorkQueue: MirrorWorkQueue?
    private var activeMirrorTask: Task<(copied: Int, remaining: Int, failed: Int, error: String?), Never>?
    private var reloadGeneration: UInt64 = 0
    private var saveTask: Task<Void, Never>?
    private var pendingLedgerSave: Task<Void, Never>?
    private var rates: [String: (name: String, rate: TransferRate)] = [:]
    private var estimator: BackupTimeEstimator?
    private var lastLanePublish: [String: CFAbsoluteTime] = [:]
    private var landedSeq: Int = 0

    private func refreshPipelineSnapshot() {
        let enabled = hasActiveSecondCopy && !isPausedByUser
            && (secondaryDestination?.state == .active || secondaryDestination?.state == .syncing)
        let includeSP = secondaryDestination.map { Prefs.streamingCopies(for: $0.location.kind) } ?? false
        Self.pipelineEnabledFlag.withLock { $0 = enabled }
        Self.secondaryIncludesSPFlag.withLock { $0 = includeSP }
    }

    /// Total items handled in the active copy run.
    var runDone: Int { mirrorProgress?.done ?? 0 }
    /// Total items scheduled in the active copy run.
    var runTotal: Int { mirrorProgress?.total ?? 0 }
    /// Remaining items in the active copy run.
    var runRemaining: Int { max(0, runTotal - runDone) }
    /// Unified library-wide copied count shown identically across Backup hero, Photos pill, Dynamic Island, and Second Copy view.
    var displayDone: Int { min(verifiedSecondaryItemCount, displayTotal) }
    /// Unified library-wide total count shown identically across all copy surfaces.
    var displayTotal: Int { max(totalEligibleItemCount, verifiedSecondaryItemCount, runTotal) }

    /// Coarse human-readable ETA for the whole copy run (matches `BackupActivity.overallTimeLeft`).
    var overallTimeLeft: String? {
        guard isRepairing, runTotal > 0, notice == nil, let seconds = overallSecondsLeft,
              seconds <= BackupTimeEstimator.maxDisplaySeconds else { return nil }
        return BackupTimeEstimator.format(seconds)
    }

    /// Compact ETA for tight rows and Dynamic Island (matches `BackupActivity.shortOverallTimeLeft`).
    var shortOverallTimeLeft: String? {
        guard isRepairing, runTotal > 0, notice == nil, let seconds = overallSecondsLeft,
              seconds <= BackupTimeEstimator.maxDisplaySeconds else { return nil }
        return BackupTimeEstimator.formatShort(seconds)
    }

    var isLongRun: Bool {
        isRepairing && runTotal > 0 && notice == nil && (overallSecondsLeft ?? 0) > BackupTimeEstimator.maxDisplaySeconds
    }

    var longRunLabel: String {
        #if os(macOS)
        return "Keep Lelvo open"
        #else
        return Prefs.autoBackup ? "Continues while charging" : "Keep Lelvo open"
        #endif
    }

    var isEstimatingTime: Bool {
        isRepairing && runTotal > 0 && runRemaining > 0 && notice == nil && overallSecondsLeft == nil
    }

    /// True when Step 2 is active, eligible, and not paused by the user (safe to auto-continue after Step 1).
    var shouldAutoMirrorNow: Bool {
        hasActiveSecondCopy && !isPausedByUser && !isAuditing && !isRepairing && !isConnecting
            && AppEnvironment.shared.library.isEncrypted && AppEnvironment.shared.library.isUnlocked
            && (secondaryDestination?.state == .active || secondaryDestination?.state == .syncing)
    }

    private func updateTimeLeft() {
        let now = Date()
        var left: [String: Int] = [:]
        for (key, lane) in lanes where lane.total > 0 {
            var entry = rates[key].flatMap { $0.name == lane.name ? $0 : nil } ?? (name: lane.name, rate: TransferRate())
            entry.rate.record(lane.sent, at: now)
            rates[key] = entry
            left[key] = entry.rate.secondsLeft(total: lane.total)
        }
        rates = rates.filter { lanes[$0.key]?.total ?? 0 > 0 }
        if left != secondsLeft { secondsLeft = left }
        refreshOverallTimeLeft(at: now)
    }

    private func refreshOverallTimeLeft(at now: Date = Date()) {
        guard isRepairing, runRemaining > 0 else {
            if overallSecondsLeft != nil { overallSecondsLeft = nil }
            return
        }
        let inFlight = secondsLeft.values.max() ?? 0
        let next = estimator?.estimatedSecondsLeft(at: now, inFlightSecondsLeft: inFlight)
        if next != overallSecondsLeft { overallSecondsLeft = next }
    }

    private func resetRunProgress() {
        lanes = [:]
        secondsLeft = [:]
        rates = [:]
        estimator = nil
        overallSecondsLeft = nil
        lastLanePublish = [:]
        notice = nil
        failedInRun = 0
        videosWaitingForWiFi = 0
        mirrorProgress = nil
        currentItemName = nil
    }

    private func setPausedByUser(_ paused: Bool) {
        isPausedByUser = paused
        Prefs.defaults.set(paused, forKey: Self.pausedPrefix + currentPrimaryKey)
        refreshPipelineSnapshot()
    }

    /// Clears user pause when the user taps "Back up now" or "Resume backup" so parallel Copy 2 resumes alongside Drive/primary.
    func resumeForPrimaryBackup() {
        guard hasActiveSecondCopy, isPausedByUser else { return }
        setPausedByUser(false)
    }

    /// Called by `ContinuedBackup.startSecondCopy` immediately on tap so the UI switches to "Starting copy…"
    /// before iOS finishes handing off `BGContinuedProcessingTask`.
    func markStartingCopy(_ starting: Bool) {
        isStartingCopy = starting
    }

    /// Network / power blocker for second-copy mirroring (mirrors `BackupEngine.blocker()`).
    private func copyBlocker(for secondaryName: String) -> (message: String?, photosOnly: Bool) {
        let net = NetworkStatus.shared
        if !net.isOnline {
            return ("No internet connection. Connect to copy to \(secondaryName).", false)
        }
        let allowance = NetworkRule.allowance(
            wifiOnly: Prefs.wifiOnly,
            photosOnMobile: Prefs.photosOnMobile,
            expensive: net.isExpensive,
            lowDataMode: net.isLowDataMode
        )
        if allowance == .nothing {
            return ("Waiting for Wi-Fi to copy to \(secondaryName).", false)
        }
        if Prefs.chargingOnly && !Device.isCharging {
            return ("Connect power to copy to \(secondaryName).", false)
        }
        return (nil, allowance == .photosOnly)
    }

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
        case .dropbox: name = "Dropbox"
        case .onedrive: name = "OneDrive"
        case .s3(let bucket, _): name = bucket.isEmpty ? "S3 Storage" : "S3 · \(bucket)"
        case .webdav(let endpoint, _): name = URL(string: endpoint)?.host ?? "WebDAV Server"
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

    /// The provider kind offered when adding a second copy for the current primary library.
    var targetSecondCopyKind: StorageKind? {
        guard let primary = primaryDestination else { return nil }
        return MultiCopyPlan.defaultSecondaryKind(for: primary.location.kind)
    }

    /// Human-readable name for the connected secondary destination (or target provider before connecting).
    var secondaryProviderName: String {
        if let dest = secondaryDestination { return dest.displayName }
        switch targetSecondCopyKind {
        case .drive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .onedrive: return "OneDrive"
        case .s3: return "S3 Storage"
        case .webdav: return "WebDAV Server"
        case .telegram: return "Telegram"
        default: return "Second cloud"
        }
    }

    /// Count and byte total of optional fast video copies (`sp`) currently stored on the secondary cloud.
    var secondaryFastVideoUsage: (count: Int, bytes: Int64) {
        var count = 0
        var bytes: Int64 = 0
        for parts in confirmedPartsByItem.values {
            for part in parts where part.role == CaptionMeta.Role.smoothPreview.rawValue {
                count += 1
                bytes += part.size
            }
        }
        return (count, bytes)
    }

    /// Snapshot loaded once for a Free Up Space listing pass (AGENTS.md Rule 1).
    struct SecondaryVerificationSnapshot: Sendable {
        let sizesByItem: [String: [Int: Int64]]
        let includeSmoothPreview: Bool
    }

    /// Loads confirmed secondary part sizes by index once for a Free Up Space listing pass (AGENTS.md Rule 1).
    /// Returns `nil` when no active second copy is configured (so Free Up Space is not gated).
    nonisolated static func activeSecondarySnapshot(primaryKey: String, isPlus: Bool) -> SecondaryVerificationSnapshot? {
        guard let dest = activeSecondaryDestination(primaryKey: primaryKey, isPlus: isPlus) else { return nil }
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
        return SecondaryVerificationSnapshot(
            sizesByItem: sizesByItem,
            includeSmoothPreview: Prefs.streamingCopies(for: dest.location.kind)
        )
    }

    /// Free Up Space safety gate for candidate listing: verifies every expected primary part index
    /// exists in the confirmed secondary ledger with the exact same byte size.
    nonisolated static func isItemProtectedOnSecondary(
        _ item: MediaItem,
        snapshot: SecondaryVerificationSnapshot
    ) -> Bool {
        let expected = MultiCopyPlan.mirrorParts(for: item, includeSmoothPreview: snapshot.includeSmoothPreview).map(\.file.size)
        guard let confirmed = snapshot.sizesByItem[item.id] else { return false }
        return MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: confirmed, expectedSizes: expected)
    }

    /// Live Free Up Space pre-deletion check (AGENTS.md Rule 1): when an active second copy is configured,
    /// confirms EVERY candidate item's secondary parts directly against the secondary cloud right now
    /// (a stale local ledger alone is never enough to delete a photo from the device).
    /// Returns `nil` when no active second copy is configured; throws `TrashError.needsConnection` if
    /// the secondary cloud cannot be reached so callers fail closed and keep local copies.
    nonisolated static func verifySecondaryItemsLive(
        _ items: [MediaItem],
        primaryKey: String,
        isPlus: Bool,
        env: AppEnvironment
    ) async throws -> Set<String>? {
        guard let dest = activeSecondaryDestination(primaryKey: primaryKey, isPlus: isPlus) else {
            return nil
        }
        guard let provider = resolveProvider(for: dest.location, env: env) else {
            throw TrashError.needsConnection
        }
        let includeSmoothPreview = Prefs.streamingCopies(for: dest.location.kind)
        let ledger = loadLedger(for: primaryKey)
        var candidatePartsByItem: [String: (expectedSizes: [Int64], parts: [ConfirmedSecondaryPart])] = [:]
        var refsToCheck: [ObjectRef] = []

        for item in items {
            let expectedPlans = MultiCopyPlan.mirrorParts(for: item, includeSmoothPreview: includeSmoothPreview)
            let expectedSizes = expectedPlans.map(\.file.size)
            guard !expectedSizes.isEmpty, let confirmed = ledger[item.id], !confirmed.isEmpty else { continue }
            var byIndex: [Int: Int64] = [:]
            for part in confirmed { byIndex[part.partIndex] = part.size }
            guard MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: byIndex, expectedSizes: expectedSizes) else {
                continue
            }
            let requiredParts = confirmed.filter { $0.partIndex >= 0 && $0.partIndex < expectedPlans.count }
            candidatePartsByItem[item.id] = (expectedSizes, requiredParts)
            refsToCheck.append(contentsOf: requiredParts.map(\.ref))
        }

        guard !refsToCheck.isEmpty else { return [] }

        let remoteInfo: [ObjectRef: ObjectInfo]
        do {
            remoteInfo = try await provider.describeAll(refsToCheck)
        } catch {
            AppLog.shared.warn("Free up space: couldn't verify second copy just now (\(error.localizedDescription))")
            throw TrashError.needsConnection
        }

        var verifiedIds = Set<String>()
        for (itemId, entry) in candidatePartsByItem {
            var liveByIndex: [Int: Int64] = [:]
            for part in entry.parts {
                if let info = remoteInfo[part.ref], info.size == part.size {
                    liveByIndex[part.partIndex] = info.size
                }
            }
            if MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: liveByIndex, expectedSizes: entry.expectedSizes) {
                verifiedIds.insert(itemId)
            }
        }
        return verifiedIds
    }

    func reloadForCurrentLibrary() {
        cancelCurrentMirror?()
        cancelCurrentMirror = nil
        isRepairing = false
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
        totalEligibleItemCount = 0
        lastAuditReport = nil
        isPausedByUser = Prefs.defaults.bool(forKey: Self.pausedPrefix + key)
        isStartingCopy = false
        resetRunProgress()
        statusMessage = nil
        errorMessage = nil
        refreshPipelineSnapshot()
        let staging = AppEnvironment.shared.stagingDirectory
        Task.detached(priority: .utility) { LocalMirrorHandoff.clearAll(in: staging) }

        let store = AppEnvironment.shared.store
        let libEncrypted = AppEnvironment.shared.library.isEncrypted
        let destKind = secondaryDestination?.location.kind ?? .drive
        let includeSmoothPreview = Prefs.streamingCopies(for: destKind)
        Task.detached(priority: .utility) {
            let loaded = Self.loadLedger(for: key)
            let stats = Self.countVerifiedCompleteItems(
                ledger: loaded,
                store: store,
                libraryEncrypted: libEncrypted,
                destinationKind: destKind,
                includeSmoothPreview: includeSmoothPreview
            )
            await MainActor.run {
                guard self.reloadGeneration == gen else { return }
                self.confirmedPartsByItem = loaded
                self.verifiedSecondaryItemCount = stats.complete
                self.totalEligibleItemCount = stats.eligible
            }
        }
    }

    /// Stops any in-flight mirroring and wipes all local multi-copy ledger files and in-memory state.
    /// Called during sign-out / reset (`AppEnvironment.resetEverything`) so nothing leaks across accounts.
    func resetAllLocalData() {
        cancelCurrentMirror?()
        cancelCurrentMirror = nil
        pendingLedgerSave?.cancel()
        pendingLedgerSave = nil
        saveTask?.cancel()
        saveTask = nil
        isRepairing = false
        isAuditing = false
        isConnecting = false
        reloadGeneration &+= 1
        secondaryDestination = nil
        confirmedPartsByItem = [:]
        verifiedSecondaryItemCount = 0
        totalEligibleItemCount = 0
        lastAuditReport = nil
        isPausedByUser = false
        isStartingCopy = false
        resetRunProgress()
        statusMessage = nil
        errorMessage = nil
        refreshPipelineSnapshot()
        let staging = AppEnvironment.shared.stagingDirectory
        Task.detached(priority: .utility) { LocalMirrorHandoff.clearAll(in: staging) }
        #if os(iOS)
        IdleTimerHold.set("multicopy", false)
        #endif

        Task.detached(priority: .utility) {
            Self.deleteAllLocalLedgers()
        }
    }

    /// Connects a secondary cloud destination (Google Drive for an encrypted Telegram primary library),
    /// copies the primary `LibraryHeader` so one recovery key unlocks both clouds, and optionally
    /// starts auditing and mirroring immediately.
    func connectGoogleDriveSecondCopy(startMirroring: Bool = true) async {
        errorMessage = nil
        statusMessage = nil
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to add a second copy."
            return
        }
        guard let library = AppEnvironment.shared.library, let primary = library.location else {
            errorMessage = "Set up a primary library before adding a second copy."
            return
        }
        guard primary.kind != .drive else {
            errorMessage = "Google Drive is already your primary library."
            return
        }
        // D-010: Google Drive libraries are always end-to-end encrypted; never mirror an unencrypted Telegram library.
        guard library.isEncrypted else {
            errorMessage = "Google Drive copies are always end-to-end encrypted. Switch to an encrypted library to add a second copy."
            return
        }
        guard library.isUnlocked, library.keys != nil, let header = library.header else {
            errorMessage = "Unlock your library before adding a second copy."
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
            // Smart resume: reuse an existing Drive Copy 2 folder carrying the exact same LibraryHeader
            // (same recovery key) instead of creating duplicate "(Copy 2)" folders on reconnect or another device.
            let location: LibraryLocation
            let resumed: Bool
            if let existing = try? await findMatchingDriveLibrary(client: client, header: header) {
                location = existing
                resumed = true
            } else {
                let made = try await DriveProvider.createLibrary(client, title: "\(LibraryNames.plain(primaryTitle)) (Copy 2)", staging: staging)
                guard let provider = AppEnvironment.shared.driveProvider(folderId: made.folderId) else {
                    throw StorageError.authExpired
                }
                let lines = header.messageText.split(whereSeparator: { $0.isNewline }).map(String.init)
                try await provider.writeHeader(lines, staging: staging)
                location = LibraryLocation.drive(folderId: made.folderId, libraryId: made.libraryId)
                resumed = false
            }
            guard MultiCopyPlan.isEligibleSecondCopy(primary: primary, candidate: location) else {
                errorMessage = "Choose a different cloud provider for your second copy."
                return
            }
            let dest = CopyDestination(location: location, displayName: "Google Drive", role: .secondary, state: .active)
            persistDestination(dest, for: primary.key)
            secondaryDestination = dest
            refreshPipelineSnapshot()
            if resumed, let provider = Self.resolveProvider(for: location, env: AppEnvironment.shared),
               let captionKey = library.keys?.captionKey {
                await adoptExistingSecondaryParts(from: provider, captionKey: captionKey, primaryKey: primary.key, destKind: .drive)
                statusMessage = "Resumed existing Google Drive second copy."
            } else {
                statusMessage = "Google Drive connected as your second copy."
            }
            AppLog.shared.log("MultiCopy: \(resumed ? "resumed" : "created and attached") Google Drive second copy")

            if startMirroring {
                setPausedByUser(false)
                ContinuedBackup.startSecondCopy(userStarted: true)
            }
        } catch GoogleOAuth.SignInError.cancelled {
            // Quietly cancel without showing an error banner.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't connect Google Drive. Try again."
            AppLog.shared.warn("MultiCopy: failed to connect Google Drive (\(error.localizedDescription))")
        }
    }

    /// Connects a secondary Telegram channel for a Google Drive primary library, copies the primary
    /// `LibraryHeader` so one recovery key unlocks both clouds, and optionally starts auditing and mirroring.
    func connectTelegramSecondCopy(startMirroring: Bool = true) async {
        errorMessage = nil
        statusMessage = nil
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to add a second copy."
            return
        }
        guard let library = AppEnvironment.shared.library, let primary = library.location else {
            errorMessage = "Set up a primary library before adding a second copy."
            return
        }
        guard primary.kind != .telegram else {
            errorMessage = "Telegram is already your primary library."
            return
        }
        guard library.isEncrypted, library.isUnlocked, library.keys != nil, let header = library.header else {
            errorMessage = "Unlock your encrypted library before adding a second copy."
            return
        }
        guard TDCredentials.load() != nil else {
            errorMessage = "Telegram API credentials are not configured in this build."
            return
        }
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }

        do {
            let td = AppEnvironment.shared.td
            if !td.isReady {
                td.start()
                try await td.waitUntilReady(timeout: 15)
            }
            let primaryTitle = (try? await AppEnvironment.shared.storage?.title()) ?? LibraryService.titleDefault
            // Smart resume: reuse an existing Telegram Copy 2 channel carrying the exact same LibraryHeader
            // (same recovery key) instead of creating duplicate "(Copy 2)" channels on reconnect or another device.
            let chatId: Int64
            let resumed: Bool
            if let existingChatId = try? await findMatchingTelegramChannel(library: library, header: header) {
                chatId = existingChatId
                resumed = true
            } else {
                chatId = try await library.createSecondaryTelegramChannel(
                    title: "\(LibraryNames.plain(primaryTitle)) (Copy 2)",
                    header: header
                )
                resumed = false
            }
            let location = LibraryLocation.telegram(chatId: chatId)
            guard MultiCopyPlan.isEligibleSecondCopy(primary: primary, candidate: location) else {
                errorMessage = "Choose a different cloud provider for your second copy."
                return
            }
            let dest = CopyDestination(location: location, displayName: "Telegram", role: .secondary, state: .active)
            persistDestination(dest, for: primary.key)
            secondaryDestination = dest
            refreshPipelineSnapshot()
            if resumed, let provider = Self.resolveProvider(for: location, env: AppEnvironment.shared),
               let captionKey = library.keys?.captionKey {
                await adoptExistingSecondaryParts(from: provider, captionKey: captionKey, primaryKey: primary.key, destKind: .telegram)
                statusMessage = "Resumed existing Telegram second copy."
            } else {
                statusMessage = "Telegram connected as your second copy."
            }
            AppLog.shared.log("MultiCopy: \(resumed ? "resumed" : "created and attached") Telegram second copy")

            if startMirroring {
                setPausedByUser(false)
                ContinuedBackup.startSecondCopy(userStarted: true)
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't connect Telegram. Sign in to Telegram and try again."
            AppLog.shared.warn("MultiCopy: failed to connect Telegram (\(error.localizedDescription))")
        }
    }

    /// Connects Dropbox, OneDrive, S3, or WebDAV as the secondary cloud copy, reusing any existing Copy 2 library
    /// carrying the exact same `LibraryHeader` (same recovery key) or writing the header to initialize Copy 2.
    func connectCloudSecondCopy(kind: StorageKind, startMirroring: Bool = true) async {
        guard kind == .dropbox || kind == .onedrive || kind == .s3 || kind == .webdav else {
            if kind == .drive { await connectGoogleDriveSecondCopy(startMirroring: startMirroring) }
            else if kind == .telegram { await connectTelegramSecondCopy(startMirroring: startMirroring) }
            return
        }
        errorMessage = nil
        statusMessage = nil
        let providerName = StorageWords(kind: kind).name
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to add a second copy."
            return
        }
        guard let library = AppEnvironment.shared.library, let primary = library.location else {
            errorMessage = "Set up a primary library before adding a second copy."
            return
        }
        guard primary.kind != kind else {
            errorMessage = "\(providerName) is already your primary library."
            return
        }
        guard library.isEncrypted, library.isUnlocked, library.keys != nil, let header = library.header else {
            errorMessage = "Unlock your encrypted library before adding a second copy."
            return
        }
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }

        do {
            let primaryTitle = (try? await AppEnvironment.shared.storage?.title()) ?? LibraryService.titleDefault
            let copyTitle = "\(LibraryNames.plain(primaryTitle)) (Copy 2)"
            let lines = header.messageText.split(whereSeparator: { $0.isNewline }).map(String.init)
            let location: LibraryLocation
            let resumed: Bool

            if kind == .s3 {
                guard let (cfg, _) = S3ConnectionService.loadSavedConfigAndCredentials(),
                      let provider = AppEnvironment.shared.s3Provider() else {
                    errorMessage = "Set up S3 storage first before attaching it as a second copy."
                    return
                }
                if let existing = try? await provider.readHeader(), existing.lines.first == header.line {
                    resumed = true
                } else {
                    try await provider.writeHeader(lines)
                    resumed = false
                }
                location = .s3(bucket: cfg.bucket, prefix: cfg.prefix)
            } else if kind == .webdav {
                guard let (cfg, _) = WebDAVConnectionService.loadSavedConfigAndCredentials(),
                      let provider = AppEnvironment.shared.webdavProvider() else {
                    errorMessage = "Set up your WebDAV server first before attaching it as a second copy."
                    return
                }
                if let existing = try? await provider.readHeader(), existing.lines.first == header.line {
                    resumed = true
                } else {
                    try await provider.writeHeader(lines)
                    resumed = false
                }
                location = cfg.location
            } else if kind == .dropbox {
                guard DropboxSignIn.oauth != nil else {
                    errorMessage = "Dropbox sign-in is not configured in this build."
                    return
                }
                if !DropboxSignIn.isSignedIn {
                    _ = try await DropboxSignIn.shared.signIn()
                }
                guard let client = AppEnvironment.shared.dropboxClient() else { throw StorageError.authExpired }
                if let existing = try? await findMatchingCloudLibrary(kind: .dropbox, header: header) {
                    location = existing
                    resumed = true
                } else {
                    let made = try await DropboxProvider.createLibrary(client, title: copyTitle)
                    guard let provider = AppEnvironment.shared.dropboxProvider(folderId: made.folderId) else { throw StorageError.authExpired }
                    try await provider.writeHeader(lines)
                    location = made.location
                    resumed = false
                }
            } else {
                guard OneDriveSignIn.oauth != nil else {
                    errorMessage = "OneDrive sign-in is not configured in this build."
                    return
                }
                if !OneDriveSignIn.isSignedIn {
                    _ = try await OneDriveSignIn.shared.signIn()
                }
                guard let client = AppEnvironment.shared.onedriveClient() else { throw StorageError.authExpired }
                if let existing = try? await findMatchingCloudLibrary(kind: .onedrive, header: header) {
                    location = existing
                    resumed = true
                } else {
                    let made = try await OneDriveProvider.createLibrary(client, title: copyTitle)
                    guard let provider = AppEnvironment.shared.onedriveProvider(folderId: made.folderId) else { throw StorageError.authExpired }
                    try await provider.writeHeader(lines)
                    location = made.location
                    resumed = false
                }
            }

            guard MultiCopyPlan.isEligibleSecondCopy(primary: primary, candidate: location) else {
                errorMessage = "Choose a different cloud provider for your second copy."
                return
            }
            let dest = CopyDestination(location: location, displayName: providerName, role: .secondary, state: .active)
            persistDestination(dest, for: primary.key)
            secondaryDestination = dest
            refreshPipelineSnapshot()
            if resumed, let provider = Self.resolveProvider(for: location, env: AppEnvironment.shared),
               let captionKey = library.keys?.captionKey {
                await adoptExistingSecondaryParts(from: provider, captionKey: captionKey, primaryKey: primary.key, destKind: kind)
                statusMessage = "Resumed existing \(providerName) second copy."
            } else {
                statusMessage = "\(providerName) connected as your second copy."
            }
            AppLog.shared.log("MultiCopy: \(resumed ? "resumed" : "created and attached") \(providerName) second copy")

            if startMirroring {
                setPausedByUser(false)
                ContinuedBackup.startSecondCopy(userStarted: true)
            }
        } catch DropboxOAuth.SignInError.cancelled {
        } catch OneDriveOAuth.SignInError.cancelled {
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't connect \(providerName). Try again."
            AppLog.shared.warn("MultiCopy: failed to connect \(providerName) (\(error.localizedDescription))")
        }
    }

    /// Re-authenticates the secondary provider when it is in `.needsReconnect`.
    func reconnectSecondary() async {
        guard let secondary = secondaryDestination else { return }
        errorMessage = nil
        statusMessage = nil
        switch secondary.location.kind {
        case .drive:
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
        case .telegram:
            let td = AppEnvironment.shared.td
            if !td.isReady {
                if td.auth == .closed || td.auth == .needsCredentials {
                    td.start()
                }
                do {
                    try await td.waitUntilReady(timeout: 15)
                } catch {
                    errorMessage = "Sign in to Telegram to reconnect your second copy."
                    return
                }
            }
            if var dest = secondaryDestination {
                dest.state = .active
                persistDestination(dest, for: currentPrimaryKey)
                secondaryDestination = dest
            }
            statusMessage = "Telegram reconnected."
            await runIntegrityAudit()
        case .dropbox:
            do {
                _ = try await DropboxSignIn.shared.signIn()
                if var dest = secondaryDestination {
                    dest.state = .active
                    persistDestination(dest, for: currentPrimaryKey)
                    secondaryDestination = dest
                }
                statusMessage = "Dropbox reconnected."
                await runIntegrityAudit()
            } catch DropboxOAuth.SignInError.cancelled {
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't reconnect Dropbox. Try again."
            }
        case .onedrive:
            do {
                _ = try await OneDriveSignIn.shared.signIn()
                if var dest = secondaryDestination {
                    dest.state = .active
                    persistDestination(dest, for: currentPrimaryKey)
                    secondaryDestination = dest
                }
                statusMessage = "OneDrive reconnected."
                await runIntegrityAudit()
            } catch OneDriveOAuth.SignInError.cancelled {
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't reconnect OneDrive. Try again."
            }
        default:
            break
        }
    }

    /// Recomputes verified counts when the secondary provider's Fast video copies toggle changes.
    func refreshVerifiedCount() {
        refreshPipelineSnapshot()
        guard let secondary = secondaryDestination else { return }
        let store = AppEnvironment.shared.store
        let libEncrypted = AppEnvironment.shared.library.isEncrypted
        let destKind = secondary.location.kind
        let includeSmoothPreview = Prefs.streamingCopies(for: destKind)
        let ledger = confirmedPartsByItem
        Task.detached(priority: .utility) {
            let stats = Self.countVerifiedCompleteItems(
                ledger: ledger,
                store: store,
                libraryEncrypted: libEncrypted,
                destinationKind: destKind,
                includeSmoothPreview: includeSmoothPreview
            )
            await MainActor.run {
                self.verifiedSecondaryItemCount = stats.complete
                self.totalEligibleItemCount = stats.eligible
            }
        }
    }

    /// Safely deletes ONLY optional fast video copies (`sp`) from the secondary destination.
    /// Originals, paired videos, edits, and thumbnails are NEVER touched; every item's original is verified
    /// present in both primary and secondary before its secondary fast copy is deleted (AGENTS.md Rule 1).
    func removeSecondaryFastVideoCopies(
        progress: @escaping @Sendable (BackupEngine.FastVideoCleanupProgress) -> Void
    ) async -> BackupEngine.FastVideoCleanupResult {
        guard let secondary = secondaryDestination,
              let provider = Self.resolveProvider(for: secondary.location, env: AppEnvironment.shared) else {
            return BackupEngine.FastVideoCleanupResult(
                removed: 0, freedBytes: 0, skipped: 0, failed: 0, stopped: false,
                stopReason: "Reconnect \(secondaryProviderName) before removing fast copies."
            )
        }
        guard !isRepairing, !isAuditing else {
            return BackupEngine.FastVideoCleanupResult(
                removed: 0, freedBytes: 0, skipped: 0, failed: 0, stopped: false,
                stopReason: "Wait for copy verification to finish before removing fast copies."
            )
        }

        let primaryKey = currentPrimaryKey
        var ledger = confirmedPartsByItem
        let store = AppEnvironment.shared.store

        // 5-layer original-protection check before selecting any secondary `sp` ref for deletion.
        var candidates: [(itemId: String, part: ConfirmedSecondaryPart)] = []
        var skipped = 0
        for (itemId, parts) in ledger {
            let spParts = parts.filter { $0.role == CaptionMeta.Role.smoothPreview.rawValue }
            guard !spParts.isEmpty else { continue }
            let nonSpRefs = Set(parts.filter { $0.role != CaptionMeta.Role.smoothPreview.rawValue }.map(\.ref))
            let hasOriginalOnSecondary = parts.contains { $0.partIndex == 0 && $0.role != CaptionMeta.Role.smoothPreview.rawValue && $0.size > 0 }
            let primaryItem = try? store.item(id: itemId)
            let hasOriginalOnPrimary = primaryItem?.status == .backedUp && !(primaryItem?.parts("o").isEmpty ?? true)
            guard hasOriginalOnSecondary && hasOriginalOnPrimary else {
                skipped += spParts.count
                continue
            }
            for sp in spParts {
                // Never delete a ref that could collide with any non-`sp` part.
                guard !nonSpRefs.contains(sp.ref) else {
                    skipped += 1
                    continue
                }
                candidates.append((itemId, sp))
            }
        }

        let total = candidates.count
        guard total > 0 else {
            return BackupEngine.FastVideoCleanupResult(removed: 0, freedBytes: 0, skipped: skipped, failed: 0, stopped: false, stopReason: nil)
        }

        var removed = 0
        var freedBytes: Int64 = 0
        var failed = 0
        var stopped = false
        var stopReason: String?

        if secondary.location.kind == .telegram {
            let batchSize = CloudTrash.maxMessagesPerDelete
            for start in stride(from: 0, to: candidates.count, by: batchSize) {
                if Task.isCancelled { stopped = true; break }
                let batch = Array(candidates[start..<min(start + batchSize, candidates.count)])
                progress(BackupEngine.FastVideoCleanupProgress(
                    done: removed, total: total, freedBytes: freedBytes,
                    currentName: "", phase: "Removing from Telegram"
                ))
                do {
                    try await provider.delete(batch.map(\.part.ref))
                    for entry in batch {
                        ledger[entry.itemId]?.removeAll { $0.ref == entry.part.ref }
                        removed += 1
                        freedBytes += entry.part.size
                    }
                    confirmedPartsByItem = ledger
                    scheduleSaveLedger(ledger, for: primaryKey)
                    if start + batchSize < candidates.count {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                    }
                } catch StorageError.rateLimited(let seconds) {
                    if seconds > 60 {
                        stopReason = "Paused for Telegram rate limit (\(seconds) s). Try again shortly."
                        stopped = true
                        break
                    }
                    try? await Task.sleep(nanoseconds: UInt64(max(seconds, 1)) * 1_000_000_000)
                    failed += batch.count
                } catch StorageError.authExpired, StorageError.authRevoked {
                    updateSecondaryState(.needsReconnect)
                    stopReason = "Telegram session expired. Reconnect and try again."
                    stopped = true
                    break
                } catch {
                    failed += batch.count
                }
            }
        } else {
            for (index, entry) in candidates.enumerated() {
                if Task.isCancelled { stopped = true; break }
                progress(BackupEngine.FastVideoCleanupProgress(
                    done: index, total: total, freedBytes: freedBytes,
                    currentName: "", phase: "Removing from \(secondary.displayName)"
                ))
                do {
                    try await provider.delete([entry.part.ref])
                    ledger[entry.itemId]?.removeAll { $0.ref == entry.part.ref }
                    removed += 1
                    freedBytes += entry.part.size
                    confirmedPartsByItem = ledger
                    scheduleSaveLedger(ledger, for: primaryKey)
                    if index + 1 < candidates.count {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                } catch StorageError.authExpired, StorageError.authRevoked {
                    updateSecondaryState(.needsReconnect)
                    stopReason = "\(secondary.displayName) access expired. Reconnect and try again."
                    stopped = true
                    break
                } catch StorageError.rateLimited(let seconds) {
                    if seconds > 60 {
                        stopReason = "Paused for rate limit (\(seconds) s). Try again shortly."
                        stopped = true
                        break
                    }
                    try? await Task.sleep(nanoseconds: UInt64(max(seconds, 2)) * 1_000_000_000)
                    failed += 1
                } catch {
                    failed += 1
                }
            }
        }

        progress(BackupEngine.FastVideoCleanupProgress(
            done: removed, total: total, freedBytes: freedBytes,
            currentName: "", phase: stopped ? "Stopped" : "Done"
        ))
        refreshVerifiedCount()
        return BackupEngine.FastVideoCleanupResult(
            removed: removed, freedBytes: freedBytes, skipped: skipped,
            failed: failed, stopped: stopped, stopReason: stopReason
        )
    }

    /// Disconnects the second-copy pairing without deleting any files from either cloud.
    func disconnectSecondary() {
        cancelCurrentMirror?()
        cancelCurrentMirror = nil
        pendingLedgerSave?.cancel()
        pendingLedgerSave = nil
        saveTask?.cancel()
        saveTask = nil
        isRepairing = false
        let key = currentPrimaryKey
        Prefs.defaults.removeObject(forKey: Self.destPrefix + key)
        Prefs.defaults.removeObject(forKey: Self.lastAuditPrefix + key)
        Prefs.defaults.removeObject(forKey: Self.pausedPrefix + key)
        let url = Self.ledgerURL(for: key)
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }
        secondaryDestination = nil
        confirmedPartsByItem = [:]
        verifiedSecondaryItemCount = 0
        totalEligibleItemCount = 0
        lastAuditReport = nil
        isPausedByUser = false
        isStartingCopy = false
        resetRunProgress()
        refreshPipelineSnapshot()
        let staging = AppEnvironment.shared.stagingDirectory
        Task.detached(priority: .utility) { LocalMirrorHandoff.clearAll(in: staging) }
        statusMessage = "Second copy disconnected. Existing files in both clouds were not deleted."
        errorMessage = nil
    }

    func stopMirroring(userInitiated: Bool = true) {
        if userInitiated {
            setPausedByUser(true)
            flushLedgerSaveNow(for: currentPrimaryKey)
            let staging = AppEnvironment.shared.stagingDirectory
            Task.detached(priority: .utility) { LocalMirrorHandoff.clearAll(in: staging) }
        }
        cancelCurrentMirror?()
        cancelCurrentMirror = nil
        activeWorkQueue = nil
        isRepairing = false
        isStartingCopy = false
        resetRunProgress()
        #if os(iOS)
        IdleTimerHold.set("multicopy", false)
        #endif
        if userInitiated {
            statusMessage = "Copying paused."
        }
    }

    /// Runs a real verification pass against the secondary `StorageProvider` via `describeAll(...)`
    /// (or `title()` when no items have been mirrored yet). Never deletes or forgets items on
    /// auth/network errors: marks `.needsReconnect` instead.
    func runIntegrityAudit() async {
        guard let primary = primaryDestination, let secondary = secondaryDestination else { return }
        guard !isAuditing, !isRepairing else { return }
        isAuditing = true
        errorMessage = nil
        statusMessage = nil
        defer { isAuditing = false }

        let key = primary.id
        var ledger = confirmedPartsByItem
        let secondaryName = secondary.displayName
        let secondaryProvider = Self.resolveProvider(for: secondary.location, env: AppEnvironment.shared)

        if let secondaryProvider {
            let allRefs = ledger.values.flatMap { $0.map(\.ref) }
            do {
                if allRefs.isEmpty {
                    // Verify the secondary destination is reachable and authorized before reporting ready items.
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
                errorMessage = "\(secondaryName) access expired. Reconnect to check your second copy."
                return
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't reach \(secondaryName) right now. Try again."
                return
            }
        } else {
            updateSecondaryState(.needsReconnect)
            errorMessage = "Reconnect \(secondaryName) to check your second copy."
            return
        }

        let finalLedger = ledger
        let store = AppEnvironment.shared.store
        let libEncrypted = AppEnvironment.shared.library.isEncrypted
        let destKind = secondary.location.kind
        let includeSmoothPreview = Prefs.streamingCopies(for: destKind)
        let (report, verifiedCount, eligibleCount): (IntegrityAuditReport, Int, Int) = await Task.detached(priority: .utility) {
            let backedUp = ((try? store.items(status: .backedUp)) ?? []).filter {
                MultiCopyPlan.canMirrorItem($0, libraryEncrypted: libEncrypted, destinationKind: destKind)
            }
            var completeCount = 0
            let records = backedUp.map { item -> ItemCopyRecord in
                let mirrorPlans = MultiCopyPlan.mirrorParts(for: item, includeSmoothPreview: includeSmoothPreview)
                let expectedCount = mirrorPlans.count
                let primaryIndices = Set(0..<expectedCount)
                // Only count secondary parts whose byte size matches the current primary part (catches edits).
                let secondaryIndices = Set((finalLedger[item.id] ?? []).compactMap { confirmed -> Int? in
                    guard confirmed.partIndex >= 0, confirmed.partIndex < mirrorPlans.count else { return nil }
                    return confirmed.size == mirrorPlans[confirmed.partIndex].file.size ? confirmed.partIndex : nil
                })
                if secondaryIndices.count == expectedCount {
                    completeCount += 1
                }
                var map: [String: Set<Int>] = [primary.id: primaryIndices]
                if !secondaryIndices.isEmpty {
                    map[secondary.id] = secondaryIndices
                }
                return ItemCopyRecord(itemId: item.id, expectedPartCount: expectedCount, confirmedParts: map)
            }
            let audit = MultiCopyPlan.audit(items: records, primaryKey: primary.id, secondaryKey: secondary.id)
            return (audit, completeCount, backedUp.count)
        }.value

        verifiedSecondaryItemCount = verifiedCount
        totalEligibleItemCount = eligibleCount
        lastAuditReport = report
        Prefs.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastAuditPrefix + primary.id)
        if report.isHealthy {
            statusMessage = "Both copies verified · \(report.healthyItemCount.formatted()) items confirmed."
        } else {
            let n = report.repairActions.count
            statusMessage = "\(n.formatted()) \(n == 1 ? "item" : "items") ready to copy."
        }
    }

    /// Feeds a freshly confirmed primary upload directly into the parallel second-copy worker so Step 2
    /// starts copying within seconds of upload #1 (using `LocalMirrorHandoff` with zero re-download from primary).
    /// Never blocks primary backup.
    func enqueueConfirmedPrimaryItem(_ itemId: String) {
        guard hasActiveSecondCopy, !isPausedByUser, let secondary = secondaryDestination else { return }
        guard secondary.state == .active || secondary.state == .syncing else { return }
        guard AppEnvironment.shared.library.isEncrypted, AppEnvironment.shared.library.isUnlocked else { return }
        let store = AppEnvironment.shared.store
        let primaryKey = currentPrimaryKey
        let destId = secondary.id
        let destKind = secondary.location.kind
        let includeSmoothPreview = Prefs.streamingCopies(for: destKind)
        let confirmed = confirmedPartsByItem[itemId] ?? []

        Task { @MainActor [weak self] in
            guard let self, self.hasActiveSecondCopy, !self.isPausedByUser else { return }
            guard let item = await Task.detached(priority: .utility, operation: { try? store.item(id: itemId) }).value,
                  item.status == .backedUp,
                  MultiCopyPlan.canMirrorItem(item, libraryEncrypted: true, destinationKind: destKind) else {
                return
            }
            let plans = MultiCopyPlan.mirrorParts(for: item, includeSmoothPreview: includeSmoothPreview)
            guard !plans.isEmpty else { return }
            var byIndex: [Int: Int64] = [:]
            for part in confirmed { byIndex[part.partIndex] = part.size }
            let missing = plans.indices.filter { idx in byIndex[idx] != plans[idx].file.size }
            guard !missing.isEmpty else { return }

            let action = CopyRepairAction(
                itemId: item.id,
                sourceDestinationKey: primaryKey,
                targetDestinationKey: destId,
                missingPartIndices: missing
            )
            self.totalEligibleItemCount = max(self.totalEligibleItemCount, self.verifiedSecondaryItemCount + 1)
            if let queue = self.activeWorkQueue {
                let added = await queue.enqueue(action)
                if added {
                    let current = self.mirrorProgress ?? (0, 0)
                    self.mirrorProgress = (current.done, current.total + 1)
                    self.estimator?.addQueued(isVideo: item.kind == .video, videoDuration: item.duration)
                    self.refreshOverallTimeLeft()
                }
            } else if !self.isRepairing && !self.isAuditing && !self.isStartingCopy && self.shouldAutoMirrorNow {
                Task { @MainActor in
                    _ = await self.repairMissingParts(
                        userStarted: false,
                        initialActions: [action],
                        runPostAudit: false
                    )
                }
            }
        }
    }

    /// Awaits an already-running pipelined copy session (if any) before checking for remaining backlog items.
    func awaitCurrentMirrorIfRunning() async {
        if let running = activeMirrorTask {
            _ = await running.value
        }
    }

    /// Automatically audits and mirrors newly backed-up items right after a primary backup finishes.
    /// Respects user pause; runs inside `ContinuedBackup` so iOS 26 gets Live Activity & background continuity.
    func triggerAutoMirrorIfNeeded() {
        guard shouldAutoMirrorNow else { return }
        ContinuedBackup.startSecondCopy(userStarted: false)
    }

    /// Runs an audit and mirrors missing parts inside the caller's existing background/continued task.
    /// Returns how many items were copied and whether more remain (e.g. interrupted by iOS expiration).
    @discardableResult
    func runMirrorSession(
        userStarted: Bool,
        isCancelled callerCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> (copied: Int, remaining: Int, failed: Int, error: String?) {
        if userStarted {
            setPausedByUser(false)
        } else if isPausedByUser {
            return (0, 0, 0, nil)
        }
        guard !isRepairing else { return (0, runRemaining, failedInRun, nil) }
        markStartingCopy(true)
        if isAuditing {
            for _ in 0..<40 where isAuditing {
                if callerCancelled() {
                    markStartingCopy(false)
                    return (0, 0, 0, nil)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        await runIntegrityAudit()
        if callerCancelled() {
            markStartingCopy(false)
            return (0, lastAuditReport?.repairActions.count ?? 0, 0, nil)
        }
        guard let report = lastAuditReport, !report.repairActions.isEmpty else {
            markStartingCopy(false)
            return (0, 0, 0, errorMessage)
        }
        let result = await repairMissingParts(userStarted: userStarted, isCancelled: callerCancelled)
        markStartingCopy(false)
        return result
    }

    /// Runs an audit if needed and immediately copies any missing encrypted parts to the secondary cloud.
    /// Routes through `ContinuedBackup.startSecondCopy` so Step 2 gets the exact same iOS 26 Dynamic Island /
    /// Lock Screen Live Activity and background execution as Step 1.
    func startMirroringNow() async {
        setPausedByUser(false)
        ContinuedBackup.startSecondCopy(userStarted: true)
    }

    /// Transfers encrypted CGFE parts from the healthy primary `StorageProvider` to the secondary `StorageProvider`,
    /// using parallel lanes (2 for Telegram per AGENTS.md Rule 3, 3 for Google Drive), live byte progress,
    /// `BackupTimeEstimator` ETA, `LocalMirrorHandoff` zero-download optimization, and `StorageConfirmation.confirms(...)`
    /// before recording each part (Rule 1).
    @discardableResult
    func repairMissingParts(
        userStarted: Bool = true,
        isCancelled callerCancelled: @escaping @Sendable () -> Bool = { false },
        initialActions: [CopyRepairAction]? = nil,
        runPostAudit: Bool = true
    ) async -> (copied: Int, remaining: Int, failed: Int, error: String?) {
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to mirror and repair copies."
            return (0, 0, 0, errorMessage)
        }
        guard let secondary = secondaryDestination else { return (0, 0, 0, nil) }
        let sourceActions: [CopyRepairAction]
        if let initialActions, !initialActions.isEmpty {
            sourceActions = initialActions
        } else if let report = lastAuditReport, !report.repairActions.isEmpty {
            sourceActions = report.repairActions
        } else {
            return (0, 0, 0, nil)
        }
        guard !isRepairing, !isAuditing else { return (0, runRemaining, failedInRun, nil) }

        let secondaryName = secondary.displayName
        guard let library = AppEnvironment.shared.library else {
            errorMessage = "Primary storage is not connected."
            return (0, 0, 0, errorMessage)
        }
        guard library.isEncrypted else {
            errorMessage = "Second-copy backups are always end-to-end encrypted."
            return (0, 0, 0, errorMessage)
        }
        guard library.isUnlocked, let captionKey = library.keys?.captionKey else {
            errorMessage = "Unlock your library before copying to \(secondaryName)."
            return (0, 0, 0, errorMessage)
        }
        guard let primaryProvider = AppEnvironment.shared.storage else {
            errorMessage = "Primary storage is not connected."
            return (0, 0, 0, errorMessage)
        }
        guard let secondaryProvider = Self.resolveProvider(for: secondary.location, env: AppEnvironment.shared) else {
            updateSecondaryState(.needsReconnect)
            errorMessage = "Reconnect \(secondaryName) before copying."
            return (0, 0, 0, errorMessage)
        }

        let block = copyBlocker(for: secondaryName)
        if let blockerMsg = block.message {
            if userStarted { errorMessage = blockerMsg }
            statusMessage = blockerMsg
            return (0, sourceActions.count, 0, blockerMsg)
        }

        let allActions = sourceActions.filter { $0.targetDestinationKey == secondary.id }
        guard !allActions.isEmpty else { return (0, 0, 0, nil) }

        let primaryKey = currentPrimaryKey
        let store = AppEnvironment.shared.store
        let staging = AppEnvironment.shared.stagingDirectory
        let deviceSrc = Device.isMac ? "mac" : "ios"
        let destKind = secondary.location.kind
        let includeSmoothPreview = Prefs.streamingCopies(for: destKind)
        let photosOnly = block.photosOnly

        // Pre-compute estimator stats, Wi-Fi video deferral, and small-first / big-videos-last ordering off the main thread
        // (mirrors `UploadOrder`: photos first so 90% of the library is protected fast, large videos last from cloud).
        let prep: (actions: [CopyRepairAction], deferredVideos: Int, photos: Int, videos: Int, videoSeconds: Double) = await Task.detached(priority: .utility) {
            var ranked: [(action: CopyRepairAction, isVideo: Bool, size: Int64, createdAt: Date)] = []
            ranked.reserveCapacity(allActions.count)
            var deferred = 0
            var photos = 0
            var videos = 0
            var videoSeconds = 0.0
            for action in allActions {
                guard let item = try? store.item(id: action.itemId),
                      MultiCopyPlan.canMirrorItem(item, libraryEncrypted: true, destinationKind: destKind) else {
                    continue
                }
                let isVideo = item.kind == .video
                if photosOnly && isVideo {
                    deferred += 1
                    continue
                }
                ranked.append((action, isVideo, item.fileSize, item.creationDate ?? .distantPast))
                if isVideo {
                    videos += 1
                    videoSeconds += max(item.duration ?? BackupTimeEstimator.fallbackVideoDuration, 1)
                } else {
                    photos += 1
                }
            }
            // Photos first (newest first), then videos smallest → largest so giant 4K videos always copy last.
            ranked.sort { a, b in
                if a.isVideo != b.isVideo { return !a.isVideo }
                if a.isVideo {
                    if a.size != b.size { return a.size < b.size }
                    return a.createdAt > b.createdAt
                }
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.size < b.size
            }
            return (ranked.map(\.action), deferred, photos, videos, videoSeconds)
        }.value

        if prep.actions.isEmpty {
            videosWaitingForWiFi = prep.deferredVideos
            if prep.deferredVideos > 0 {
                statusMessage = "\(prep.deferredVideos) \(prep.deferredVideos == 1 ? "video" : "videos") waiting for Wi-Fi."
            }
            return (0, prep.deferredVideos, 0, nil)
        }

        isRepairing = true
        isStartingCopy = false
        errorMessage = nil
        statusMessage = nil
        notice = nil
        failedInRun = 0
        videosWaitingForWiFi = prep.deferredVideos
        lanes = [:]
        secondsLeft = [:]
        rates = [:]
        lastLanePublish = [:]

        let total = prep.actions.count
        mirrorProgress = (0, total)
        estimator = BackupTimeEstimator(photos: prep.photos, videos: prep.videos, videoSeconds: prep.videoSeconds)
        overallSecondsLeft = nil

        // Pre-query Telegram's account upload limit once (2 GB free / 4 GB Premium) so we never waste bandwidth
        // downloading an oversized part that Telegram would reject.
        let telegramMaxPartSize: Int64? = destKind == .telegram
            ? await AppEnvironment.shared.td.uploadLimit()
            : nil

        let workQueue = MirrorWorkQueue(actions: prep.actions)
        let floodGate = MirrorFloodGate()
        // AGENTS.md Rule 3: at most 2 parallel uploads to Telegram; 3 parallel lanes to Google Drive.
        // Keep full lane count even on a pipelined 1-item start so newly arriving items run in parallel immediately.
        let maxLanes = destKind == .telegram ? 2 : 3
        let laneCount = initialActions != nil ? maxLanes : min(total, maxLanes)
        let confirmedSnapshot = self.confirmedPartsByItem
        let manualCancel = OSAllocatedUnfairLock(initialState: false)
        self.activeWorkQueue = workQueue

        let task = Task { @MainActor [self] () -> (copied: Int, remaining: Int, failed: Int, error: String?) in
            var stoppedForError = false
            var fatalError: String?
            var completed = 0
            var failed = 0

            #if os(iOS)
            let keepAwake = Prefs.defaults.bool(forKey: Prefs.Key.keepAwakeDuringBackup)
            if keepAwake { IdleTimerHold.set("multicopy", true) }
            #else
            let macActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Copying second backup"
            )
            #endif
            defer {
                self.cancelCurrentMirror = nil
                self.activeWorkQueue = nil
                self.activeMirrorTask = nil
                self.flushLedgerSaveNow(for: primaryKey)
                self.isRepairing = false
                self.isStartingCopy = false
                self.lanes = [:]
                self.secondsLeft = [:]
                self.rates = [:]
                self.estimator = nil
                self.overallSecondsLeft = nil
                self.lastLanePublish = [:]
                self.notice = nil
                self.mirrorProgress = nil
                self.currentItemName = nil
                // Guarantee zero stale handoff files remain on disk once copying finishes while primary is idle.
                if !BackupActivity.shared.isRunning {
                    Task.detached(priority: .utility) { LocalMirrorHandoff.clearAll(in: staging) }
                }
                #if os(iOS)
                IdleTimerHold.set("multicopy", false)
                #else
                ProcessInfo.processInfo.endActivity(macActivity)
                #endif
            }

            let stateLock = OSAllocatedUnfairLock(initialState: (stopped: false, error: nil as String?))
            let shouldStop: @Sendable () -> Bool = {
                Task.isCancelled || callerCancelled() || manualCancel.withLock { $0 } || stateLock.withLock { $0.stopped }
            }

            let isLowMemoryDevice = ProcessInfo.processInfo.physicalMemory <= 4_500_000_000

            await withTaskGroup(of: Void.self) { group in
                for laneIndex in 0..<laneCount {
                    let laneKey = "mc-\(laneIndex)"
                    group.addTask { [weak self] in
                        while !shouldStop() {
                            // Adaptive parallel RAM guard: on ≤ 4 GB RAM devices (iPhone XS / 11), keep secondary to
                            // 1 gentle lane while primary backup is also active; 6+ GB devices use full 2 Telegram lanes
                            // immediately (still strictly obeying AGENTS.md Rule 3 and the 320 MB RAM guard below).
                            if laneIndex > 0 && isLowMemoryDevice {
                                var primaryActive = await MainActor.run { BackupActivity.shared.isRunning }
                                while primaryActive && !shouldStop() {
                                    try? await Task.sleep(nanoseconds: 500_000_000)
                                    primaryActive = await MainActor.run { BackupActivity.shared.isRunning }
                                }
                                if shouldStop() { break }
                            }
                            // Live memory pressure guard: if primary backup's 4K video export or TDLib pushes RAM
                            // above 320 MB, pause gently and trim TDLib cache before starting another part.
                            while !shouldStop() && AppMemory.footprintMB() >= 320 {
                                if destKind == .telegram {
                                    await AppEnvironment.shared.td.optimizeStorage(maxBytes: Prefs.mediaCacheBytes)
                                }
                                try? await Task.sleep(nanoseconds: 2_000_000_000)
                            }
                            if shouldStop() { break }

                            await floodGate.waitIfNeeded(isCancelled: shouldStop)
                            if shouldStop() { break }
                            guard let action = await workQueue.next() else { break }

                            guard let item = await Task.detached(priority: .utility, operation: {
                                try? store.item(id: action.itemId)
                            }).value else { continue }
                            guard MultiCopyPlan.canMirrorItem(item, libraryEncrypted: true, destinationKind: destKind) else {
                                continue
                            }
                            let mirrorPlans = MultiCopyPlan.mirrorParts(
                                for: item,
                                src: deviceSrc,
                                includeSmoothPreview: includeSmoothPreview
                            )
                            guard !mirrorPlans.isEmpty else { continue }

                            await MainActor.run {
                                guard let self else { return }
                                self.currentItemName = item.filename
                                self.lanes[laneKey] = BackupActivity.LaneProgress(
                                    name: item.filename,
                                    sent: 0,
                                    total: 0,
                                    stage: "downloading"
                                )
                            }

                            var itemConfirmed = await MainActor.run {
                                self?.confirmedPartsByItem[item.id] ?? confirmedSnapshot[item.id] ?? []
                            }
                            let wasCompleteBefore = Self.isItemCompleteInLedger(itemConfirmed, expectedPlans: mirrorPlans)
                            var itemFailed = false

                            for idx in action.missingPartIndices {
                                if shouldStop() { break }
                                // Thermal protection: pause gently if the device hits critical heat on huge runs.
                                if ProcessInfo.processInfo.thermalState == .critical {
                                    await MainActor.run { self?.notice = "Device is warm. Pausing briefly to cool down…" }
                                    while !shouldStop() && ProcessInfo.processInfo.thermalState == .critical {
                                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                                    }
                                    await MainActor.run {
                                        if self?.notice?.contains("warm") == true { self?.notice = nil }
                                    }
                                    if shouldStop() { break }
                                }
                                await floodGate.waitIfNeeded(isCancelled: shouldStop)
                                if shouldStop() { break }
                                guard idx < mirrorPlans.count else { continue }
                                let plan = mirrorPlans[idx]
                                let part = plan.file
                                if let limit = telegramMaxPartSize, part.size > limit {
                                    AppLog.shared.warn("MultiCopy: skipped part larger than Telegram's \(limit >> 20) MB account limit")
                                    itemFailed = true
                                    break
                                }
                                let tempURL = staging.appendingPathComponent("mc-\(UUID().uuidString).cgfe")
                                defer { try? FileManager.default.removeItem(at: tempURL) }

                                do {
                                    // Phase 1: Reuse the exact just-encrypted `.cgfe` part from LocalMirrorHandoff when
                                    // available (zero download from primary); otherwise check free space and download
                                    // the encrypted blob directly from primary.
                                    var usedLocalHandoff = LocalMirrorHandoff.take(
                                        itemId: item.id,
                                        role: plan.role.rawValue,
                                        partIndex: plan.partIndexInRole,
                                        expectedSize: part.size,
                                        to: tempURL,
                                        in: staging
                                    )
                                    func downloadFromPrimarySafely() async throws {
                                        try? FileManager.default.removeItem(at: tempURL)
                                        let required = part.size + CloudUploader.spaceMargin
                                        if let free = CloudUploader.freeSpace(at: staging), free < required {
                                            // Reclaim any waiting handoff cache before deciding the device is out of space.
                                            LocalMirrorHandoff.clearAll(in: staging)
                                            if let freeAfter = CloudUploader.freeSpace(at: staging), freeAfter < required {
                                                throw NotEnoughSpaceError(needed: required - freeAfter)
                                            }
                                        }
                                        try await primaryProvider.download(part.ref, to: tempURL) { _ in }
                                    }
                                    if !usedLocalHandoff {
                                        try await downloadFromPrimarySafely()
                                    }
                                    if shouldStop() { break }

                                    var (byteSize, sha256) = try await Task.detached(priority: .utility) {
                                        try Self.fileSizeAndSHA256(at: tempURL)
                                    }.value
                                    // If a local handoff file ever fails size validation, fall back to primary cloud immediately.
                                    if byteSize != part.size && usedLocalHandoff {
                                        usedLocalHandoff = false
                                        try await downloadFromPrimarySafely()
                                        if shouldStop() { break }
                                        (byteSize, sha256) = try await Task.detached(priority: .utility) {
                                            try Self.fileSizeAndSHA256(at: tempURL)
                                        }.value
                                    }
                                    guard byteSize == part.size else {
                                        throw StorageError.integrityMismatch
                                    }
                                    // Standard Format-1 encrypted caption + opaque name so Copy 2 restores natively.
                                    let encodedCaption = try CaptionCodec.encode(plan.meta, captionKey: captionKey)
                                    guard encodedCaption.hasPrefix(CaptionCodec.encryptedPrefix) else {
                                        throw StorageError.integrityMismatch
                                    }
                                    func uploadPart(size: Int64, hash: String) async throws -> StoredObject {
                                        let opaqueName = KeptPart.opaqueName()
                                        let outgoing = OutgoingObject(
                                            name: opaqueName,
                                            file: tempURL,
                                            size: size,
                                            meta: .caption(encodedCaption),
                                            sha256: hash
                                        )
                                        await MainActor.run {
                                            guard let self else { return }
                                            self.lastLanePublish[laneKey] = CFAbsoluteTimeGetCurrent()
                                            self.lanes[laneKey] = BackupActivity.LaneProgress(
                                                name: item.filename,
                                                sent: 0,
                                                total: size,
                                                stage: "uploading",
                                                itemBytes: size
                                            )
                                        }
                                        let result = try await secondaryProvider.put(outgoing) { sent in
                                            Task { @MainActor [weak self] in
                                                guard let self, self.isRepairing else { return }
                                                let now = CFAbsoluteTimeGetCurrent()
                                                let last = self.lastLanePublish[laneKey] ?? 0
                                                guard sent >= size || now - last >= 0.2 else { return }
                                                self.lastLanePublish[laneKey] = now
                                                self.lanes[laneKey] = BackupActivity.LaneProgress(
                                                    name: item.filename,
                                                    sent: min(sent, size),
                                                    total: size,
                                                    stage: "uploading",
                                                    itemBytes: size
                                                )
                                            }
                                        }
                                        guard StorageConfirmation.confirms(
                                            result,
                                            sent: outgoing,
                                            requireChecksum: secondaryProvider.limits.requiresChecksum
                                        ) else {
                                            throw StorageError.integrityMismatch
                                        }
                                        return result
                                    }

                                    let stored: StoredObject
                                    do {
                                        stored = try await uploadPart(size: byteSize, hash: sha256)
                                    } catch StorageError.integrityMismatch where usedLocalHandoff {
                                        // Handoff cache failed integrity check on upload: retry once straight from primary cloud.
                                        usedLocalHandoff = false
                                        try await downloadFromPrimarySafely()
                                        if shouldStop() { break }
                                        (byteSize, sha256) = try await Task.detached(priority: .utility) {
                                            try Self.fileSizeAndSHA256(at: tempURL)
                                        }.value
                                        guard byteSize == part.size else { throw StorageError.integrityMismatch }
                                        stored = try await uploadPart(size: byteSize, hash: sha256)
                                    }
                                    itemConfirmed.removeAll { $0.partIndex == idx }
                                    itemConfirmed.append(ConfirmedSecondaryPart(
                                        partIndex: idx,
                                        ref: stored.ref,
                                        size: stored.size,
                                        sha256: stored.sha256 ?? sha256,
                                        role: plan.role.rawValue
                                    ))
                                    await MainActor.run {
                                        guard let self else { return }
                                        if self.secondaryDestination?.state != .active {
                                            self.updateSecondaryState(.active)
                                        }
                                        if self.notice != nil { self.notice = nil }
                                    }
                                    // TelegramProvider.put already enforces UploadPacer pacing & ≤ 2 slots (AGENTS.md Rule 3).
                                } catch let spaceErr as NotEnoughSpaceError {
                                    let msg = spaceErr.localizedDescription
                                    stateLock.withLock { $0.stopped = true; $0.error = msg }
                                    await MainActor.run { self?.errorMessage = msg }
                                    itemFailed = true
                                    break
                                } catch StorageError.authExpired, StorageError.authRevoked {
                                    let msg = "\(secondaryName) access expired. Reconnect to continue copying."
                                    stateLock.withLock { $0.stopped = true; $0.error = msg }
                                    await MainActor.run {
                                        self?.updateSecondaryState(.needsReconnect)
                                        self?.errorMessage = msg
                                    }
                                    itemFailed = true
                                    break
                                } catch StorageError.quotaExceeded {
                                    let msg = "\(secondaryName) is full. Free up space there to continue copying."
                                    stateLock.withLock { $0.stopped = true; $0.error = msg }
                                    await MainActor.run {
                                        self?.updateSecondaryState(.quotaFull)
                                        self?.errorMessage = msg
                                    }
                                    itemFailed = true
                                    break
                                } catch StorageError.rateLimited(let retryAfter) {
                                    // AGENTS.md Rule 3: honour Telegram FLOOD_WAIT / Retry-After exactly — never retry early.
                                    await MainActor.run { self?.updateSecondaryState(.rateLimited) }
                                    if retryAfter >= 24 * 3600 {
                                        let msg = "\(secondaryName) reached its daily upload limit. Copying can continue in 24 hours."
                                        stateLock.withLock { $0.stopped = true; $0.error = msg }
                                        await MainActor.run { self?.statusMessage = msg }
                                        itemFailed = true
                                        break
                                    }
                                    if retryAfter > 60 {
                                        let msg = "Paused while waiting for \(secondaryName) rate limit (\(retryAfter) s). Try again shortly."
                                        stateLock.withLock { $0.stopped = true; $0.error = msg }
                                        await MainActor.run { self?.statusMessage = msg }
                                        itemFailed = true
                                        break
                                    }
                                    let wait = StorageRetry.delay(
                                        for: .rateLimited(retryAfterSeconds: retryAfter),
                                        attempt: 1,
                                        jitter: 0.25
                                    ) ?? Double(max(retryAfter, 2))
                                    let waitSec = Int(ceil(wait))
                                    await floodGate.hold(for: wait)
                                    await MainActor.run {
                                        self?.notice = "Waiting for \(secondaryName) (\(waitSec) s)…"
                                    }
                                    await floodGate.waitIfNeeded(isCancelled: shouldStop)
                                    await MainActor.run {
                                        self?.notice = nil
                                    }
                                    itemFailed = true
                                    break
                                } catch let err as StorageError where err.isRetryable {
                                    if let wait = StorageRetry.delay(for: err, attempt: 1, jitter: 0.25) {
                                        try? await Task.sleep(for: .seconds(wait))
                                    }
                                    itemFailed = true
                                    break
                                } catch {
                                    if error is CancellationError || shouldStop() { break }
                                    AppLog.shared.warn("MultiCopy: part mirror failed (\(error.localizedDescription))")
                                    itemFailed = true
                                    break
                                }
                            }

                            let finalConfirmed = itemConfirmed
                            let didFail = itemFailed
                            await MainActor.run {
                                guard let self else { return }
                                self.lanes[laneKey] = nil
                                if !finalConfirmed.isEmpty {
                                    self.confirmedPartsByItem[item.id] = finalConfirmed
                                    self.scheduleSaveLedger(self.confirmedPartsByItem, for: primaryKey)
                                    if !wasCompleteBefore && Self.isItemCompleteInLedger(finalConfirmed, expectedPlans: mirrorPlans) {
                                        self.verifiedSecondaryItemCount += 1
                                    }
                                }
                                if didFail {
                                    if !shouldStop() {
                                        failed += 1
                                        self.failedInRun = failed
                                    }
                                } else if !shouldStop() {
                                    completed += 1
                                    let currentTotal = max(self.mirrorProgress?.total ?? total, completed)
                                    self.mirrorProgress = (completed, currentTotal)
                                    self.estimator?.recordCompletion(
                                        isVideo: item.kind == .video,
                                        videoDuration: item.duration,
                                        uploaded: true
                                    )
                                    self.refreshOverallTimeLeft()
                                    if let lid = item.localIdentifier {
                                        self.landedSeq &+= 1
                                        BackupActivity.shared.landed = BackupActivity.Landed(
                                            localIdentifier: lid,
                                            sequence: self.landedSeq
                                        )
                                    }
                                }
                            }
                            // Keep TDLib's internal cache bounded during huge multi-thousand-item copy runs on 4–6 GB iPhones.
                            let copiedSoFar = await MainActor.run { completed }
                            if destKind == .telegram && copiedSoFar > 0 && copiedSoFar % 40 == 0 && AppMemory.footprintMB() >= 250 {
                                await AppEnvironment.shared.td.optimizeStorage(maxBytes: Prefs.mediaCacheBytes)
                            }
                        }
                        await MainActor.run {
                            self?.lanes[laneKey] = nil
                        }
                    }
                }
            }

            let stopState = stateLock.withLock { $0 }
            stoppedForError = stopState.stopped
            fatalError = stopState.error

            let finalTotal = max(self.mirrorProgress?.total ?? total, completed)
            let remaining = max(0, finalTotal - completed) + prep.deferredVideos

            // Never run a post-audit or clobber pause/error messages when stopped early.
            guard !Task.isCancelled, !callerCancelled(), !manualCancel.withLock({ $0 }), !stoppedForError else {
                return (completed, remaining, failed, fatalError)
            }
            self.isRepairing = false
            self.activeWorkQueue = nil
            self.lanes = [:]
            self.mirrorProgress = nil
            if runPostAudit {
                await self.runIntegrityAudit()
                if completed > 0 {
                    Haptics.success()
                    self.statusMessage = "Verified and copied \(completed.formatted()) \(completed == 1 ? "item" : "items") to \(secondaryName)."
                }
            }
            return (completed, remaining, failed, nil)
        }
        activeMirrorTask = task
        cancelCurrentMirror = {
            manualCancel.withLock { $0 = true }
            task.cancel()
        }
        return await task.value
    }

    var lastCheckedDate: Date? {
        let ts = Prefs.defaults.double(forKey: Self.lastAuditPrefix + currentPrimaryKey)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    // MARK: - Helpers

    nonisolated private static func activeSecondaryDestination(primaryKey: String, isPlus: Bool) -> CopyDestination? {
        guard isPlus else { return nil }
        guard let data = Prefs.defaults.data(forKey: destPrefix + primaryKey),
              let dest = try? JSONDecoder().decode(CopyDestination.self, from: data),
              MultiCopyPlan.effectiveState(for: dest, isPlus: isPlus) != .pausedByExpiration else {
            return nil
        }
        return dest
    }

    nonisolated private static func resolveProvider(for location: LibraryLocation, env: AppEnvironment) -> (any StorageProvider)? {
        switch location {
        case .drive(let folderId, _):
            return env.driveProvider(folderId: folderId)
        case .dropbox(let folderId, _):
            return env.dropboxProvider(folderId: folderId)
        case .onedrive(let folderId, _):
            return env.onedriveProvider(folderId: folderId)
        case .s3:
            return env.s3Provider()
        case .webdav:
            return env.webdavProvider()
        case .telegram(let chatId):
            guard TDCredentials.load() != nil else { return nil }
            if !env.td.isReady && (env.td.auth == .closed || env.td.auth == .needsCredentials) {
                env.td.start()
            }
            return env.telegramProvider(chatId: chatId)
        }
    }

    private func updateSecondaryState(_ state: CopyDestinationState) {
        guard var dest = secondaryDestination, dest.state != state else { return }
        dest.state = state
        secondaryDestination = dest
        persistDestination(dest, for: currentPrimaryKey)
        refreshPipelineSnapshot()
    }

    private func persistDestination(_ dest: CopyDestination, for primaryKey: String) {
        if let encoded = try? JSONEncoder().encode(dest) {
            Prefs.defaults.set(encoded, forKey: Self.destPrefix + primaryKey)
        }
    }

    /// Coalesces and serializes ledger JSON writes off the main actor (AGENTS.md Rule 5) so 25k-item copy runs
    /// don't rewrite a multi-megabyte JSON file on every single photo; always flushed immediately on pause/finish.
    private func scheduleSaveLedger(_ ledger: [String: [ConfirmedSecondaryPart]], for primaryKey: String) {
        pendingLedgerSave?.cancel()
        let snapshot = ledger
        pendingLedgerSave = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.enqueueLedgerWrite(snapshot, for: primaryKey)
        }
    }

    private func flushLedgerSaveNow(for primaryKey: String) {
        pendingLedgerSave?.cancel()
        pendingLedgerSave = nil
        enqueueLedgerWrite(confirmedPartsByItem, for: primaryKey)
    }

    private func enqueueLedgerWrite(_ snapshot: [String: [ConfirmedSecondaryPart]], for primaryKey: String) {
        let previous = saveTask
        saveTask = Task.detached(priority: .utility) {
            _ = await previous?.value
            Self.saveLedger(snapshot, for: primaryKey)
        }
    }

    nonisolated private static func isItemCompleteInLedger(
        _ confirmed: [ConfirmedSecondaryPart],
        expectedPlans: [MirrorPartPlan]
    ) -> Bool {
        let expectedSizes = expectedPlans.map(\.file.size)
        var byIndex: [Int: Int64] = [:]
        for part in confirmed { byIndex[part.partIndex] = part.size }
        return MultiCopyPlan.arePartsVerified(confirmedSizeByIndex: byIndex, expectedSizes: expectedSizes)
    }

    nonisolated private static func countVerifiedCompleteItems(
        ledger: [String: [ConfirmedSecondaryPart]],
        store: LibraryStore,
        libraryEncrypted: Bool,
        destinationKind: StorageKind,
        includeSmoothPreview: Bool
    ) -> (complete: Int, eligible: Int) {
        guard let backedUp = try? store.items(status: .backedUp) else { return (0, 0) }
        var complete = 0
        var eligible = 0
        for item in backedUp {
            guard MultiCopyPlan.canMirrorItem(item, libraryEncrypted: libraryEncrypted, destinationKind: destinationKind) else { continue }
            eligible += 1
            guard let confirmed = ledger[item.id], !confirmed.isEmpty else { continue }
            if isItemCompleteInLedger(
                confirmed,
                expectedPlans: MultiCopyPlan.mirrorParts(for: item, includeSmoothPreview: includeSmoothPreview)
            ) {
                complete += 1
            }
        }
        return (complete, eligible)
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
        var url = ledgerURL(for: primaryKey)
        if let data = try? JSONEncoder().encode(ledger) {
            try? data.write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    /// Looks for an existing Google Drive library carrying the exact same `LibraryHeader` (same recovery key)
    /// so reconnecting or using a second device resumes Copy 2 without creating duplicate folders.
    private func findMatchingDriveLibrary(client: DriveClient, header: LibraryHeader) async throws -> LibraryLocation? {
        let entries = try await DriveProvider.librariesWithHeaderCopy(client)
        for entry in entries {
            guard let provider = AppEnvironment.shared.driveProvider(folderId: entry.library.folderId),
                  let record = try? await provider.readHeader(),
                  let first = record.lines.first,
                  first == header.line else { continue }
            return LibraryLocation.drive(folderId: entry.library.folderId, libraryId: entry.library.libraryId)
        }
        return nil
    }

    private func findMatchingCloudLibrary(kind: StorageKind, header: LibraryHeader) async throws -> LibraryLocation? {
        let libs: [CloudFolderCatalog.Library]
        switch kind {
        case .dropbox:
            guard let client = AppEnvironment.shared.dropboxClient() else { return nil }
            libs = try await DropboxProvider.libraries(client)
        case .onedrive:
            guard let client = AppEnvironment.shared.onedriveClient() else { return nil }
            libs = try await OneDriveProvider.libraries(client)
        default:
            return nil
        }
        for lib in libs {
            let provider: (any StorageProvider)? = kind == .dropbox
                ? AppEnvironment.shared.dropboxProvider(folderId: lib.folderId)
                : AppEnvironment.shared.onedriveProvider(folderId: lib.folderId)
            guard let provider,
                  let record = try? await provider.readHeader(),
                  let first = record.lines.first,
                  first == header.line else { continue }
            return lib.location
        }
        return nil
    }

    /// Looks for an existing private Telegram channel carrying the exact same `LibraryHeader` (same recovery key)
    /// so reconnecting or using a second device resumes Copy 2 without creating duplicate channels.
    private func findMatchingTelegramChannel(library: LibraryService, header: LibraryHeader) async throws -> Int64? {
        let candidates = try await library.candidateChannels()
        for choice in candidates where choice.isLibrary {
            if let existing = try? await library.readHeaderChecked(chatId: choice.id, waitOutFlood: false),
               existing.line == header.line {
                return choice.id
            }
        }
        return nil
    }

    /// Scans an existing matching Copy 2 destination once on resume and records every already-uploaded part
    /// matching our local backed-up items so Lelvo skips already-copied files instead of re-uploading them.
    private func adoptExistingSecondaryParts(
        from provider: any StorageProvider,
        captionKey: SymmetricKey,
        primaryKey: String,
        destKind: StorageKind
    ) async {
        let store = AppEnvironment.shared.store
        let libEncrypted = AppEnvironment.shared.library.isEncrypted
        let includeSmoothPreview = Prefs.streamingCopies(for: destKind)
        let adopted: [String: [ConfirmedSecondaryPart]] = await Task.detached(priority: .utility) {
            let backedUp = ((try? store.items(status: .backedUp)) ?? []).filter {
                MultiCopyPlan.canMirrorItem($0, libraryEncrypted: libEncrypted, destinationKind: destKind)
            }
            var plansByItem: [String: [MirrorPartPlan]] = [:]
            plansByItem.reserveCapacity(backedUp.count)
            for item in backedUp {
                plansByItem[item.id] = MultiCopyPlan.mirrorParts(for: item, includeSmoothPreview: includeSmoothPreview)
            }

            var out: [String: [ConfirmedSecondaryPart]] = [:]
            var cursor: ListCursor? = nil
            var pages = 0
            while pages < 200 {
                pages += 1
                guard let page = try? await provider.list(after: cursor, pageSize: 100) else { break }
                for obj in page.objects {
                    guard case .caption(let raw) = obj.meta,
                          let meta = try? CaptionCodec.decode(raw, captionKey: captionKey),
                          let itemPlans = plansByItem[meta.id] else { continue }
                    let partIdxInRole = meta.p.flatMap { $0.first.map(Int.init) } ?? 0
                    guard let matched = itemPlans.first(where: {
                        $0.role == meta.r && $0.partIndexInRole == partIdxInRole && $0.file.size == obj.size
                    }) else { continue }
                    var list = out[meta.id] ?? []
                    list.removeAll { $0.partIndex == matched.flatIndex }
                    list.append(ConfirmedSecondaryPart(
                        partIndex: matched.flatIndex,
                        ref: obj.ref,
                        size: obj.size,
                        sha256: obj.sha256,
                        role: matched.role.rawValue
                    ))
                    out[meta.id] = list
                }
                guard let next = page.next else { break }
                cursor = next
            }
            return out
        }.value

        guard !adopted.isEmpty else { return }
        var merged = confirmedPartsByItem
        for (itemId, parts) in adopted {
            var list = merged[itemId] ?? []
            for p in parts {
                list.removeAll { $0.partIndex == p.partIndex }
                list.append(p)
            }
            merged[itemId] = list
        }
        confirmedPartsByItem = merged
        scheduleSaveLedger(merged, for: primaryKey)
        refreshVerifiedCount()
        AppLog.shared.log("MultiCopy: adopted existing parts for \(adopted.count) items on resume")
    }

    nonisolated private static func deleteAllLocalLedgers() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: AppPaths.support, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.lastPathComponent.hasPrefix("multicopy-ledger-") {
            try? fm.removeItem(at: url)
        }
    }
}

/// Thread-safe work queue handing out copy actions to parallel mirror lanes and accepting newly confirmed
/// primary items dynamically while Step 1 and Step 2 run in parallel.
private actor MirrorWorkQueue {
    private var actions: [CopyRepairAction]
    private var seenItemIds: Set<String>
    private var index = 0

    init(actions: [CopyRepairAction]) {
        self.actions = actions
        self.seenItemIds = Set(actions.map(\.itemId))
    }

    func enqueue(_ action: CopyRepairAction) -> Bool {
        guard seenItemIds.insert(action.itemId).inserted else { return false }
        actions.append(action)
        return true
    }

    func next() -> CopyRepairAction? {
        guard index < actions.count else { return nil }
        let action = actions[index]
        index += 1
        return action
    }
}

/// Shared FLOOD_WAIT / rate-limit gate across parallel mirror lanes (AGENTS.md Rule 3).
private actor MirrorFloodGate {
    private var holdUntil: Date = .distantPast

    func hold(for seconds: Double) {
        let target = Date().addingTimeInterval(seconds)
        if target > holdUntil { holdUntil = target }
    }

    func waitIfNeeded(isCancelled: @Sendable () -> Bool) async {
        while !isCancelled() {
            let remaining = holdUntil.timeIntervalSinceNow
            guard remaining > 0 else { return }
            let slice = min(remaining, 0.5)
            try? await Task.sleep(for: .seconds(slice))
        }
    }
}
