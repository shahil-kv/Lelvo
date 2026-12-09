import SwiftUI
import StoreKit

/// Contextual or general Lelvo Plus paywall built on Lelvo's design system (`DS`, `Brand`, `LelvoMark`).
/// StoreKit 2 handles purchases, restores and offer-code redemption.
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
                NavigationStack {
                    paywallContent
                        #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close", role: .cancel) { dismiss() }
                            }
                        }
                }
            } else {
                paywallContent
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

    private var paywallContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                heroSection

                featuresCard

                if let err = plus.errorMessage {
                    statusBanner(err, symbol: "exclamationmark.triangle.fill", tint: DS.ColorToken.destructive)
                } else if let status = plus.statusMessage {
                    statusBanner(status, symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                }

                if !plus.isPlus {
                    planSelectionSection
                }

                secondaryActionsRow

                trustPromiseCard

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
            .padding(DS.Spacing.lg)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        #endif
    }

    // MARK: - Hero

    private var heroSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        .fill(Brand.gradient(for: colorScheme))
                        .frame(width: 48, height: 48)
                    LelvoMark()
                        .fill(.white)
                        .aspectRatio(LelvoMark.aspectRatio, contentMode: .fit)
                        .frame(width: 30)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("Lelvo Plus")
                            .font(.title2.weight(.bold))
                        PlusBadge()
                    }
                    if plus.isPlus {
                        let label = plus.activePlanLabel.map { "Active · \($0)" } ?? "Active"
                        StatusPill(text: label, symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                    } else {
                        Text("Extra safety and tools on top of free backup")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            if let context {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    Text(context.headline)
                        .font(.headline)
                    Text(context.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, DS.Spacing.xxs)
            }
        }
    }

    // MARK: - Features

    private var featuresCard: some View {
        SurfaceCard(padding: 0, radius: DS.Radius.lg) {
            VStack(spacing: 0) {
                featureRow("doc.on.doc.fill", "Multi-copy backup", "Keep verified copies on two clouds with auto-repair", highlighted: context == .multiCopy)
                rowDivider
                featureRow("rectangle.stack.fill", "Multiple libraries", "Separate Personal, Work and Family libraries", highlighted: context == .multipleLibraries)
                rowDivider
                featureRow("lock.fill", "Locked folder", "Hide private photos behind Face ID or your passcode", highlighted: context == .lockedFolder)
                rowDivider
                featureRow("wand.and.stars", "Smart cleanup", "Review bursts, blurry shots, screenshots and large videos", highlighted: context == .smartCleanup)
                rowDivider
                featureRow("sparkle.magnifyingglass", "Smart search", "Find text inside receipts, screenshots and scenes", highlighted: context == .smartSearch)
                rowDivider
                featureRow("sparkles", "Memories themes", "Automatic stories for pets, beaches, food and trips", highlighted: context == .memoriesThemes)
                #if os(macOS)
                rowDivider
                featureRow("externaldrive.badge.checkmark", "Folder backup", "Mirror your library onto a local drive you own", highlighted: context == .folderBackup)
                #endif
            }
        }
    }

    private var rowDivider: some View {
        Divider()
            .padding(.leading, 56)
    }

    private func featureRow(_ symbol: String, _ title: String, _ subtitle: String, highlighted: Bool = false) -> some View {
        HStack(alignment: .center, spacing: DS.Spacing.sm) {
            ZStack {
                RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                    .fill(highlighted ? DS.ColorToken.brand : DS.ColorToken.brandSoft)
                    .frame(width: 32, height: 32)
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(highlighted ? Color.white : DS.ColorToken.brand)
            }
            .accessibilityHidden(true)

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
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
        .background(highlighted ? DS.ColorToken.brandSoft : Color.clear)
    }

    // MARK: - Plan Cards & Primary CTA

    private var selectedProduct: Product? {
        switch selectedPlanId {
        case PlusStore.yearlyId: return plus.yearly ?? plus.products.first
        case PlusStore.monthlyId: return plus.monthly ?? plus.products.first
        case PlusStore.lifetimeId: return plus.lifetime ?? plus.products.first
        default: return plus.yearly ?? plus.products.first
        }
    }

    private var planSelectionSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            SectionHeading(title: "Choose a plan")

            VStack(spacing: DS.Spacing.xs) {
                planCard(
                    id: PlusStore.yearlyId,
                    title: "Yearly",
                    badge: "7-day free trial",
                    subtitle: "Best value · Billed yearly",
                    price: displayPrice(for: plus.yearly, suffix: "/yr", debugFallback: "$19.99/yr")
                )
                planCard(
                    id: PlusStore.monthlyId,
                    title: "Monthly",
                    badge: nil,
                    subtitle: "Flexible monthly billing",
                    price: displayPrice(for: plus.monthly, suffix: "/mo", debugFallback: "$2.99/mo")
                )
                planCard(
                    id: PlusStore.lifetimeId,
                    title: "Founding lifetime",
                    badge: "One-time",
                    subtitle: "Pay once, keep Plus forever",
                    price: displayPrice(for: plus.lifetime, suffix: "", debugFallback: "$49.00")
                )
            }

            if plus.productsLoaded && selectedProduct == nil {
                Button {
                    Task { await plus.loadProducts() }
                } label: {
                    Text("App Store prices unavailable · Tap to retry")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                }
                .buttonStyle(.bordered)
                .padding(.top, DS.Spacing.xxs)
            } else {
                Button {
                    guard let product = selectedProduct else { return }
                    Task {
                        await plus.purchase(product)
                        if plus.isPlus && isModal { dismiss() }
                    }
                } label: {
                    HStack(spacing: DS.Spacing.xs) {
                        if plus.busy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text(primaryCtaTitle)
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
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
                .padding(.top, DS.Spacing.xxs)
            }

            if let caption = primaryCtaCaption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private func displayPrice(for product: Product?, suffix: String, debugFallback: String) -> String {
        if let product { return "\(product.displayPrice)\(suffix)" }
        #if DEBUG
        return plus.productsLoaded ? debugFallback : "…"
        #else
        return "…"
        #endif
    }

    private var primaryCtaTitle: String {
        if plus.busy { return "Working…" }
        guard selectedProduct != nil else { return "Loading prices…" }
        switch selectedPlanId {
        case PlusStore.yearlyId: return "Start 7-day free trial"
        case PlusStore.monthlyId: return "Continue with Monthly"
        case PlusStore.lifetimeId: return "Unlock Founding Lifetime"
        default: return "Continue"
        }
    }

    private var primaryCtaCaption: String? {
        switch selectedPlanId {
        case PlusStore.yearlyId:
            guard let yearly = plus.yearly else { return nil }
            return "Then \(yearly.displayPrice)/year. Cancel anytime in Settings."
        case PlusStore.monthlyId:
            guard let monthly = plus.monthly else { return nil }
            return "\(monthly.displayPrice)/month. Cancel anytime in Settings."
        case PlusStore.lifetimeId:
            guard let life = plus.lifetime else { return nil }
            return "One-time purchase of \(life.displayPrice). No recurring charges."
        default:
            return nil
        }
    }

    private func planCard(id: String, title: String, badge: String?, subtitle: String, price: String) -> some View {
        let selected = selectedPlanId == id
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedPlanId = id
            }
        } label: {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? DS.ColorToken.brand : Color.secondary.opacity(0.45))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DS.ColorToken.brand)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(DS.ColorToken.brandSoft, in: Capsule())
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Text(price)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(
                selected ? DS.ColorToken.brandSoft : DS.ColorToken.surface,
                in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .strokeBorder(
                        selected ? DS.ColorToken.brand : DS.ColorToken.hairline,
                        lineWidth: selected ? 1.5 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: - Secondary Actions & Trust Footer

    private var secondaryActionsRow: some View {
        HStack(spacing: DS.Spacing.lg) {
            Spacer(minLength: 0)
            Button("Restore purchases") {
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
            Button("Redeem code") { showRedeem = true }
                .disabled(plus.busy)
            #else
            Link("Redeem code", destination: URL(string: "macappstores://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/freeProductCodeWizard")!)
            #endif
            Spacer(minLength: 0)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(DS.ColorToken.brand)
    }

    private var trustPromiseCard: some View {
        SurfaceCard(padding: DS.Spacing.sm, radius: DS.Radius.md) {
            HStack(alignment: .top, spacing: DS.Spacing.xs) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.subheadline)
                    .foregroundStyle(DS.ColorToken.verified)
                    .padding(.top, 1)
                Text("Backup, restore, encryption and Free Up Space stay free. If Plus ends, your photos, extra libraries and Locked folder stay viewable and exportable. Cancel anytime in Settings → Apple Account → Subscriptions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
