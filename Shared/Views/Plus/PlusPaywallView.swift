import LelvoCore
import StoreKit
import SwiftUI

/// Lelvo Plus paywall and active-subscription screen for iOS and macOS.
struct PlusPaywallView: View {
    var context: PlusFeature? = nil
    var isModal: Bool = true

    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedPlanId: String = PlusStore.yearlyId
    @State private var showRedeem = false
    @State private var showManageSubscriptions = false
    @State private var showWhyPaid = false

    var body: some View {
        Group {
            if isModal {
                paywallScaffold
                    #if os(macOS)
                    .frame(minWidth: 460, idealWidth: 480, minHeight: 560, idealHeight: 620)
                    #endif
            } else {
                paywallScaffold
                    .navigationTitle("Lelvo Plus")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            }
        }
        .interactiveDismissDisabled(isModal && plus.busy)
        .sheet(isPresented: $showWhyPaid) {
            WhyPlusIsPaidSheet()
        }
        #if os(iOS)
        .offerCodeRedemption(isPresented: $showRedeem) { result in
            if case .failure(let error) = result {
                AppLog.shared.warn("Plus: offer code redemption failed (\(error.localizedDescription))")
            }
            Task { await plus.updateEntitlement() }
        }
        .manageSubscriptionsSheet(isPresented: $showManageSubscriptions)
        #endif
        .onChange(of: plus.isPlus) { wasPlus, nowPlus in
            guard !wasPlus && nowPlus else { return }
            Haptics.success()
            if isModal { dismiss() }
        }
        .onChange(of: plus.products.map(\.id)) { _, ids in
            selectedPlanId = PlusBilling.reconciledSelection(current: selectedPlanId, availableIds: ids)
        }
        .task {
            plus.clearMessages()
            await plus.loadProducts()
            await plus.updateEntitlement()
            selectedPlanId = PlusBilling.reconciledSelection(
                current: selectedPlanId,
                availableIds: plus.products.map(\.id)
            )
        }
    }

    private var paywallScaffold: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroSection

                if plus.isPlus {
                    activePlanCard
                }

                benefitsSection

                if !plus.isPlus {
                    plansList
                }

