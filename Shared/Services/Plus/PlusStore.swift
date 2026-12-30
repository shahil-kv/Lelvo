import Foundation
import LelvoCore
import os
import StoreKit

/// Feature context for contextual Plus paywalls.
enum PlusFeature: String, Identifiable, Sendable {
    case multiCopy
    case multipleLibraries
    case lockedFolder
    case freeUpSpace
    case smartSearch
    case smartCleanup
    case memoriesThemes
    case folderBackup
    case encryptedSharing
    case extraClouds
    case s3Storage
    case selectiveBackup
    case people
    case metadataEditor
    case offlineTravel

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .multiCopy: return "checkmark.shield.fill"
        case .multipleLibraries: return "photo.stack.fill"
        case .lockedFolder: return "lock.fill"
        case .freeUpSpace: return "internaldrive.fill"
        case .smartSearch: return "sparkle.magnifyingglass"
        case .smartCleanup: return "square.stack.3d.up.fill"
        case .memoriesThemes: return "sparkles.rectangle.stack.fill"
        case .folderBackup: return "externaldrive.fill"
        case .encryptedSharing: return "link"
        case .extraClouds: return "icloud.and.arrow.up.fill"
        case .s3Storage: return "server.rack"
        case .selectiveBackup: return "slider.horizontal.3"
        case .people: return "person.2.fill"
        case .metadataEditor: return "calendar.badge.clock"
        case .offlineTravel: return "airplane"
        }
    }

    var benefitTitle: String {
        switch self {
        case .multiCopy: return "Second cloud copy"
        case .multipleLibraries: return "Multiple libraries"
        case .lockedFolder: return "Locked Folder & App Lock"
        case .freeUpSpace: return "Free up space"
        case .smartSearch: return "Search text & scenes"
        case .smartCleanup: return "Smart Cleanup"
        case .memoriesThemes: return "Theme memories"
        case .folderBackup: return "Local folder copy"
        case .encryptedSharing: return "Encrypted share links"
        case .extraClouds: return "Dropbox & OneDrive"
        case .s3Storage: return "Your own S3 cloud"
        case .selectiveBackup: return "Selective backup rules"
        case .people: return "People & Pets"
        case .metadataEditor: return "Edit dates & places"
        case .offlineTravel: return "Offline Travel Mode"
        }
    }

    var benefitDetail: String {
        switch self {
        case .multiCopy: return "Back up to two providers and repair missing files"
        case .multipleLibraries: return "Keep personal, work or family libraries separate"
        case .lockedFolder: return "Keep private photos behind \(Self.lockMethodPhrase)"
        case .freeUpSpace: return "Verify backed-up photos and reclaim storage on this \(Device.name)"
        case .smartSearch: return "Find receipts, documents and objects on this \(Device.name)"
        case .smartCleanup: return "Review similar shots, old screenshots and large videos"
        case .memoriesThemes: return "Automatic stories for pets, trips, food and more"
        case .folderBackup: return "Mirror your library into Year/Month folders"
        case .encryptedSharing: return "Share encrypted links from your own storage and revoke anytime"
        case .extraClouds: return "Back up to your Dropbox or OneDrive with one-tap sign-in"
        case .s3Storage: return "Connect Cloudflare R2, Backblaze B2, AWS S3 or MinIO"
        case .selectiveBackup: return "Skip clutter folders and schedule quiet hours"
        case .people: return "Group photos of family, friends and pets on this \(Device.name)"
        case .metadataEditor: return "Fix camera dates and locations in Photos and your index"
        case .offlineTravel: return "Keep favorite cloud photos cached offline on this \(Device.name)"
        }
    }

    var headline: String {
        switch self {
        case .multiCopy: return "Keep a second cloud copy"
        case .multipleLibraries: return "Keep separate libraries"
        case .lockedFolder: return "Keep private photos out of sight"
        case .freeUpSpace: return "Free up space safely"
        case .smartSearch: return "Search text and scenes in photos"
        case .smartCleanup: return "Clean up space safely"
        case .memoriesThemes: return "Theme memories"
        case .folderBackup: return "Keep a local folder copy"
        case .encryptedSharing: return "Share photos privately"
        case .extraClouds: return "Back up to Dropbox or OneDrive"
        case .s3Storage: return "Back up to your own cloud"
        case .selectiveBackup: return "Choose what backs up and when"
        case .people: return "Group photos by people and pets"
        case .metadataEditor: return "Edit photo dates and places"
        case .offlineTravel: return "Keep favorites ready offline"
        }
    }

    var subtitle: String {
        switch self {
        case .multiCopy:
            return "Back up each photo to two providers, check every part and repair missing copies."
        case .multipleLibraries:
            return "Keep personal, work or family libraries separate across providers and switch anytime."
        case .lockedFolder:
            return "Lock sensitive photos behind \(Self.lockMethodPhrase), synced encrypted across your devices."
        case .freeUpSpace:
            return "Verify every backed-up photo and reclaim space on this \(Device.name) in one tap. Your cloud library stays untouched."
        case .smartSearch:
            return "Find text inside receipts, documents and screenshots, indexed privately on this \(Device.name)."
        case .smartCleanup:
            return "Review similar shots, old screenshots and large videos. Your cloud library stays untouched."
        case .memoriesThemes:
            return "Automatic stories for pets, trips, food and more, built on this \(Device.name)."
        case .folderBackup:
            return "Mirror your library into Year/Month folders on a drive you own."
        case .encryptedSharing:
            return "Create encrypted links on your own storage and revoke them anytime."
        case .extraClouds:
            return "Connect your Dropbox or Microsoft OneDrive with 1-tap sign-in. Telegram and Google Drive stay free forever."
        case .s3Storage:
            return "Connect your Cloudflare R2, Backblaze B2, AWS S3 or MinIO bucket."
        case .selectiveBackup:
            return "Skip screen recordings or messaging folders, and set quiet hours for uploads."
        case .people:
            return "Find photos of family, friends and pets privately on this \(Device.name)."
        case .metadataEditor:
            return "Fix wrong camera dates and missing locations in Photos and your local library index."
        case .offlineTravel:
            return "Keep your favorite cloud photos cached on this \(Device.name) for flights and areas without signal."
        }
    }

    /// Natural lock phrase that never repeats "Passcode or your passcode" when biometrics aren't enrolled.
    private static var lockMethodPhrase: String {
        let biometry = BiometricGate.biometryTitle
        let secret = Device.isMac ? "Mac password" : "passcode"
        if biometry == "Passcode" {
            return "your \(secret)"
        }
        return "\(biometry) or your \(secret)"
    }
}

