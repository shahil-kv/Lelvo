import SwiftUI
import LelvoCore

/// Destinations & 3-2-1 Multi-Copy section embedded inside `BackupDashboardView` (iOS & macOS).
struct MultiCopySectionView: View {
    let backedUpCount: Int

    @ObservedObject private var multiCopy = MultiCopyService.shared
    @ObservedObject private var plus = PlusStore.shared
    @State private var showPaywall = false
    @State private var showAddSecondCopy = false
    @State private var showAuditSheet = false

    var body: some View {
        Section {
            if let primary = multiCopy.primaryDestination {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: primary.location.kind == .telegram ? "paperplane.fill" : "externaldrive.fill.badge.icloud")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DS.ColorToken.brand)
                        .frame(width: 28, height: 28)
                        .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(primary.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text("Primary · \(backedUpCount.formatted()) backed up")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    StatusPill(text: "Active", symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                }
            }

            if let secondary = multiCopy.secondaryDestination {
                let state = MultiCopyPlan.effectiveState(for: secondary, isPlus: plus.isPlus)
                let confirmed = min(multiCopy.confirmedSecondaryItemIds.count, backedUpCount)
                let remaining = max(backedUpCount - confirmed, 0)

                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: secondary.location.kind == .drive ? "externaldrive.fill.badge.icloud" : "paperplane.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(state == .pausedByExpiration ? .secondary : DS.ColorToken.brand)
                        .frame(width: 28, height: 28)
                        .background(
                            (state == .pausedByExpiration ? Color.secondary.opacity(0.12) : DS.ColorToken.brandSoft),
                            in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(secondary.displayName)
                            .font(.subheadline.weight(.semibold))
                        Text("Second copy · \(confirmed.formatted()) / \(backedUpCount.formatted())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    secondaryPill(state: state, remaining: remaining)
                }

                if state == .pausedByExpiration {
                    Button {
                        showPaywall = true
                    } label: {
                        HStack(spacing: DS.Spacing.xs) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(DS.ColorToken.attention)
                            Text("Your second copy stays viewable and exportable. Renew Plus to resume mirroring.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showAuditSheet = true
                } label: {
                    HStack(spacing: DS.Spacing.sm) {
                        let needsRepair = (multiCopy.lastAuditReport?.repairActions.isEmpty == false)
                        Image(systemName: needsRepair ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(needsRepair ? DS.ColorToken.attention : DS.ColorToken.verified)
                            .frame(width: 28, height: 28)
                            .background(
                                (needsRepair ? DS.ColorToken.attention : DS.ColorToken.verified).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Integrity check")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(auditSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if multiCopy.isAuditing || multiCopy.isRepairing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    if plus.isPlus {
                        showAddSecondCopy = true
                    } else {
                        showPaywall = true
                    }
                } label: {
                    HStack(spacing: DS.Spacing.sm) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DS.ColorToken.brand)
                            .frame(width: 28, height: 28)
                            .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Add second copy")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                PlusBadge()
                            }
                            Text(secondCopySubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Destinations")
        } footer: {
            if multiCopy.hasActiveSecondCopy {
                Text("Free Up Space waits until both destinations verify every part.")
            } else {
                Text("Your first library on Telegram or Google Drive stays free.")
            }
        }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .multiCopy)
        }
        .sheet(isPresented: $showAddSecondCopy) {
            AddSecondCopySheet()
        }
        .sheet(isPresented: $showAuditSheet) {
            IntegrityAuditSheet()
        }
    }

    private var secondCopySubtitle: String {
        let primaryKind = multiCopy.primaryDestination?.location.kind ?? .telegram
        return primaryKind == .telegram
            ? "Mirror to Google Drive for 3-2-1 safety"
            : "Mirror to Telegram for 3-2-1 safety"
    }

    private var auditSubtitle: String {
        if let report = multiCopy.lastAuditReport {
            if report.isHealthy {
                return "Verified · 0 missing parts"
            }
            return "\(report.repairActions.count.formatted()) items need repair"
        }
        if let last = multiCopy.lastCheckedDate {
            return "Last checked \(last.formatted(date: .abbreviated, time: .shortened))"
        }
        return "Verify both copies and repair missing parts"
    }

    @ViewBuilder
    private func secondaryPill(state: CopyDestinationState, remaining: Int) -> some View {
        switch state {
        case .pausedByExpiration:
            StatusPill(text: "Paused", symbol: "pause.circle.fill", tint: .secondary)
        case .needsReconnect:
            StatusPill(text: "Reconnect", symbol: "exclamationmark.triangle.fill", tint: DS.ColorToken.attention)
        case .quotaFull:
            StatusPill(text: "Full", symbol: "externaldrive.badge.exclamationmark", tint: DS.ColorToken.destructive)
        case .rateLimited:
            StatusPill(text: "Slowing", symbol: "clock.fill", tint: DS.ColorToken.attention)
        case .active, .syncing:
            if remaining == 0 {
                StatusPill(text: "Synced", symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
            } else {
                StatusPill(text: "\(remaining.formatted()) left", symbol: "arrow.triangle.2.circlepath", tint: DS.ColorToken.attention)
            }
        }
    }
}

/// 2-tap setup sheet to attach a second cloud destination (Telegram <-> Google Drive).
struct AddSecondCopySheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss

    private var candidateKind: StorageKind {
        multiCopy.primaryDestination?.location.kind == .drive ? .telegram : .drive
    }

    private var candidateTitle: String {
        candidateKind == .drive ? "Google Drive" : "Telegram Library"
    }

    private var candidateSubtitle: String {
        candidateKind == .drive
            ? "Uses drive.file — Lelvo only sees its own encrypted folder."
            : "Mirrors encrypted parts to a private channel in your Telegram account."
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                    SurfaceCard {
                        HStack(spacing: DS.Spacing.sm) {
                            Image(systemName: candidateKind == .drive ? "externaldrive.fill.badge.icloud" : "paperplane.fill")
                                .font(.title3)
                                .foregroundStyle(DS.ColorToken.brand)
                                .frame(width: 36, height: 36)
                                .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(candidateTitle).font(.headline)
                                Text(candidateSubtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            StatusPill(text: "Ready", symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                        }
                    }

                    SectionHeading(title: "How 2-copy protection works")

                    SurfaceCard(padding: 0) {
                        VStack(spacing: 0) {
                            infoRow("lock.fill", "Same encryption key", "Encrypted on this \(Device.name) before leaving; one recovery key unlocks either cloud.")
                            Divider().padding(.leading, 56)
                            infoRow("checkmark.shield.fill", "Protected means both confirmed", "Free Up Space waits until both clouds verify every part.")
                            Divider().padding(.leading, 56)
                            infoRow("arrow.triangle.2.circlepath", "Independent recovery", "If one account is lost, restore your library from the other.")
                        }
                    }

                    if let err = multiCopy.errorMessage {
                        Text(err).font(.footnote).foregroundStyle(DS.ColorToken.destructive)
                    }

                    Button {
                        Task {
                            await multiCopy.connectGoogleDriveSecondCopy()
                            if multiCopy.secondaryDestination != nil {
                                dismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: DS.Spacing.xs) {
                            if multiCopy.isConnecting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            Text(multiCopy.isConnecting ? "Connecting \(candidateTitle)…" : "Connect \(candidateTitle) & Start Mirroring")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .foregroundStyle(.white)
                        .background(
                            multiCopy.isConnecting ? DS.ColorToken.brand.opacity(0.6) : DS.ColorToken.brand,
                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(multiCopy.isConnecting)
                }
                .padding(DS.Spacing.lg)
            }
            .navigationTitle("Add Second Copy")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }

    private func infoRow(_ symbol: String, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.ColorToken.brand)
                .frame(width: 32, height: 32)
                .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
    }
}

/// Integrity audit & 1-tap repair sheet.
struct IntegrityAuditSheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDisconnect = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                    if let report = multiCopy.lastAuditReport {
                        SurfaceCard {
                            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                                HStack(spacing: DS.Spacing.sm) {
                                    Image(systemName: report.isHealthy ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                        .font(.title2)
                                        .foregroundStyle(report.isHealthy ? DS.ColorToken.verified : DS.ColorToken.attention)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(report.isHealthy ? "Both copies verified" : "\(report.repairActions.count.formatted()) items need repair")
                                            .font(.headline)
                                        Text("\(report.healthyItemCount.formatted()) of \(report.checkedItemCount.formatted()) items confirmed on both clouds.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }

                                if let progress = multiCopy.mirrorProgress, progress.total > 0 {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ProgressView(value: Double(progress.done), total: Double(progress.total))
                                        HStack {
                                            Text("Copying \(progress.done.formatted()) of \(progress.total.formatted())…")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Spacer()
                                            Button("Pause") { multiCopy.stopMirroring() }
                                                .font(.caption.weight(.semibold))
                                        }
                                    }
                                } else if multiCopy.secondaryDestination?.state == .needsReconnect {
                                    Button {
                                        Task { await multiCopy.reconnectSecondary() }
                                    } label: {
                                        Text("Reconnect Google Drive")
                                            .font(.subheadline.weight(.semibold))
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 44)
                                            .foregroundStyle(.white)
                                            .background(DS.ColorToken.brand, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                } else if !report.repairActions.isEmpty {
                                    Button {
                                        Task { await multiCopy.repairMissingParts() }
                                    } label: {
                                        HStack(spacing: DS.Spacing.xs) {
                                            if multiCopy.isRepairing { ProgressView().controlSize(.small).tint(.white) }
                                            Text(multiCopy.isRepairing ? "Copying…" : "Copy & repair \(report.repairActions.count.formatted()) items")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .foregroundStyle(.white)
                                        .background(DS.ColorToken.brand, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(multiCopy.isRepairing)
                                }
                            }
                        }
                    }

                    Button {
                        Task { await multiCopy.runIntegrityAudit() }
                    } label: {
                        HStack(spacing: DS.Spacing.xs) {
                            if multiCopy.isAuditing { ProgressView().controlSize(.small) }
                            Text(multiCopy.isAuditing ? "Checking copies…" : "Run integrity check")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(multiCopy.isAuditing || multiCopy.isRepairing)

                    if let status = multiCopy.statusMessage {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                    if let err = multiCopy.errorMessage {
                        Text(err).font(.caption).foregroundStyle(DS.ColorToken.destructive)
                    }

                    Text("Repair copies encrypted chunks directly between your clouds — it works even if the original photo is no longer on this \(Device.name).")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button(role: .destructive) {
                        confirmDisconnect = true
                    } label: {
                        Text("Disconnect second copy")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(DS.Spacing.lg)
            }
            .navigationTitle("Integrity Check")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                if multiCopy.lastAuditReport == nil {
                    await multiCopy.runIntegrityAudit()
                }
            }
            .alert("Disconnect second copy?", isPresented: $confirmDisconnect) {
                Button("Cancel", role: .cancel) {}
                Button("Disconnect", role: .destructive) {
                    multiCopy.disconnectSecondary()
                    dismiss()
                }
            } message: {
                Text("Files already stored in both clouds stay untouched. New backups will only upload to your primary destination.")
            }
        }
    }
}
