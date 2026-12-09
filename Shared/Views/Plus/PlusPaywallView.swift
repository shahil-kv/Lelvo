import SwiftUI
import StoreKit

/// Contextual or general Lelvo Plus paywall. StoreKit 2 handles purchases, restores and offer-code redemption.
struct PlusPaywallView: View {
    var context: PlusFeature? = nil

    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showRedeem = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("Lelvo Plus")
                                .font(.largeTitle.bold())
                            PlusBadge()
                        }
                        if let context {
                            Text(context.headline)
                                .font(.headline)
                            Text(context.subtitle)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Locked folder, Smart search, Smart cleanup and more — on top of free backup and restore.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 8)

                    VStack(alignment: .leading, spacing: 12) {
                        feature("lock.fill", "Locked folder", "Hide photos behind Face ID or your passcode", highlighted: context == .lockedFolder)
                        feature("sparkle.magnifyingglass", "Smart search", "Find by what’s in a photo — text, things and scenes", highlighted: context == .smartSearch)
                        feature("wand.and.stars", "Smart cleanup", "Similar shots, screenshots, large videos and more", highlighted: context == .smartCleanup)
                        feature("sparkles", "Memories themes", "Pets, beaches, food and other theme stories", highlighted: context == .memoriesThemes)
                        #if os(macOS)
                        feature("externaldrive.badge.checkmark", "Folder backup", "Keep a second copy on a drive you own", highlighted: context == .folderBackup)
                        #endif
                    }

                    if let err = plus.errorMessage {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    } else if let status = plus.statusMessage {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }

                    VStack(spacing: 12) {
                        if let yearly = plus.yearly {
                            Button {
                                Task { await plus.purchase(yearly); if plus.isPlus { dismiss() } }
                            } label: {
                                Text(plus.busy ? "Working…" : "Start 7-day free trial, then \(yearly.displayPrice)/year")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(plus.busy)
                        } else {
                            Button("Loading prices…") {}
                                .buttonStyle(.borderedProminent)
                                .disabled(true)
                                .frame(maxWidth: .infinity)
                        }
                        if let monthly = plus.monthly {
                            Button {
                                Task { await plus.purchase(monthly); if plus.isPlus { dismiss() } }
                            } label: {
                                Text("\(monthly.displayPrice)/month")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(plus.busy)
                        }
                        if let life = plus.lifetime {
                            Button {
                                Task { await plus.purchase(life); if plus.isPlus { dismiss() } }
                            } label: {
                                Text("Founding lifetime · \(life.displayPrice)")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(plus.busy)
                        }
                    }

                    VStack(spacing: 8) {
                        Button("Restore purchases") { Task { await plus.restore(); if plus.isPlus { dismiss() } } }
                            .disabled(plus.busy)
                        #if os(iOS)
                        Button("Redeem code") { showRedeem = true }
                            .disabled(plus.busy)
                        #else
                        Link("Redeem code in App Store", destination: URL(string: "macappstores://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/freeProductCodeWizard")!)
                        #endif
                        #if DEBUG
                        Toggle("Debug: unlock Plus", isOn: $plus.debugUnlocked)
                            .onChange(of: plus.debugUnlocked) { _, on in if on { dismiss() } }
                        #endif
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)

                    Text("Backup, restore, encryption and Free Up Space stay free. If Plus ends, your photos and Locked folder stay viewable and exportable. Cancel anytime in Settings → Apple Account → Subscriptions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .cancel) { dismiss() }
                }
            }
            #if os(iOS)
            .offerCodeRedemption(isPresented: $showRedeem) { _ in
                Task { await plus.updateEntitlement(); if plus.isPlus { dismiss() } }
            }
            #endif
            .task { await plus.loadProducts() }
        }
    }

    private func feature(_ symbol: String, _ title: String, _ subtitle: String, highlighted: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 28)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.headline)
                    PlusBadge()
                }
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(highlighted ? 10 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