/// Lelvo Plus entitlement. Purchases go through the App Store / Mac App Store (StoreKit 2). No Lelvo account server.
/// Product IDs must match App Store Connect (and Config/Lelvo.storekit in Debug).
@MainActor
final class PlusStore: ObservableObject {
    static let shared = PlusStore()

    static let yearlyId = PlusBilling.yearlyId
    static let monthlyId = PlusBilling.monthlyId
    /// Active store SKUs queried from App Store Connect (Yearly + Monthly).
    static let productIds: Set<String> = PlusBilling.productIds

    /// Plus is enabled on `phase2_plus`. Free backup, restore, encryption and Free Up Space never depend on it.
    nonisolated static let offered = true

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
    @Published private(set) var hasBillingIssue = false
    @Published private(set) var products: [Product] = []
    @Published private(set) var productsLoaded = false
    @Published private(set) var productsLoadFailed = false
    @Published private(set) var yearlyTrialEligible = false
    @Published private(set) var yearlyTrialPeriodText: String?
    @Published private(set) var yearlyTrialCtaLabel: String?
    @Published private(set) var busy = false
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    /// Debug / local testing only: unlock without a store purchase. Ignored in Release builds.
    @Published var debugUnlocked: Bool {
        didSet {
            #if DEBUG
            Prefs.defaults.set(debugUnlocked, forKey: Prefs.Key.plusDebugUnlocked)
            refreshEntitlement()
            #endif
        }
    }

    private var updates: Task<Void, Never>?
    private var productsLoadTask: Task<Void, Never>?

