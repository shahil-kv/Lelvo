import Foundation

/// Pure cross-platform rules for Lelvo Plus SKUs, savings math, trial copy, and entitlement precedence.
/// Kept in `LelvoCore` so StoreKit and Play Billing share identical behavior and unit-test coverage.
public enum PlusBilling: Sendable {
    public static let yearlyId = "lelvo_plus_yearly"
    public static let monthlyId = "lelvo_plus_monthly"
    public static let productIds: Set<String> = [yearlyId, monthlyId]

    public enum TrialUnit: Sendable, Equatable {
        case day, week, month, year
    }

    public static func offerSortOrder(_ productId: String) -> Int {
        switch productId {
        case yearlyId: return 0
        case monthlyId: return 1
        default: return 2
        }
    }

    /// Prefers Yearly over Monthly if multiple active entitlements are present; ignores unknown IDs.
    public static func resolveActiveProduct(_ productIds: [String]) -> String? {
        let valid = productIds.filter { self.productIds.contains($0) }
        if valid.contains(yearlyId) { return yearlyId }
        if valid.contains(monthlyId) { return monthlyId }
        return nil
    }

    public static func planLabel(productId: String?, debugUnlocked: Bool) -> String? {
        switch productId {
        case yearlyId: return "Yearly"
        case monthlyId: return "Monthly"
        default: return debugUnlocked ? "Debug" : nil
        }
    }

    /// Dynamic percentage saved by choosing Yearly over 12 Monthly payments (rounded, only when >= 5%).
    public static func savingsPercent(yearlyPrice: Decimal, monthlyPrice: Decimal) -> Int? {
        let annualMonthly = monthlyPrice * Decimal(12)
        guard annualMonthly > 0, yearlyPrice > 0, yearlyPrice < annualMonthly else { return nil }
        let ratio = NSDecimalNumber(decimal: yearlyPrice).doubleValue / NSDecimalNumber(decimal: annualMonthly).doubleValue
        let pct = Int(((1.0 - ratio) * 100.0).rounded())
        return pct >= 5 ? pct : nil
    }

    /// Noun phrase for subtitles & billing disclosures (e.g. "7 days", "1 month").
    public static func trialDurationText(unit: TrialUnit, value: Int) -> String? {
        guard value > 0 else { return nil }
        switch unit {
        case .day:
            return value == 1 ? "1 day" : "\(value) days"
        case .week:
            let days = value * 7
            return "\(days) days"
        case .month:
            return value == 1 ? "1 month" : "\(value) months"
        case .year:
            return value == 1 ? "1 year" : "\(value) years"
        }
    }

    /// Hyphenated modifier for CTA labels ("Start 7-day free trial", "Start 1-month free trial").
    public static func trialCtaLabel(unit: TrialUnit, value: Int) -> String? {
        guard value > 0 else { return nil }
        switch unit {
        case .day:
            return "\(value)-day"
        case .week:
            return "\(value * 7)-day"
        case .month:
            return "\(value)-month"
        case .year:
            return "\(value)-year"
        }
    }

    /// Keeps the current selection when available (or before products load); otherwise picks the first available SKU
    /// in canonical order so the UI never displays one plan selected while purchasing another.
    public static func reconciledSelection(current: String, availableIds: [String]) -> String {
        guard !availableIds.isEmpty else { return current }
        if availableIds.contains(current) { return current }
        return availableIds.min { offerSortOrder($0) < offerSortOrder($1) } ?? current
    }
}

/// Controls which Lelvo Plus features ship in the current release (AGENTS.md Rule 8).
/// All Plus features stay built, tested, and ready in the repository; each release flips the next wave's
/// flag(s) to `true` so every build shows only what works and is advertised for that version.
public enum PlusReleaseFlags: Sendable {
    public static let lockedFolder = true
    public static let freeUpSpace = true
    public static let multipleLibraries = true
    public static let multiCopy = true
    public static let s3Storage = true
    public static let webdavStorage = true
    public static let encryptedSharing = false
    public static let smartSearch = false
    public static let smartCleanup = false
    public static let people = false
    public static let memoriesThemes = false
    public static let macSecondCopy = false
    public static let selectiveBackup = false
    public static let offlineTravelAndInsights = false
    public static let metadataEditor = false
    public static let recoveryKeyDrill = false

    /// True when Wave 1 Plus features (Free Up Space, Second Cloud Copy, Locked Folder & App Lock, Multiple Libraries)
    /// are the only active Plus features in this release.
    public static var isWave1Launch: Bool {
        lockedFolder && freeUpSpace && multipleLibraries && multiCopy
            && !s3Storage && !encryptedSharing
            && !smartSearch && !smartCleanup && !people && !memoriesThemes
            && !macSecondCopy && !selectiveBackup && !offlineTravelAndInsights
            && !metadataEditor && !recoveryKeyDrill
    }
}
