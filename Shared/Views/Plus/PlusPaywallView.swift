import SwiftUI
import StoreKit

/// Lelvo Plus paywall matching our approved conversion layout with Lelvo's Electric Violet design system
/// (`DS`, `docs/DESIGN.md`), dynamic value pill, 2-column Yearly/Monthly + full-width Lifetime cards,
/// transparent indie note, and sticky bottom CTA bar.
struct PlusPaywallView: View {
    var context: PlusFeature? = nil
    var isModal: Bool = true

    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.dismiss) private var dismiss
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
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                headerSection

                if plus.isPlus {
                    activePlanBanner
                } else {
                    dynamicValuePill
                    plansSection
                    utilityLinksRow
                }

                if let err = plus.errorMessage {
                    statusBanner(err, symbol: "exclamationmark.triangle.fill", tint: DS.ColorToken.destructive)
                } else if let status = plus.statusMessage {
                    statusBanner(status, symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                }

                featuresSection

                indieStoryCard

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
            .padding(.top, isModal ? DS.Spacing.md : DS.Spacing.sm)
            .padding(.bottom, DS.Spacing.xl)
            .frame(maxWidth: 540, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        #endif
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !plus.isPlus {
                stickyBottomBar
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(alignment: .center) {
                HStack(spacing: 7) {
                    Text("Lelvo Plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    PlusBadge()
                }
                Spacer(minLength: 0)
                if isModal {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(DS.ColorToken.surfaceSubtle, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
            }

            Text(context?.headline ?? "Own your photos,\nkeep every extra tool.")
                .font(.title.weight(.bold))
                .tracking(-0.4)
                .fixedSize(horizontal: false, vertical: true)

            if let subtitle = context?.subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var activePlanBanner: some View {
        SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(DS.ColorToken.verified)
                VStack(alignment: .leading, spacing: 3) {
                    let label = plus.activePlanLabel.map { "Lelvo Plus is active · \($0)" } ?? "Lelvo Plus is active"
                    Text(label)
                        .font(.headline)
                    Text("Every Plus tool is unlocked on this \(Device.name).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Dynamic Pill

    private var dynamicPillContent: (symbol: String, text: String) {
        switch selectedPlanId {
        case PlusStore.yearlyId:
            return ("fork.knife", "Price of one good meal a year · funds dev & store fees")
        case PlusStore.monthlyId:
            return ("checkmark.shield.fill", "Independent & ad-free · cancel anytime")
        case PlusStore.lifetimeId:
            return ("sparkles", "Pay once, own Plus forever · backs the roadmap")
        default:
            return ("fork.knife", "Price of one good meal a year · funds dev & store fees")
        }
    }

    private var dynamicValuePill: some View {
        let pill = dynamicPillContent
        return HStack {
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Image(systemName: pill.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DS.ColorToken.brand)
                Text(pill.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(DS.ColorToken.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75))
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .animation(.easeInOut(duration: 0.18), value: selectedPlanId)
    }

    // MARK: - Plan Cards (2-up Yearly/Monthly + Full-Width Lifetime)

    private var selectedProduct: Product? {
        switch selectedPlanId {
        case PlusStore.yearlyId: return plus.yearly ?? plus.products.first
        case PlusStore.monthlyId: return plus.monthly ?? plus.products.first
        case PlusStore.lifetimeId: return plus.lifetime ?? plus.products.first
        default: return plus.yearly ?? plus.products.first
        }
    }

    private var yearlyPerMonthText: String {
        if let yearly = plus.yearly {
            let perMonth = yearly.price / Decimal(12)
            let formatted = perMonth.formatted(yearly.priceFormatStyle)
            return "Only \(formatted)/month"
        }
        #if DEBUG
        return plus.productsLoaded ? "Only $1.67/month" : "Billed yearly"
        #else
        return "Billed yearly"
        #endif
    }

    private var plansSection: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                gridPlanCard(
                    id: PlusStore.yearlyId,
                    name: "Yearly",
                    subtitle: yearlyPerMonthText,
                    price: priceText(for: plus.yearly, debugFallback: "$19.99"),
                    unit: "/year",
                    floatingBadge: "SAVE 44%"
                )
                gridPlanCard(
                    id: PlusStore.monthlyId,
                    name: "Monthly",
                    subtitle: "Flexible, cancel anytime",
                    price: priceText(for: plus.monthly, debugFallback: "$2.99"),
                    unit: "/mo",
                    floatingBadge: nil
                )
            }
            .padding(.top, 8)

            lifetimeCard
        }
    }

    private func gridPlanCard(
        id: String,
        name: String,
        subtitle: String,
        price: String,
        unit: String,
        floatingBadge: String?
    ) -> some View {
        let selected = selectedPlanId == id
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) { selectedPlanId = id }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    radioIndicator(selected: selected)
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 30, alignment: .topLeading)

                Spacer(minLength: 6)

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(price)
                        .font(.title2.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.primary)
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                    Text(unit)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 14)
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
            .overlay(alignment: .topLeading) {
                if let floatingBadge {
                    Text(floatingBadge)
                        .font(.caption2.weight(.heavy))
                        .tracking(0.4)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DS.ColorToken.brand, in: Capsule())
                        .offset(x: 12, y: -10)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var lifetimeCard: some View {
        let selected = selectedPlanId == PlusStore.lifetimeId
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) { selectedPlanId = PlusStore.lifetimeId }
        } label: {
            HStack(spacing: DS.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Founding Lifetime")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("One-time purchase · No subscription")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(priceText(for: plus.lifetime, debugFallback: "$49"))
                    .font(.title3.weight(.heavy).monospacedDigit())
                    .foregroundStyle(.primary)
                radioIndicator(selected: selected)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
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

    private func radioIndicator(selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(selected ? DS.ColorToken.brand : Color.secondary.opacity(0.4))
    }

    private func priceText(for product: Product?, debugFallback: String) -> String {
        if let product { return product.displayPrice }
        #if DEBUG
        return plus.productsLoaded ? debugFallback : "…"
        #else
        return "…"
        #endif
    }

    // MARK: - Utility Row

    private var utilityLinksRow: some View {
        HStack(spacing: DS.Spacing.md) {
            Spacer(minLength: 0)
            Button("Restore Purchase") {
                Task {
                    await plus.restore()
                    if plus.isPlus && isModal { dismiss() }
                }
            }
            .disabled(plus.busy)

            Text("·")
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)

            #if os(iOS)
            Button("Redeem Code") { showRedeem = true }
                .disabled(plus.busy)
            #else
            Link("Redeem Code", destination: URL(string: "macappstores://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/freeProductCodeWizard")!)
            #endif
            Spacer(minLength: 0)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(DS.ColorToken.brand)
        .padding(.vertical, 2)
    }

    // MARK: - Features & Indie Story

    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text("What’s in Lelvo Plus")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 12) {
                featureRow("Multi-Copy Backup", "Keep verified copies on two clouds with 1-tap repair", highlighted: context == .multiCopy)
                featureRow("Multiple Libraries", "Separate Personal, Work and Family libraries cleanly", highlighted: context == .multipleLibraries)
                featureRow("Locked Folder", "Hide private photos behind Face ID, synced encrypted", highlighted: context == .lockedFolder)
                featureRow("Smart Search", "Find receipts, text and scenes privately on this device", highlighted: context == .smartSearch)
                featureRow("Smart Cleanup", "Similar bursts, screenshots, large videos and blurry shots", highlighted: context == .smartCleanup)
                featureRow("Memories Themes & Folder Backup", "Theme stories plus a decrypted second copy on your drive", highlighted: context == .memoriesThemes || context == .folderBackup)
            }
        }
    }

    private func featureRow(_ title: String, _ subtitle: String, highlighted: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(highlighted ? DS.ColorToken.brand : .primary)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(highlighted ? 10 : 0)
        .background(highlighted ? DS.ColorToken.brandSoft : Color.clear, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
    }

    private var indieStoryCard: some View {
        SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Why Lelvo Plus exists")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Text("Built independently with no ads, no tracking, and no cloud markups. Plus covers Apple & Google developer fees, test devices, and the time to keep core backup, restore, and encryption free.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Sticky Bottom CTA Bar

    private var stickyBottomBar: some View {
        VStack(spacing: 8) {
            if plus.productsLoaded && selectedProduct == nil {
                Button {
                    Task { await plus.loadProducts() }
                } label: {
                    Text("App Store prices unavailable · Tap to retry")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 50)
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    guard let product = selectedProduct else { return }
                    Task {
                        await plus.purchase(product)
                        if plus.isPlus && isModal { dismiss() }
                    }
                } label: {
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            if plus.busy {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            Text(ctaHeadline)
                                .font(.headline.weight(.bold))
                        }
                        if let sub = ctaSubline {
                            Text(sub)
                                .font(.caption.weight(.medium))
                                .opacity(0.9)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .foregroundStyle(.white)
                    .background(
                        (selectedProduct == nil || plus.busy)
                            ? DS.ColorToken.brand.opacity(0.55)
                            : DS.ColorToken.brand,
                        in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(plus.busy || selectedProduct == nil)
            }

            Text(ctaFootnote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var ctaHeadline: String {
        if plus.busy { return "Working…" }
        guard selectedProduct != nil else { return "Loading prices…" }
        switch selectedPlanId {
        case PlusStore.yearlyId: return "Start 7-Day Free Trial"
        case PlusStore.monthlyId: return "Continue with Monthly"
        case PlusStore.lifetimeId: return "Unlock Founding Lifetime"
        default: return "Continue"
        }
    }

    private var ctaSubline: String? {
        switch selectedPlanId {
        case PlusStore.yearlyId:
            let p = priceText(for: plus.yearly, debugFallback: "$19.99")
            return "then \(p) per year"
        case PlusStore.monthlyId:
            let p = priceText(for: plus.monthly, debugFallback: "$2.99")
            return "\(p) per month · cancel anytime"
        case PlusStore.lifetimeId:
            let p = priceText(for: plus.lifetime, debugFallback: "$49")
            return "\(p) one-time · no subscription"
        default:
            return nil
        }
    }

    private var ctaFootnote: String {
        switch selectedPlanId {
        case PlusStore.yearlyId:
            return "✓ No payment today · Photos stay yours even if Plus ends"
        case PlusStore.monthlyId:
            return "✓ Cancel anytime in Settings · Photos stay yours even if Plus ends"
        case PlusStore.lifetimeId:
            return "✓ Pay once, keep forever · Photos stay yours even if Plus ends"
        default:
            return "✓ Photos stay yours even if Plus ends"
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