                if let err = plus.errorMessage {
                    statusBanner(err, symbol: "exclamationmark.triangle.fill", tint: DS.ColorToken.destructive)
                } else if let status = plus.statusMessage {
                    statusBanner(status, symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                } else if !plus.isPlus && plus.productsLoadFailed {
                    statusBanner(
                        "Couldn't load prices from the App Store. Check your connection and try again.",
                        symbol: "wifi.exclamationmark",
                        tint: DS.ColorToken.attention
                    )
                }

                quietFooter

                #if DEBUG
                if !ProcessInfo.processInfo.arguments.contains("-hideDebugPlusToggle") {
                    SurfaceCard(padding: DS.Spacing.sm, radius: DS.Radius.md) {
                        Toggle(isOn: $plus.debugUnlocked) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Debug: unlock Plus")
                                    .font(.subheadline.weight(.medium))
                                Text("Local testing toggle (removed in Release builds).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                #endif
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.top, isModal ? DS.Spacing.sm : DS.Spacing.lg)
            .padding(.bottom, DS.Spacing.xxl)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .background(Color(.systemBackground).ignoresSafeArea())
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !plus.isPlus {
                stickyBottomBar
            }
        }
    }

    // MARK: - Hero

    private var heroSection: some View {
        VStack(spacing: DS.Spacing.sm) {
            if isModal {
                HStack {
                    Button {
                        Haptics.selection()
                        showWhyPaid = true
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(DS.ColorToken.surfaceSubtle, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Why Lelvo Plus is paid")
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(DS.ColorToken.surfaceSubtle, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(plus.busy)
                    .accessibilityLabel("Close")
                }
                .padding(.trailing, -7)
                .padding(.bottom, -18)
            }

            // Always use the rich dark-indigo brand gradient behind the white mark so contrast stays high in dark mode too.
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Brand.gradient)
                    .frame(width: 44, height: 44)
                LelvoMark()
                    .fill(.white)
                    .aspectRatio(LelvoMark.aspectRatio, contentMode: .fit)
                    .frame(width: 27)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.14 : 0), lineWidth: 0.75)
            )
            .accessibilityHidden(true)

            HStack(spacing: 6) {
                Text("Lelvo")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                PlusBadge()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Lelvo Plus")

            Text(heroTitle)
                .font(.title2.weight(.bold))
                .tracking(-0.3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(heroSubtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Spacing.xs)
        }
    }

    private var heroTitle: String {
        if plus.isPlus { return "You have Lelvo Plus" }
        if PlusReleaseFlags.isWave1Launch {
            return context?.headline ?? "Extra privacy and control for your library"
        }
        return context?.headline ?? "Extra safety and tools for your library"
    }

    private var heroSubtitle: String {
        if plus.isPlus {
            return PlusReleaseFlags.isWave1Launch
                ? "Second Cloud Copy, Free Up Space, Locked Folder, App Lock and Multiple Libraries are active on this \(Device.name)."
                : "All Plus tools are active on this \(Device.name)."
        }
        if PlusReleaseFlags.isWave1Launch {
            return context?.subtitle ?? "Backup, restore and encryption are always free. Plus adds Second Cloud Copy, Free Up Space, Locked Folder, App Lock and Multiple Libraries."
        }
        return context?.subtitle ?? "Backup, restore and encryption are always free. Plus adds extra copies, privacy tools and smarter search."
    }

    // MARK: - Active Subscription Card

    private var activePlanCard: some View {
        SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: plus.hasBillingIssue ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(plus.hasBillingIssue ? DS.ColorToken.attention : DS.ColorToken.verified)
                    VStack(alignment: .leading, spacing: 2) {
                        let label = plus.activePlanLabel.map { "Lelvo Plus · \($0)" } ?? "Lelvo Plus"
                        Text(label).font(.headline)
                        Text(activePlanDetail)
                            .font(.caption)
                            .foregroundStyle(plus.hasBillingIssue ? DS.ColorToken.attention : .secondary)
                    }
                    Spacer(minLength: 0)
                }

                if plus.activeProductId != nil {
                    Divider()
                    #if os(iOS)
                    Button {
                        showManageSubscriptions = true
                    } label: {
                        HStack {
                            Text(plus.hasBillingIssue ? "Update payment in App Store" : "Manage subscription")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(DS.ColorToken.brand)
                    #else
                    Link(destination: PlusStore.manageSubscriptionsURL) {
                        HStack {
                            Text(plus.hasBillingIssue ? "Update payment in App Store" : "Manage subscription")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .foregroundStyle(DS.ColorToken.brand)
                    #endif
                }
            }
        }
    }

    private var activePlanDetail: String {
        if plus.hasBillingIssue {
            return "Payment issue. Update your payment method so Plus stays active."
        }
        guard let exp = plus.expirationDate else {
            #if DEBUG
            if plus.debugUnlocked { return "Unlocked locally for testing." }
            #endif
            return "Active on this Apple Account."
        }
        let dateText = exp.formatted(date: .abbreviated, time: .omitted)
        switch plus.willAutoRenew {
        case true: return "Renews \(dateText)"
        case false: return "Ends \(dateText) · Won't renew"
        case nil: return "Active through \(dateText)"
        }
    }

    // MARK: - Included Benefits

    private struct BenefitRow: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
        let highlight: Bool
    }

    private var benefitRows: [BenefitRow] {
        let biometry = BiometricGate.biometryTitle
        let secret = Device.isMac ? "Mac password" : "passcode"
        let lockPhrase = biometry == "Passcode" ? "your \(secret)" : "\(biometry) or your \(secret)"

        var rows: [BenefitRow] = []
        if PlusReleaseFlags.multiCopy {
            rows.append(BenefitRow(
                id: "multi-copy",
                symbol: "checkmark.shield.fill",
                title: "Second cloud copy",
                detail: "Back up to two providers, verify every part and repair missing files",
                highlight: !plus.isPlus && context == .multiCopy
            ))
        }
        if PlusReleaseFlags.s3Storage || PlusReleaseFlags.webdavStorage {
            rows.append(BenefitRow(
                id: "byo-clouds",
                symbol: "icloud.and.arrow.up.fill",
                title: "More clouds & your own server",
                detail: "Connect Dropbox, OneDrive, Cloudflare R2, Backblaze B2, S3 or WebDAV",
                highlight: !plus.isPlus && (context == .extraClouds || context == .s3Storage)
            ))
        }
        if PlusReleaseFlags.freeUpSpace {
            rows.append(BenefitRow(
                id: "free-up-space",
                symbol: "internaldrive.fill",
                title: "Free up space",
                detail: "Verify backed-up photos and reclaim storage on this \(Device.name) in one tap",
                highlight: !plus.isPlus && context == .freeUpSpace
            ))
        }
        if PlusReleaseFlags.lockedFolder {
            rows.append(BenefitRow(
                id: "locked-folder",
                symbol: "lock.fill",
                title: "Locked Folder & App Lock",
                detail: "Hide private photos behind \(lockPhrase), synced encrypted across devices",
                highlight: !plus.isPlus && context == .lockedFolder
            ))
        }
        if PlusReleaseFlags.multipleLibraries {
            rows.append(BenefitRow(
                id: "multiple-libraries",
                symbol: "photo.stack.fill",
                title: "Multiple libraries",
                detail: "Keep personal, work or family libraries separate and switch anytime",
                highlight: !plus.isPlus && context == .multipleLibraries
            ))
        }
        if PlusReleaseFlags.smartSearch {
            rows.append(BenefitRow(
                id: "smart-search",
                symbol: PlusFeature.smartSearch.symbol,
                title: PlusFeature.smartSearch.benefitTitle,
                detail: PlusFeature.smartSearch.benefitDetail,
                highlight: !plus.isPlus && context == .smartSearch
            ))
        }
        if PlusReleaseFlags.smartCleanup {
            rows.append(BenefitRow(
                id: "smart-cleanup",
                symbol: PlusFeature.smartCleanup.symbol,
                title: PlusFeature.smartCleanup.benefitTitle,
                detail: PlusFeature.smartCleanup.benefitDetail,
                highlight: !plus.isPlus && context == .smartCleanup
            ))
        }
        if PlusReleaseFlags.people {
            rows.append(BenefitRow(
                id: "people",
                symbol: PlusFeature.people.symbol,
                title: PlusFeature.people.benefitTitle,
                detail: PlusFeature.people.benefitDetail,
                highlight: !plus.isPlus && context == .people
            ))
        }

        // Bring the contextual trigger feature to the top so the paywall answers what the user tapped.
        if let ctxIndex = rows.firstIndex(where: \.highlight), ctxIndex > 0 {
            let item = rows.remove(at: ctxIndex)
            rows.insert(item, at: 0)
        }
        return rows
    }

    private var benefitsSection: some View {
        let rows = benefitRows
        return VStack(alignment: .leading, spacing: 8) {
            if plus.isPlus {
                Text("Included in your plan")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: row.symbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(DS.ColorToken.brand)
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(row.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if plus.isPlus {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DS.ColorToken.verified)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)

                    if index < rows.count - 1 {
                        Divider()
                            .padding(.leading, 50)
                    }
                }
            }
            .background(DS.ColorToken.surface, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
            )
        }
    }

    // MARK: - Plan Selector (Yearly + Monthly)

    /// Never substitutes a different SKU than the selected plan.
    private var selectedProduct: Product? {
        plus.product(for: selectedPlanId)
    }

    private func isPlanAvailable(_ id: String) -> Bool {
        if plus.product(for: id) != nil { return true }
        // Before products load or when offline/failed, keep rows selectable while showing placeholders.
        if !plus.productsLoaded || plus.products.isEmpty { return true }
        return false
    }

    private var yearlySubtitle: String {
        if !isPlanAvailable(PlusStore.yearlyId) { return "Currently unavailable" }
        let perMonth: String? = plus.yearly.map {
            ($0.price / Decimal(12)).formatted($0.priceFormatStyle)
        }
        if plus.yearlyTrialEligible, let trial = plus.yearlyTrialPeriodText {
            if let perMonth {
                return "\(trial) free, then \(perMonth)/mo"
            }
            return "\(trial) free trial"
        }
        if let perMonth {
            return "\(perMonth)/mo, billed yearly"
        }
        return "Billed yearly"
    }

    private var monthlySubtitle: String {
        isPlanAvailable(PlusStore.monthlyId) ? "Billed monthly" : "Currently unavailable"
    }

    private var plansList: some View {
        VStack(spacing: 10) {
            planRow(
                id: PlusStore.yearlyId,
                title: "Yearly",
                badge: plus.yearlySavingsPercent.map { "Save \($0)%" },
                subtitle: yearlySubtitle,
                price: priceText(for: plus.yearly, id: PlusStore.yearlyId, debugFallback: "$19.99"),
                unit: "/year"
            )
            planRow(
                id: PlusStore.monthlyId,
                title: "Monthly",
                badge: nil,
                subtitle: monthlySubtitle,
                price: priceText(for: plus.monthly, id: PlusStore.monthlyId, debugFallback: "$2.99"),
                unit: "/mo"
            )
        }
    }

    private func planRow(
        id: String,
        title: String,
        badge: String?,
        subtitle: String,
        price: String,
        unit: String
    ) -> some View {
        let available = isPlanAvailable(id)
        let selected = selectedPlanId == id && available
        return Button {
            guard available, selectedPlanId != id else { return }
            Haptics.selection()
            withAnimation(Motion.adaptive(Motion.tap, reduceMotion: reduceMotion)) {
                selectedPlanId = id
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(selected ? DS.ColorToken.brand : Color.secondary.opacity(0.35))
                    .contentTransition(.symbolEffect(.replace))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(available ? .primary : .secondary)
                            .lineLimit(1)
                        if let badge, available {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DS.ColorToken.brand)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DS.ColorToken.brand.opacity(0.14), in: Capsule())
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 0) {
                    Text(price)
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(available ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if available {
                        Text(unit)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .layoutPriority(1)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
            .background(
                selected ? DS.ColorToken.brandSoft : DS.ColorToken.surface,
                in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                    .strokeBorder(
                        selected ? DS.ColorToken.brand : DS.ColorToken.hairline,
                        lineWidth: selected ? 1.75 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
            .opacity(available ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func priceText(for product: Product?, id: String, debugFallback: String) -> String {
        if let product { return product.displayPrice }
        if !isPlanAvailable(id) { return "—" }
        #if DEBUG
        return plus.productsLoaded ? debugFallback : "…"
        #else
        return plus.productsLoadFailed ? "—" : "…"
        #endif
    }

    // MARK: - Quiet Footer

    private var quietFooter: some View {
        VStack(spacing: DS.Spacing.sm) {
            Text("If Plus ends, your photos, extra libraries and private folder always stay viewable and exportable.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DS.Spacing.sm)

            HStack(spacing: DS.Spacing.md) {
                Button("Restore purchases") {
                    Task { await plus.restore() }
                }
                .disabled(plus.busy)

                Text("·").foregroundStyle(.tertiary)

                #if os(iOS)
                Button("Redeem code") { showRedeem = true }
                    .disabled(plus.busy)
                #else
                Link("Redeem code", destination: PlusStore.macRedeemCodeURL)
                #endif
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button("Why Plus is paid") {
                    Haptics.selection()
                    showWhyPaid = true
                }
                Text("·").foregroundStyle(.tertiary)
                Link("Terms of use", destination: AppLinks.termsOfUse)
                Text("·").foregroundStyle(.tertiary)
                Link("Privacy policy", destination: AppLinks.privacyPolicy)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.top, DS.Spacing.xs)
    }

    // MARK: - Sticky Bottom CTA

    /// High-contrast violet fill for white CTA text in both light and dark modes (WCAG AA).
    private var ctaFillColor: Color { DS.ColorToken.brandFill }

    private var ctaDisabled: Bool {
        if plus.busy { return true }
        if !plus.productsLoaded && selectedProduct == nil { return true }
        // Allow retry when store load failed and nothing loaded.
        if plus.productsLoadFailed && plus.products.isEmpty { return false }
        return selectedProduct == nil
    }

    private var stickyBottomBar: some View {
        VStack(spacing: 8) {
            Button {
                if let product = selectedProduct {
                    Task { await plus.purchase(product) }
                } else {
                    Task { await plus.loadProducts() }
                }
            } label: {
                HStack(spacing: 8) {
                    if plus.busy {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(ctaTitle)
                        .font(.headline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
                .foregroundStyle(.white)
                .background(
                    ctaDisabled ? ctaFillColor.opacity(0.55) : ctaFillColor,
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(ctaDisabled)

            Text(ctaFootnote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var cancelLocation: String {
        Device.isMac ? "App Store" : "Settings"
    }

    private var ctaTitle: String {
        if plus.busy { return "Working…" }
        if !plus.productsLoaded && selectedProduct == nil { return "Loading prices…" }
        if plus.productsLoadFailed && plus.products.isEmpty { return "Try again" }
        switch selectedPlanId {
        case PlusStore.yearlyId:
            if plus.yearlyTrialEligible, let trial = plus.yearlyTrialCtaLabel {
                return "Start \(trial) free trial"
            }
            return "Continue with Yearly"
        case PlusStore.monthlyId:
            return "Continue with Monthly"
        default:
            return "Continue"
        }
    }

    private var ctaFootnote: String {
        if plus.productsLoadFailed && plus.products.isEmpty {
            return "Prices load from the App Store when you're online."
        }
        switch selectedPlanId {
        case PlusStore.yearlyId:
            let p = priceText(for: plus.yearly, id: PlusStore.yearlyId, debugFallback: "$19.99")
            if plus.yearlyTrialEligible, let trial = plus.yearlyTrialPeriodText {
                return "\(trial) free, then \(p)/year.\nRenews automatically. Cancel anytime in \(cancelLocation)."
            }
            return "\(p)/year · Renews automatically.\nCancel anytime in \(cancelLocation)."
        case PlusStore.monthlyId:
            let p = priceText(for: plus.monthly, id: PlusStore.monthlyId, debugFallback: "$2.99")
            return "\(p)/month · Renews automatically.\nCancel anytime in \(cancelLocation)."
        default:
            return "Cancel anytime in \(cancelLocation)."
        }
    }

    private func statusBanner(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: DS.Spacing.xs) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(DS.Spacing.sm)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
    }
}

/// Transparent, human indie-developer note explaining why core backup stays free and why Plus features
/// (extra clouds, Second Copy, Locked Folder, Smart Cleanup) are paid to keep Lelvo maintainable long-term.
struct WhyPlusIsPaidSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "heart.text.square.fill")
                            .font(.system(size: 36, weight: .medium))
                            .foregroundStyle(DS.ColorToken.brand)
                            .symbolRenderingMode(.hierarchical)
                            .accessibilityHidden(true)
                        Text("Why Lelvo Plus is paid")
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text("A short note on how Lelvo stays independent, private, and maintained.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }

                Section("Included free") {
                    whyRow(
                        symbol: "lock.shield",
                        title: "Core backup stays free",
                        detail: "Backing up your library to Telegram or Google Drive with full end-to-end encryption, fast playback, and full restore is free. No ads, no tracking, and no Lelvo servers."
                    )
                }

                Section("Why Plus exists") {
                    whyRow(
                        symbol: "wrench.and.screwdriver",
                        title: "Ongoing engineering and support",
                        detail: "Features like Second Copy, bringing your own cloud or server (Dropbox, OneDrive, S3, WebDAV), Locked Folder, and privacy-first on-device AI/ML tools take continuous development and testing across iOS, macOS, and Android as OS and cloud APIs evolve."
                    )
                    whyRow(
                        symbol: "hand.raised",
                        title: "Built to last long-term",
                        detail: "Because Lelvo never runs ads or sells data, Plus subscriptions directly fund long-term maintenance, bug fixes, and support so your photo backup stays dependable for years. Thank you for understanding."
                    )
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("About Lelvo Plus")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(.systemGroupedBackground))
        #else
        .frame(minWidth: 420, idealWidth: 460, minHeight: 420, idealHeight: 480)
        #endif
    }

    private func whyRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(DS.ColorToken.brand)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