    private init() {
        #if DEBUG
        let unlocked = Prefs.defaults.bool(forKey: Prefs.Key.plusDebugUnlocked)
        debugUnlocked = unlocked
        if unlocked {
            isPlus = true
            Self.cachedIsPlus.withLock { $0 = true }
        }
        #else
        debugUnlocked = false
        #endif
        guard Self.offered else { return }
        refreshEntitlement()
        updates = Task.detached(priority: .utility) { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let t) = update {
                    await t.finish()
                    await self?.handleTransactionUpdate()
                }
            }
        }
        Task { await loadProducts() }
    }

    deinit {
        updates?.cancel()
        productsLoadTask?.cancel()
    }

    var yearly: Product? { products.first { $0.id == Self.yearlyId } }
    var monthly: Product? { products.first { $0.id == Self.monthlyId } }

    func product(for id: String) -> Product? {
        products.first { $0.id == id }
    }

    var activePlanLabel: String? {
        #if DEBUG
        let debug = debugUnlocked
        #else
        let debug = false
        #endif
        return PlusBilling.planLabel(productId: activeProductId, debugUnlocked: debug)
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
        return PlusBilling.savingsPercent(yearlyPrice: yearly.price, monthlyPrice: monthly.price)
    }

    func clearMessages() {
        errorMessage = nil
        statusMessage = nil
    }

    func loadProducts() async {
        // Coalesce overlapping loads (launch + paywall appear + retry) instead of racing state flags.
        if let existing = productsLoadTask {
            await existing.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            self.productsLoadFailed = false
            do {
                let loaded = try await Product.products(for: Self.productIds)
                    .sorted { PlusBilling.offerSortOrder($0.id) < PlusBilling.offerSortOrder($1.id) }
                self.products = loaded
                self.productsLoadFailed = loaded.isEmpty
                await self.refreshTrialEligibility()
                // `updateEntitlement()` often finishes on launch before `products` loads; refresh renewal info now.
                await self.refreshRenewalStatus(for: self.activeProductId)
            } catch {
                self.productsLoadFailed = self.products.isEmpty
                AppLog.shared.warn("Plus: couldn't load products (\(error.localizedDescription))")
            }
            self.productsLoaded = true
        }
        productsLoadTask = task
        await task.value
        productsLoadTask = nil
    }

    func purchase(_ product: Product) async {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        statusMessage = nil
        defer { busy = false }
        do {
            let result = try await BiometricGate.withSystemSheet {
                try await product.purchase()
            }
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
        guard !busy else { return }
        busy = true
        errorMessage = nil
        statusMessage = nil
        defer { busy = false }
        do {
            try await BiometricGate.withSystemSheet {
                try await AppStore.sync()
            }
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
        var activeTransactions: [String: Date?] = [:]
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, Self.productIds.contains(t.productID) else { continue }
            if t.revocationDate != nil || t.isUpgraded { continue }
            if let expiration = t.expirationDate, expiration < Date() { continue }
            activeTransactions[t.productID] = t.expirationDate
        }
        let matchedProductId = PlusBilling.resolveActiveProduct(Array(activeTransactions.keys))
        let matchedExpiration = matchedProductId.flatMap { activeTransactions[$0] ?? nil }
        #if DEBUG
        let entitled = matchedProductId != nil || debugUnlocked
        #else
        let entitled = matchedProductId != nil
        #endif
        activeProductId = matchedProductId
        expirationDate = matchedExpiration
        isPlus = entitled
        await refreshRenewalStatus(for: matchedProductId)
    }

    private func handleTransactionUpdate() async {
        await updateEntitlement()
        await refreshTrialEligibility()
    }

    private func refreshTrialEligibility() async {
        guard let yearly, let subscription = yearly.subscription, let intro = subscription.introductoryOffer,
              intro.paymentMode == .freeTrial else {
            yearlyTrialEligible = false
            yearlyTrialPeriodText = nil
            yearlyTrialCtaLabel = nil
            return
        }
        yearlyTrialEligible = await subscription.isEligibleForIntroOffer
        let unit = Self.billingUnit(intro.period.unit)
        yearlyTrialPeriodText = PlusBilling.trialDurationText(unit: unit, value: intro.period.value)
        yearlyTrialCtaLabel = PlusBilling.trialCtaLabel(unit: unit, value: intro.period.value)
    }

    private func refreshRenewalStatus(for productId: String?) async {
        guard let productId,
              let product = products.first(where: { $0.id == productId }),
              let statuses = try? await product.subscription?.status else {
            willAutoRenew = nil
            hasBillingIssue = false
            return
        }
        for status in statuses where status.state == .subscribed || status.state == .inGracePeriod || status.state == .inBillingRetryPeriod {
            let issue = status.state == .inGracePeriod || status.state == .inBillingRetryPeriod
            if case .verified(let renewal) = status.renewalInfo {
                willAutoRenew = renewal.willAutoRenew
                hasBillingIssue = issue || renewal.expirationReason == .billingError
                return
            }
            willAutoRenew = nil
            hasBillingIssue = issue
            return
        }
        willAutoRenew = nil
        hasBillingIssue = false
    }

    private static func billingUnit(_ unit: Product.SubscriptionPeriod.Unit) -> PlusBilling.TrialUnit {
        switch unit {
        case .day: return .day
        case .week: return .week
        case .month: return .month
        case .year: return .year
        @unknown default: return .day
        }
    }

    private func check(_ result: VerificationResult<Transaction>) throws -> Transaction {
        switch result {
        case .unverified(_, let error): throw error
        case .verified(let t): return t
        }
    }
}
