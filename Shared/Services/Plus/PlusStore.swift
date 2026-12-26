import Foundation
import os
import StoreKit

/// Feature context for contextual pain-moment Plus paywalls.
enum PlusFeature: String, Identifiable, Sendable {
    case multiCopy
    case multipleLibraries
    case lockedFolder
    case smartSearch
    case smartCleanup
    case memoriesThemes
    case folderBackup

    var id: String { rawValue }

    var headline: String {
        switch self {
        case .multiCopy: return "Keep two independent cloud copies"
        case .multipleLibraries: return "Keep libraries cleanly separated"
        case .lockedFolder: return "Keep private photos out of sight"
        case .smartSearch: return "Find receipts, text and scenes"
        case .smartCleanup: return "Reclaim space in minutes"
        case .memoriesThemes: return "Theme memories"
        case .folderBackup: return "Keep a local second copy"
        }
    }

    var subtitle: String {
        switch self {
        case .multiCopy:
            return "Back up each photo to two providers, verify every part and repair missing copies automatically."
        case .multipleLibraries:
            return "Create separate Personal, Work or Family libraries on any supported provider and switch in one tap."
        case .lockedFolder:
            return "Hide sensitive photos behind Face ID or your passcode, synced encrypted across your devices."
        case .smartSearch:
            return "Search text inside screenshots, documents and objects — indexed privately on your device."
        case .smartCleanup:
            return "Review similar bursts, old screenshots and large videos while your cloud library stays untouched."
        case .memoriesThemes:
            return "Automatic stories for pets, beaches, food and more, built privately on your device."
        case .folderBackup:
            return "Mirror your decrypted library into Year/Month folders on a drive you own."
        }
    }
}

/// Lelvo Plus entitlement. Purchases go through the App Store / Mac App Store (StoreKit 2). No Lelvo account server.
/// Product IDs must match App Store Connect (and Config/Lelvo.storekit in Debug).
@MainActor
final class PlusStore: ObservableObject {
    static let shared = PlusStore()

    static let yearlyId = "lelvo_plus_yearly"
    static let monthlyId = "lelvo_plus_monthly"
    static let lifetimeId = "lelvo_plus_lifetime"
    /// Active store SKUs queried from App Store Connect (Yearly + Monthly only).
    static let productIds: Set<String> = [yearlyId, monthlyId]

    /// Plus is enabled on `phase2_plus` (Wave 1). Free backup, restore, encryption and Free Up Space never depend on it.
    static let offered = true

    @Published private(set) var isPlus = false {
        didSet {
            let value = isPlus
            Self.cachedIsPlus.withLock { $0 = value }
        }
    }
    private nonisolated static let cachedIsPlus = OSAllocatedUnfairLock(initialState: false)
    nonisolated static var isPlusSnapshot: Bool { cachedIsPlus.withLock { $0 } }
    @Published private(set) var activeProductId: String?
    @Published private(set) var products: [Product] = []
    @Published private(set) var productsLoaded = false
    @Published private(set) var busy = false
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    /// Debug / local testing only: unlock without a store purchase. Ignored in Release builds.
    @Published var debugUnlocked: Bool {
        didSet {
            Prefs.defaults.set(debugUnlocked, forKey: Prefs.Key.plusDebugUnlocked)
            refreshEntitlement()
        }
    }

    private var updates: Task<Void, Never>?

    private init() {
        #if DEBUG
        debugUnlocked = Prefs.defaults.bool(forKey: Prefs.Key.plusDebugUnlocked)
        #else
        debugUnlocked = false
        #endif
        guard Self.offered else { return }
        refreshEntitlement()
        updates = Task { await listenForTransactions() }
        Task { await loadProducts() }
    }

    deinit { updates?.cancel() }

    var yearly: Product? { products.first { $0.id == Self.yearlyId } }
    var monthly: Product? { products.first { $0.id == Self.monthlyId } }
    var lifetime: Product? { products.first { $0.id == Self.lifetimeId } }

    var activePlanLabel: String? {
        switch activeProductId {
        case Self.lifetimeId: return "Lifetime"
        case Self.yearlyId: return "Yearly"
        case Self.monthlyId: return "Monthly"
        default:
            #if DEBUG
            if debugUnlocked { return "Debug" }
            #endif
            return nil
        }
    }

    func loadProducts() async {
        do {
            products = try await Product.products(for: Self.productIds).sorted { $0.price < $1.price }
        } catch {
            AppLog.shared.warn("Plus: couldn't load products (\(error.localizedDescription))")
        }
        productsLoaded = true
    }

    func purchase(_ product: Product) async {
        busy = true
        errorMessage = nil
        statusMessage = nil
        defer { busy = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try check(verification)
                await transaction.finish()
                await updateEntitlement()
                if isPlus { statusMessage = "Lelvo Plus is active." }
            case .userCancelled:
                break
            case .pending:
                statusMessage = "Purchase is pending approval."
            @unknown default:
                break
            }
        } catch {
            errorMessage = "Couldn't complete the purchase. Try again."
            AppLog.shared.warn("Plus: purchase failed (\(error.localizedDescription))")
        }
    }

    func restore() async {
        busy = true
        errorMessage = nil
        statusMessage = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            // Awaited: read before it finished, isPlus was still false and a real purchase showed as "not found".
            await updateEntitlement()
            if isPlus {
                statusMessage = "Purchases restored."
            } else {
                errorMessage = "No Plus purchase found for this Apple Account."
            }
        } catch {
            errorMessage = "Couldn't restore purchases. Try again."
            AppLog.shared.warn("Plus: restore failed (\(error.localizedDescription))")
        }
    }

    func refreshEntitlement() {
        Task { await updateEntitlement() }
    }

    func updateEntitlement() async {
        var entitled = false
        var matchedProductId: String?
        #if DEBUG
        if debugUnlocked { entitled = true }
        #endif
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, Self.productIds.contains(t.productID) else { continue }
            if t.revocationDate != nil { continue }
            if let expiration = t.expirationDate, expiration < Date() { continue }
            entitled = true
            // Prefer lifetime if multiple entitlements are ever present.
            if matchedProductId == nil || t.productID == Self.lifetimeId {
                matchedProductId = t.productID
            }
        }
        activeProductId = matchedProductId
        isPlus = entitled
    }

    private func listenForTransactions() async {
        for await update in Transaction.updates {
            if case .verified(let t) = update {
                await t.finish()
                await updateEntitlement()
            }
        }
    }

    private func check(_ result: VerificationResult<Transaction>) throws -> Transaction {
        switch result {
        case .unverified(_, let error): throw error
        case .verified(let t): return t
        }
    }
}
