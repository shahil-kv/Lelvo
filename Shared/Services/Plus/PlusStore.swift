import Foundation
import os
import StoreKit

/// Feature context for contextual Plus paywalls.
enum PlusFeature: String, Identifiable, Sendable {
    case multiCopy
    case multipleLibraries
    case lockedFolder
    case smartSearch
    case smartCleanup
    case memoriesThemes
    case folderBackup
    case encryptedSharing
    case s3Storage
    case selectiveBackup
    case people
    case metadataEditor

    var id: String { rawValue }

    var headline: String {
        switch self {
        case .multiCopy: return "Keep a second cloud copy"
        case .multipleLibraries: return "Keep separate libraries"
        case .lockedFolder: return "Keep private photos out of sight"
        case .smartSearch: return "Search text and scenes in photos"
        case .smartCleanup: return "Clean up space safely"
        case .memoriesThemes: return "Theme memories"
        case .folderBackup: return "Keep a local folder copy"
        case .encryptedSharing: return "Share photos privately"
        case .s3Storage: return "Back up to your own cloud"
        case .selectiveBackup: return "Choose what backs up and when"
        case .people: return "Group photos by people and pets"
        case .metadataEditor: return "Edit photo dates and places"
        }
    }

    var subtitle: String {
        switch self {
        case .multiCopy:
            return "Back up each photo to two providers, check every part and repair missing copies."
        case .multipleLibraries:
            return "Keep personal, work or family libraries separate across providers and switch anytime."
        case .lockedFolder:
            return "Lock sensitive photos behind \(BiometricGate.biometryTitle) or your passcode, synced encrypted across your devices."
        case .smartSearch:
            return "Find text inside receipts, documents and screenshots, indexed privately on this \(Device.name)."
        case .smartCleanup:
            return "Review similar shots, old screenshots and large videos. Your cloud library stays untouched."
        case .memoriesThemes:
            return "Automatic stories for pets, trips, food and more, built on this \(Device.name)."
        case .folderBackup:
            return "Mirror your library into Year/Month folders on a drive you own."
        case .encryptedSharing:
            return "Create encrypted links and shared albums on your own storage with one-tap revoke."
        case .s3Storage:
            return "Connect your Cloudflare R2, Backblaze B2, AWS S3 or MinIO bucket."
        case .selectiveBackup:
            return "Skip screen recordings or messaging folders, and set quiet hours for uploads."
        case .people:
            return "Find photos of family, friends and pets privately on this \(Device.name)."
        case .metadataEditor:
            return "Fix camera dates and locations, synced encrypted across your devices."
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
    /// Active store SKUs queried from App Store Connect (Yearly + Monthly).
    static let productIds: Set<String> = [yearlyId, monthlyId]

    /// Plus is enabled on `phase2_plus`. Free backup, restore, encryption and Free Up Space never depend on it.
    static let offered = true

    /// Account subscriptions management page for macOS (iOS uses `.manageSubscriptionsSheet`).
    static let manageSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!
    /// Mac App Store offer-code redemption link (iOS uses `.offerCodeRedemption`).
    static let macRedeemCodeURL = URL(string: "macappstores://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/freeProductCodeWizard")!

    @Published private(set) var isPlus = false {
        didSet {
            let value = isPlus
            Self.cachedIsPlus.withLock { $0 = value }
        }
    }
    private nonisolated static let cachedIsPlus = OSAllocatedUnfairLock(initialState: false)
    nonisolated static var isPlusSnapshot: Bool { cachedIsPlus.withLock { $0 } }

    @Published private(set) var activeProductId: String?
    @Published private(set) var expirationDate: Date?
    @Published private(set) var willAutoRenew: Bool?
    @Published private(set) var products: [Product] = []
    @Published private(set) var productsLoaded = false
    @Published private(set) var productsLoadFailed = false
    @Published private(set) var yearlyTrialEligible = false
    @Published private(set) var yearlyTrialPeriodText: String?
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

    var activePlanLabel: String? {
        switch activeProductId {
        case Self.yearlyId: return "Yearly"
        case Self.monthlyId: return "Monthly"
        default:
            #if DEBUG
            if debugUnlocked { return "Debug" }
            #endif
            return nil
        }
    }

    /// Dynamic percentage saved by choosing Yearly over 12 Monthly payments (rounded, only when >= 5%).
    var yearlySavingsPercent: Int? {
        guard let yearly, let monthly else {
            #if DEBUG
            return productsLoaded ? 44 : nil
            #else
            return nil
            #endif
        }
        return Self.savingsPercent(yearlyPrice: yearly.price, monthlyPrice: monthly.price)
    }

    static func savingsPercent(yearlyPrice: Decimal, monthlyPrice: Decimal) -> Int? {
        let annualMonthly = monthlyPrice * Decimal(12)
        guard annualMonthly > 0, yearlyPrice > 0, yearlyPrice < annualMonthly else { return nil }
        let ratio = NSDecimalNumber(decimal: yearlyPrice).doubleValue / NSDecimalNumber(decimal: annualMonthly).doubleValue
        let pct = Int(((1.0 - ratio) * 100.0).rounded())
        return pct >= 5 ? pct : nil
    }

    func clearMessages() {
        errorMessage = nil
        statusMessage = nil
    }

    func loadProducts() async {
        productsLoadFailed = false
        do {
            let loaded = try await Product.products(for: Self.productIds).sorted { $0.price < $1.price }
            products = loaded
            productsLoadFailed = loaded.isEmpty
            await refreshTrialEligibility()
        } catch {
            productsLoadFailed = products.isEmpty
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
                await refreshTrialEligibility()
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
            await refreshTrialEligibility()
            if isPlus {
                statusMessage = "Purchases restored."
            } else {
                errorMessage = "No Plus subscription found for this Apple Account."
            }
        } catch {
            errorMessage = "Couldn't restore purchases. Try again."
            AppLog.shared.warn("Plus: restore failed (\(error.localizedDescription))")
        }
    }

    func refreshEntitlement() {
        Task(priority: .userInitiated) { await updateEntitlement() }
    }

    func updateEntitlement() async {
        var entitled = false
        var matchedProductId: String?
        var matchedExpiration: Date?
        #if DEBUG
        if debugUnlocked { entitled = true }
        #endif
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, Self.productIds.contains(t.productID) else { continue }
            if t.revocationDate != nil { continue }
            if let expiration = t.expirationDate, expiration < Date() { continue }
            entitled = true
            // Prefer yearly if multiple entitlements are ever present.
            if matchedProductId == nil || t.productID == Self.yearlyId {
                matchedProductId = t.productID
                matchedExpiration = t.expirationDate
            }
        }
        activeProductId = matchedProductId
        expirationDate = matchedExpiration
        isPlus = entitled
        await refreshRenewalStatus(for: matchedProductId)
    }

    private func refreshTrialEligibility() async {
        guard let yearly, let subscription = yearly.subscription, let intro = subscription.introductoryOffer,
              intro.paymentMode == .freeTrial else {
            yearlyTrialEligible = false
            yearlyTrialPeriodText = nil
            return
        }
        yearlyTrialEligible = await subscription.isEligibleForIntroOffer
        yearlyTrialPeriodText = Self.formatTrialPeriod(intro.period)
    }

    private func refreshRenewalStatus(for productId: String?) async {
        guard let productId,
              let product = products.first(where: { $0.id == productId }),
              let statuses = try? await product.subscription?.status else {
            willAutoRenew = nil
            return
        }
        for status in statuses where status.state == .subscribed || status.state == .inGracePeriod {
            if case .verified(let renewal) = status.renewalInfo {
                willAutoRenew = renewal.willAutoRenew
                return
            }
        }
        willAutoRenew = nil
    }

    private static func formatTrialPeriod(_ period: Product.SubscriptionPeriod) -> String {
        let days: Int
        switch period.unit {
        case .day: days = period.value
        case .week: days = period.value * 7
        case .month:
            return period.value == 1 ? "1 month" : "\(period.value) months"
        case .year:
            return period.value == 1 ? "1 year" : "\(period.value) years"
        @unknown default:
            return "7 days"
        }
        return days == 1 ? "1 day" : "\(days) days"
    }

    private func listenForTransactions() async {
        for await update in Transaction.updates {
            if case .verified(let t) = update {
                await t.finish()
                await updateEntitlement()
                await refreshTrialEligibility()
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
