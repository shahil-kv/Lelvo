import SwiftUI
import StoreKit

/// Calm, high-trust Lelvo Plus paywall designed with Apple HIG whitespace, Electric Violet brand identity
/// (`DS`, `Brand`, `LelvoMark`), value-first hierarchy, and everyday price anchors.
struct PlusPaywallView: View {
    var context: PlusFeature? = nil
    var isModal: Bool = true

    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedPlanId: String = PlusStore.yearlyId
    @State private var showRedeem = false

    var body: some View {
        Group {
            if isModal {
                paywallScaffold
            } else {
                paywallScaffold
                    .navigationTitle("Lelvo Plus")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            }
        }
        #if os(iOS)
        .offerCodeRedemption(isPresented: $showRedeem) { _ in
            Task {
                await plus.updateEntitlement()
                if plus.isPlus && isModal { dismiss() }
            }
        }
        #endif
        .task { await plus.loadProducts() }
    }

    private var paywallScaffold: some View {
        ScrollView {
            VStack(spacing: DS.Spacing.xl) {
                heroSection

                if plus.isPlus {
                    activePlanBanner
                }

                benefitsList

                if !plus.isPlus {
                    plansList
                }

                if let err = plus.errorMessage {
                    statusBanner(err, symbol: "exclamationmark.triangle.fill", tint: DS.ColorToken.destructive)
                } else if let status = plus.statusMessage {
                    statusBanner(status, symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                }

                quietFooter

                #if DEBUG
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
                    .onChange(of: plus.debugUnlocked) { _, on in
                        if on && isModal { dismiss() }
                    }
                }
                #endif
            }
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.top, isModal ? DS.Spacing.md : DS.Spacing.lg)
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

    // MARK: - Hero (Calm, Centered, Zero Boxes)

    private var heroSection: some View {
        VStack(spacing: DS.Spacing.sm) {
            if isModal {
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(DS.ColorToken.surfaceSubtle, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                .padding(.bottom, -12)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Brand.gradient(for: colorScheme))
                    .frame(width: 52, height: 52)
                LelvoMark()
                    .fill(.white)
                    .aspectRatio(LelvoMark.aspectRatio, contentMode: .fit)
                    .frame(width: 32)
            }
            .accessibilityHidden(true)

            HStack(spacing: 6) {
                Text("Lelvo Plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                PlusBadge()
            }

            Text(heroTitle)
                .font(.title.weight(.bold))
                .tracking(-0.4)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(heroSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Spacing.xs)
        }
    }

    private var heroTitle: String {
        context?.headline ?? "Your photos, twice as safe."
    }

    private var heroSubtitle: String {
        context?.subtitle ?? "Every extra tool — on top of free backup, restore and encryption."
    }

    private var activePlanBanner: some View {
        SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(DS.ColorToken.verified)
                VStack(alignment: .leading, spacing: 2) {
                    let label = plus.activePlanLabel.map { "Lelvo Plus is active · \($0)" } ?? "Lelvo Plus is active"
                    Text(label).font(.headline)
                    Text("All Plus tools are unlocked on this \(Device.name).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Value First (4 Airy Rows, No Boxes)

    private struct BenefitItem: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
        let feature: PlusFeature
    }

    private var orderedBenefits: [BenefitItem] {
        let all: [BenefitItem] = [
            BenefitItem(id: "multiCopy", symbol: "checkmark.shield.fill", title: "Two-cloud backup & repair", detail: "Telegram + Google Drive with 1-tap repair", feature: .multiCopy),
            BenefitItem(id: "locked", symbol: "lock.fill", title: "Locked folder & App Lock", detail: "Hide private photos behind Face ID, synced encrypted", feature: .lockedFolder),
            BenefitItem(id: "search", symbol: "sparkle.magnifyingglass", title: "Smart search & OCR", detail: "Find receipts, text and scenes on your device", feature: .smartSearch),
            BenefitItem(id: "cleanup", symbol: "wand.and.stars", title: "Smart cleanup & libraries", detail: "Bursts, large videos and separate Personal/Work vaults", feature: .smartCleanup),
        ]
        guard let ctx = context, let idx = all.firstIndex(where: { $0.feature == ctx }) else {
            return all
        }
        var reordered = all
        let picked = reordered.remove(at: idx)
        reordered.insert(picked, at: 0)
        return reordered
    }

    private var benefitsList: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(orderedBenefits) { item in
                let isContext = context == item.feature
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isContext ? Color.white : DS.ColorToken.brand)
                        .frame(width: 34, height: 34)
                        .background(
                            isContext ? DS.ColorToken.brand : DS.ColorToken.brandSoft,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Clean 3-Row Plan Selector (Everyday Psychology Anchors)

    private var selectedProduct: Product? {
        switch selectedPlanId {
        case PlusStore.yearlyId: return plus.yearly ?? plus.products.first
        case PlusStore.monthlyId: return plus.monthly ?? plus.products.first
        case PlusStore.lifetimeId: return plus.lifetime ?? plus.products.first
        default: return plus.yearly ?? plus.products.first
        }
    }

    private var yearlyAnchorSubtitle: String {
        if let yearly = plus.yearly {
            let perMonth = (yearly.price / Decimal(12)).formatted(yearly.priceFormatStyle)
            return "Less than a meal a year · \(perMonth)/mo"
        }
        #if DEBUG
        return plus.productsLoaded ? "Less than a meal a year · $1.67/mo" : "Less than a meal a year"
        #else
        return "Less than a meal a year"
        #endif
    }

    private var plansList: some View {
        VStack(spacing: 10) {
            planRow(
                id: PlusStore.yearlyId,
                title: "Yearly",
                badge: "SAVE 44%",
                subtitle: yearlyAnchorSubtitle,
                price: priceText(for: plus.yearly, debugFallback: "$19.99"),
                unit: "/year"
            )
            planRow(
                id: PlusStore.monthlyId,
                title: "Monthly",
                badge: nil,
                subtitle: "Less than a coffee a month",
                price: priceText(for: plus.monthly, debugFallback: "$2.99"),
                unit: "/mo"
            )
            planRow(
                id: PlusStore.lifetimeId,
                title: "Founding Lifetime",
                badge: nil,
                subtitle: "Pay once, yours forever",
                price: priceText(for: plus.lifetime, debugFallback: "$49"),
                unit: "once"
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
        let selected = selectedPlanId == id
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedPlanId = id
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(selected ? DS.ColorToken.brand : Color.secondary.opacity(0.35))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.heavy))
                                .tracking(0.3)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(ctaFillColor, in: Capsule())
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 0) {
                    Text(price)
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(unit)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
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
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func priceText(for product: Product?, debugFallback: String) -> String {
        if let product { return product.displayPrice }
        #if DEBUG
        return plus.productsLoaded ? debugFallback : "…"
        #else
        return "…"
        #endif
    }

    // MARK: - Quiet Footer (Below the Fold)

    private var quietFooter: some View {
        VStack(spacing: DS.Spacing.sm) {
            Text("Independent, private and ad-free. If Plus ends, your photos, extra libraries and Locked folder always stay viewable and exportable.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DS.Spacing.sm)

            HStack(spacing: DS.Spacing.md) {
                Button("Restore purchases") {
                    Task {
                        await plus.restore()
                        if plus.isPlus && isModal { dismiss() }
                    }
                }
                .disabled(plus.busy)

                Text("·").foregroundStyle(.tertiary)

                #if os(iOS)
                Button("Redeem code") { showRedeem = true }
                    .disabled(plus.busy)
                #else
                Link("Redeem code", destination: URL(string: "macappstores://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/freeProductCodeWizard")!)
                #endif
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            HStack(spacing: 12) {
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

    /// Crisp high-contrast Electric Violet fill for white CTA text in both light and dark modes.
    private var ctaFillColor: Color {
        colorScheme == .dark ? Color(red: 0.43, green: 0.24, blue: 1.0) : DS.ColorToken.brand
    }

    private var stickyBottomBar: some View {
        VStack(spacing: 8) {
            Button {
                if let product = selectedProduct {
                    Task {
                        await plus.purchase(product)
                        if plus.isPlus && isModal { dismiss() }
                    }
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
                .frame(minHeight: 52)
                .foregroundStyle(.white)
                .background(
                    plus.busy ? ctaFillColor.opacity(0.6) : ctaFillColor,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(plus.busy)

            Text(ctaFootnote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var ctaTitle: String {
        if plus.busy { return "Working…" }
        if !plus.productsLoaded && selectedProduct == nil { return "Loading prices…" }
        switch selectedPlanId {
        case PlusStore.yearlyId: return "Start 7-Day Free Trial"
        case PlusStore.monthlyId: return "Continue with Monthly"
        case PlusStore.lifetimeId: return "Unlock Founding Lifetime"
        default: return "Continue"
        }
    }

    private var ctaFootnote: String {
        switch selectedPlanId {
        case PlusStore.yearlyId:
            let p = priceText(for: plus.yearly, debugFallback: "$19.99")
            return "No payment today · Then \(p)/year · Cancel anytime"
        case PlusStore.monthlyId:
            let p = priceText(for: plus.monthly, debugFallback: "$2.99")
            return "\(p)/month · Cancel anytime in Settings"
        case PlusStore.lifetimeId:
            let p = priceText(for: plus.lifetime, debugFallback: "$49")
            return "One-time \(p) · No subscription · Keep forever"
        default:
            return "Cancel anytime · Photos stay yours"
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
