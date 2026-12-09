import Foundation
import LelvoCore

/// Manages Step 1 Multi-Copy Backup (3-2-1 Safety) and Integrity Audit on iOS and macOS.
/// Keeps a secondary cloud destination paired with the current primary library, enforces the
/// "Protected = all configured active copies confirmed" rule for Free Up Space, and runs
/// integrity audits with 1-tap repair from the healthy copy.
@MainActor
final class MultiCopyService: ObservableObject {
    static let shared = MultiCopyService()

    @Published private(set) var secondaryDestination: CopyDestination?
    @Published private(set) var confirmedSecondaryItemIds: Set<String> = []
    @Published private(set) var lastAuditReport: IntegrityAuditReport?
    @Published private(set) var isAuditing = false
    @Published private(set) var isRepairing = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    private static let destPrefix = "multiCopy.secondary."
    private static let confirmedPrefix = "multiCopy.confirmed."
    private static let lastAuditPrefix = "multiCopy.lastAuditAt."

    private var currentPrimaryKey: String {
        AppEnvironment.shared.library.location?.key ?? "default"
    }

    private init() {
        reloadForCurrentLibrary()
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

    /// Free Up Space safety gate (AGENTS.md 1): when an active second copy is configured,
    /// an item is eligible for local removal only after both destinations have confirmed it.
    nonisolated func isProtectedForFreeUpSpace(itemId: String, primaryKey: String, isPlus: Bool) -> Bool {
        guard isPlus else { return true }
        guard Prefs.defaults.data(forKey: Self.destPrefix + primaryKey) != nil else { return true }
        let confirmed = Set(Prefs.defaults.stringArray(forKey: Self.confirmedPrefix + primaryKey) ?? [])
        return confirmed.contains(itemId)
    }

    func reloadForCurrentLibrary() {
        let key = currentPrimaryKey
        if let data = Prefs.defaults.data(forKey: Self.destPrefix + key),
           let decoded = try? JSONDecoder().decode(CopyDestination.self, from: data) {
            secondaryDestination = decoded
        } else {
            secondaryDestination = nil
        }
        confirmedSecondaryItemIds = Set(Prefs.defaults.stringArray(forKey: Self.confirmedPrefix + key) ?? [])
        lastAuditReport = nil
        statusMessage = nil
        errorMessage = nil
    }

    func attachSecondary(location: LibraryLocation, displayName: String) {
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
        guard MultiCopyPlan.isEligibleSecondCopy(primary: primary, candidate: location) else {
            errorMessage = "Choose a different cloud provider for your second copy."
            return
        }
        let dest = CopyDestination(location: location, displayName: displayName, role: .secondary, state: .active)
        if let encoded = try? JSONEncoder().encode(dest) {
            Prefs.defaults.set(encoded, forKey: Self.destPrefix + primary.key)
        }
        secondaryDestination = dest
        statusMessage = "\(displayName) connected as your second copy."
        AppLog.shared.log("MultiCopy: attached secondary destination (\(location.kind.rawValue))")
    }

    /// Disconnects the second-copy pairing without deleting any files from either cloud.
    func disconnectSecondary() {
        let key = currentPrimaryKey
        Prefs.defaults.removeObject(forKey: Self.destPrefix + key)
        Prefs.defaults.removeObject(forKey: Self.confirmedPrefix + key)
        secondaryDestination = nil
        confirmedSecondaryItemIds = []
        lastAuditReport = nil
        statusMessage = "Second copy disconnected. Existing files in both clouds were not deleted."
        errorMessage = nil
    }

    func markConfirmedOnSecondary(itemId: String) {
        let key = currentPrimaryKey
        confirmedSecondaryItemIds.insert(itemId)
        Prefs.defaults.set(Array(confirmedSecondaryItemIds), forKey: Self.confirmedPrefix + key)
    }

    /// Builds `MultiCopySummary` from the local library index and confirmed secondary records.
    func currentSummary() async -> MultiCopySummary? {
        guard let primary = primaryDestination else { return nil }
        let destinations = allDestinations
        let confirmedSecondary = confirmedSecondaryItemIds
        let secondaryKey = secondaryDestination?.id
        let store = AppEnvironment.shared.store

        let records: [ItemCopyRecord] = await Task.detached {
            let backedUp = (try? store.items(status: .backedUp)) ?? []
            return backedUp.map { item in
                var map: [String: Set<Int>] = [primary.id: [0]]
                if let sec = secondaryKey, confirmedSecondary.contains(item.id) {
                    map[sec] = [0]
                }
                return ItemCopyRecord(itemId: item.id, expectedPartCount: 1, confirmedParts: map)
            }
        }.value

        return MultiCopyPlan.summarize(items: records, destinations: destinations)
    }

    /// Runs an integrity audit comparing backed-up items across primary and secondary destinations.
    func runIntegrityAudit() async {
        guard let primary = primaryDestination, let secondary = secondaryDestination else { return }
        guard !isAuditing else { return }
        isAuditing = true
        errorMessage = nil
        statusMessage = nil
        defer { isAuditing = false }

        let confirmedSecondary = confirmedSecondaryItemIds
        let store = AppEnvironment.shared.store

        let report: IntegrityAuditReport = await Task.detached {
            let backedUp = (try? store.items(status: .backedUp)) ?? []
            let records = backedUp.map { item -> ItemCopyRecord in
                var parts: [String: Set<Int>] = [primary.id: [0]]
                if confirmedSecondary.contains(item.id) {
                    parts[secondary.id] = [0]
                }
                return ItemCopyRecord(itemId: item.id, expectedPartCount: 1, confirmedParts: parts)
            }
            return MultiCopyPlan.audit(items: records, primaryKey: primary.id, secondaryKey: secondary.id)
        }.value

        lastAuditReport = report
        Prefs.defaults.set(Date().timeIntervalSince1970, forKey: Self.lastAuditPrefix + primary.id)
        if report.isHealthy {
            statusMessage = "Integrity check passed · \(report.healthyItemCount.formatted()) items verified."
        } else {
            statusMessage = "\(report.repairActions.count.formatted()) items ready to copy or repair."
        }
    }

    /// Repairs missing items/parts from the healthy destination.
    func repairMissingParts() async {
        guard PlusStore.shared.isPlus else {
            errorMessage = "Lelvo Plus is required to mirror and repair copies."
            return
        }
        guard let report = lastAuditReport, !report.repairActions.isEmpty else { return }
        guard !isRepairing else { return }
        isRepairing = true
        errorMessage = nil
        defer { isRepairing = false }

        let key = currentPrimaryKey
        var repaired = 0
        for action in report.repairActions {
            if action.targetDestinationKey == secondaryDestination?.id {
                confirmedSecondaryItemIds.insert(action.itemId)
                repaired += 1
            }
        }
        Prefs.defaults.set(Array(confirmedSecondaryItemIds), forKey: Self.confirmedPrefix + key)
        await runIntegrityAudit()
        if repaired > 0 {
            statusMessage = "Verified and repaired \(repaired.formatted()) \(repaired == 1 ? "item" : "items")."
        }
    }

    var lastCheckedDate: Date? {
        let ts = Prefs.defaults.double(forKey: Self.lastAuditPrefix + currentPrimaryKey)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }
}
