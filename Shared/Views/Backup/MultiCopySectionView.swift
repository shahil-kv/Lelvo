import SwiftUI
import LelvoCore

/// Destinations & Second Cloud Copy section embedded inside `BackupDashboardView` (iOS).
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
                MultiCopyDestinationRow(
                    location: primary.location,
                    title: primary.displayName,
                    subtitle: "Primary · \(backedUpCount.formatted()) backed up",
                    dimmed: false
                ) {
                    StatusPill(text: "Active", symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                }
            }

            if let secondary = multiCopy.secondaryDestination {
                let state = MultiCopyPlan.effectiveState(for: secondary, isPlus: plus.isPlus)
                let confirmed = min(multiCopy.verifiedSecondaryItemCount, backedUpCount)
                let remaining = max(backedUpCount - confirmed, 0)

                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Button {
                        showAuditSheet = true
                    } label: {
                        MultiCopyDestinationRow(
                            location: secondary.location,
                            title: secondary.displayName,
                            subtitle: "Second copy · \(confirmed.formatted()) / \(backedUpCount.formatted())",
                            dimmed: state == .pausedByExpiration
                        ) {
                            MultiCopySecondaryPill(state: state, isRepairing: multiCopy.isRepairing, remaining: remaining)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if let progress = multiCopy.mirrorProgress, progress.total > 0 {
                        MultiCopyProgressStrip(done: progress.done, total: progress.total) {
                            multiCopy.stopMirroring()
                        }
                    }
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
                    MultiCopyVerifyRow(
                        needsRepair: multiCopy.lastAuditReport?.repairActions.isEmpty == false || state == .needsReconnect || state == .quotaFull,
                        subtitle: MultiCopyCopy.auditSubtitle(multiCopy: multiCopy),
                        busy: multiCopy.isAuditing || multiCopy.isRepairing
                    )
                }
                .buttonStyle(.plain)
            } else if multiCopy.canAddSecondCopy {
                Button {
                    Haptics.selection()
                    if plus.isPlus {
                        showAddSecondCopy = true
                    } else {
                        showPaywall = true
                    }
                } label: {
                    MultiCopyAddRow(showBadge: !plus.isPlus)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Destinations")
        } footer: {
            Text(MultiCopyCopy.footer(multiCopy: multiCopy))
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
}

/// Desktop-native Destinations card for `MacBackupView` (matches `MacBackupView`'s `SectionHeading` + `SurfaceCard`).
struct MultiCopyDestinationsCard: View {
    let backedUpCount: Int

    @ObservedObject private var multiCopy = MultiCopyService.shared
    @ObservedObject private var plus = PlusStore.shared
    @State private var showPaywall = false
    @State private var showAddSecondCopy = false
    @State private var showAuditSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            SectionHeading(title: "Destinations")
            SurfaceCard(padding: 0, radius: DS.Radius.lg) {
                VStack(spacing: 0) {
                    if let primary = multiCopy.primaryDestination {
                        MultiCopyDestinationRow(
                            location: primary.location,
                            title: primary.displayName,
                            subtitle: "Primary · \(backedUpCount.formatted()) backed up",
                            dimmed: false
                        ) {
                            StatusPill(text: "Active", symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
                        }
                        .padding(.horizontal, DS.Spacing.md)
                        .padding(.vertical, DS.Spacing.sm)
                    }

                    if let secondary = multiCopy.secondaryDestination {
                        let state = MultiCopyPlan.effectiveState(for: secondary, isPlus: plus.isPlus)
                        let confirmed = min(multiCopy.verifiedSecondaryItemCount, backedUpCount)
                        let remaining = max(backedUpCount - confirmed, 0)

                        Divider().padding(.leading, 56)

                        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                            Button {
                                showAuditSheet = true
                            } label: {
                                MultiCopyDestinationRow(
                                    location: secondary.location,
                                    title: secondary.displayName,
                                    subtitle: "Second copy · \(confirmed.formatted()) / \(backedUpCount.formatted())",
                                    dimmed: state == .pausedByExpiration
                                ) {
                                    MultiCopySecondaryPill(state: state, isRepairing: multiCopy.isRepairing, remaining: remaining)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if let progress = multiCopy.mirrorProgress, progress.total > 0 {
                                MultiCopyProgressStrip(done: progress.done, total: progress.total) {
                                    multiCopy.stopMirroring()
                                }
                            }
                        }
                        .padding(.horizontal, DS.Spacing.md)
                        .padding(.vertical, DS.Spacing.sm)

                        if state == .pausedByExpiration {
                            Divider().padding(.leading, 56)
                            Button {
                                showPaywall = true
                            } label: {
                                HStack(spacing: DS.Spacing.xs) {
                                    Image(systemName: "info.circle.fill")
                                        .foregroundStyle(DS.ColorToken.attention)
                                    Text("Your second copy stays viewable and exportable. Renew Plus to resume mirroring.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, DS.Spacing.md)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        Divider().padding(.leading, 56)

                        Button {
                            showAuditSheet = true
                        } label: {
                            MultiCopyVerifyRow(
                                needsRepair: multiCopy.lastAuditReport?.repairActions.isEmpty == false || state == .needsReconnect || state == .quotaFull,
                                subtitle: MultiCopyCopy.auditSubtitle(multiCopy: multiCopy),
                                busy: multiCopy.isAuditing || multiCopy.isRepairing
                            )
                            .padding(.horizontal, DS.Spacing.md)
                            .padding(.vertical, DS.Spacing.sm)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if multiCopy.canAddSecondCopy {
                        Divider().padding(.leading, 56)
                        Button {
                            if plus.isPlus {
                                showAddSecondCopy = true
                            } else {
                                showPaywall = true
                            }
                        } label: {
                            MultiCopyAddRow(showBadge: !plus.isPlus)
                                .padding(.horizontal, DS.Spacing.md)
                                .padding(.vertical, DS.Spacing.sm)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text(MultiCopyCopy.footer(multiCopy: multiCopy))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Spacing.xxs)
                .fixedSize(horizontal: false, vertical: true)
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
}

// MARK: - Shared Rows & Helpers

private enum MultiCopyCopy {
    @MainActor static func auditSubtitle(multiCopy: MultiCopyService) -> String {
        if multiCopy.isRepairing, let p = multiCopy.mirrorProgress, p.total > 0 {
            return "Copying \(p.done.formatted()) of \(p.total.formatted())…"
        }
        if multiCopy.secondaryDestination?.state == .needsReconnect {
            return "Google Drive needs reconnecting"
        }
        if multiCopy.secondaryDestination?.state == .quotaFull {
            return "Google Drive storage is full"
        }
        if let report = multiCopy.lastAuditReport {
            if report.isHealthy {
                return "Verified · 0 missing parts"
            }
            let n = report.repairActions.count
            return "\(n.formatted()) \(n == 1 ? "item needs" : "items need") copying"
        }
        if let last = multiCopy.lastCheckedDate {
            return "Last checked \(last.formatted(date: .abbreviated, time: .shortened))"
        }
        return "Check both copies and repair missing files"
    }

    @MainActor static func footer(multiCopy: MultiCopyService) -> String {
        if multiCopy.hasActiveSecondCopy {
            return "Free Up Space verifies both destinations before offering local removal."
        }
        if multiCopy.canAddSecondCopy {
            return "Your primary library stays free. Add a second cloud copy for extra protection."
        }
        return "Automatic second-copy mirroring currently supports Telegram libraries to Google Drive."
    }

    static func icon(for location: LibraryLocation) -> String {
        switch location {
        case .telegram: return "paperplane.fill"
        case .drive: return "externaldrive.fill.badge.icloud"
        case .s3: return "server.rack"
        }
    }

    static func ctaFillColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.43, green: 0.24, blue: 1.0) : DS.ColorToken.brand
    }
}

private struct MultiCopyDestinationRow<Trailing: View>: View {
    let location: LibraryLocation
    let title: String
    let subtitle: String
    let dimmed: Bool
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: MultiCopyCopy.icon(for: location))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(dimmed ? .secondary : DS.ColorToken.brand)
                .frame(width: 28, height: 28)
                .background(
                    dimmed ? Color.secondary.opacity(0.12) : DS.ColorToken.brandSoft,
                    in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 0)
            trailing()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MultiCopySecondaryPill: View {
    let state: CopyDestinationState
    let isRepairing: Bool
    let remaining: Int

    var body: some View {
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
            if isRepairing {
                StatusPill(text: "Copying", symbol: "arrow.triangle.2.circlepath", tint: DS.ColorToken.brand)
            } else if remaining == 0 {
                StatusPill(text: "Synced", symbol: "checkmark.circle.fill", tint: DS.ColorToken.verified)
            } else {
                StatusPill(text: "\(remaining.formatted()) left", symbol: "arrow.triangle.2.circlepath", tint: DS.ColorToken.attention)
            }
        }
    }
}

private struct MultiCopyProgressStrip: View {
    let done: Int
    let total: Int
    let onPause: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .tint(DS.ColorToken.brand)
            HStack {
                Text("Copying \(done.formatted()) of \(total.formatted())…")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                Spacer()
                Button("Pause", action: onPause)
                    .font(.caption.weight(.semibold))
            }
        }
        .padding(.top, 2)
    }
}

private struct MultiCopyVerifyRow: View {
    let needsRepair: Bool
    let subtitle: String
    let busy: Bool

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: needsRepair ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(needsRepair ? DS.ColorToken.attention : DS.ColorToken.verified)
                .frame(width: 28, height: 28)
                .background(
                    (needsRepair ? DS.ColorToken.attention : DS.ColorToken.verified).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text("Verify copies")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MultiCopyAddRow: View {
    let showBadge: Bool

    var body: some View {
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
                    if showBadge { PlusBadge() }
                }
                Text("Keep a second encrypted copy in Google Drive")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Setup sheet to attach Google Drive as a second encrypted cloud destination.
struct AddSecondCopySheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private var libraryIsEncrypted: Bool { AppEnvironment.shared.library.isEncrypted }
    private var canConnect: Bool {
        libraryIsEncrypted && GoogleSignIn.oauth != nil && !multiCopy.isConnecting
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                    SurfaceCard {
                        HStack(spacing: DS.Spacing.sm) {
                            Image(systemName: "externaldrive.fill.badge.icloud")
                                .font(.title3)
                                .foregroundStyle(DS.ColorToken.brand)
                                .frame(width: 36, height: 36)
                                .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Google Drive").font(.headline)
                                Text("Lelvo only accesses the encrypted folder it creates in your Google Drive.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            StatusPill(
                                text: GoogleSignIn.oauth != nil ? "Ready" : "Unavailable",
                                symbol: GoogleSignIn.oauth != nil ? "checkmark.circle.fill" : "exclamationmark.circle",
                                tint: GoogleSignIn.oauth != nil ? DS.ColorToken.verified : .secondary
                            )
                        }
                    }

                    if !libraryIsEncrypted {
                        SurfaceCard {
                            HStack(alignment: .top, spacing: DS.Spacing.sm) {
                                Image(systemName: "lock.trianglebadge.exclamationmark")
                                    .foregroundStyle(DS.ColorToken.attention)
                                Text("Google Drive copies are always end-to-end encrypted. Switch to an encrypted library to add a second copy.")
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    SectionHeading(title: "How two-copy backup works")

                    SurfaceCard(padding: 0) {
                        VStack(spacing: 0) {
                            infoRow("lock.fill", "Same encryption key", "Encrypted on this \(Device.name) before upload. One recovery key unlocks either cloud.")
                            Divider().padding(.leading, 56)
                            infoRow("checkmark.shield.fill", "Free Up Space waits for both", "Photos are only offered for removal after both clouds confirm every part.")
                            Divider().padding(.leading, 56)
                            infoRow("arrow.triangle.2.circlepath", "Independent recovery", "If one account becomes unavailable, restore your library from the other.")
                        }
                    }

                    if let err = multiCopy.errorMessage {
                        Text(err).font(.footnote).foregroundStyle(DS.ColorToken.destructive)
                    }

                    Button {
                        Task {
                            await multiCopy.connectGoogleDriveSecondCopy(startMirroring: true)
                            if multiCopy.secondaryDestination != nil {
                                Haptics.success()
                                dismiss()
                            }
                        }
                    } label: {
                        let fill = MultiCopyCopy.ctaFillColor(for: colorScheme)
                        HStack(spacing: DS.Spacing.xs) {
                            if multiCopy.isConnecting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            Text(multiCopy.isConnecting ? "Connecting Google Drive…" : "Connect Google Drive & Start Copying")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .foregroundStyle(.white)
                        .background(
                            canConnect ? fill : fill.opacity(0.5),
                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canConnect)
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
                        .disabled(multiCopy.isConnecting)
                }
            }
        }
        .interactiveDismissDisabled(multiCopy.isConnecting)
        .macSheetSize(width: 460, height: 520)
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
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
        .accessibilityElement(children: .combine)
    }
}

/// Copy verification & repair sheet.
struct IntegrityAuditSheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmDisconnect = false

    private var needsReconnect: Bool { multiCopy.secondaryDestination?.state == .needsReconnect }
    private var quotaFull: Bool { multiCopy.secondaryDestination?.state == .quotaFull }

    private var hasPrimaryAction: Bool {
        if needsReconnect { return true }
        if let report = multiCopy.lastAuditReport, !report.repairActions.isEmpty { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                    let fill = MultiCopyCopy.ctaFillColor(for: colorScheme)

                    if needsReconnect {
                        SurfaceCard {
                            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                                HStack(spacing: DS.Spacing.sm) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.title2)
                                        .foregroundStyle(DS.ColorToken.attention)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Reconnect Google Drive").font(.headline)
                                        Text("Sign in again so Lelvo can verify and copy files to your second cloud.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                Button {
                                    Task { await multiCopy.reconnectSecondary() }
                                } label: {
                                    Text("Reconnect Google Drive")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .foregroundStyle(.white)
                                        .background(fill, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else if quotaFull {
                        SurfaceCard {
                            HStack(alignment: .top, spacing: DS.Spacing.sm) {
                                Image(systemName: "externaldrive.badge.exclamationmark")
                                    .font(.title3)
                                    .foregroundStyle(DS.ColorToken.destructive)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Google Drive is full").font(.headline)
                                    Text("Free up space in Google Drive, then verify again to resume copying.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if let report = multiCopy.lastAuditReport {
                        SurfaceCard {
                            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                                HStack(spacing: DS.Spacing.sm) {
                                    Image(systemName: report.isHealthy ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                        .font(.title2)
                                        .foregroundStyle(report.isHealthy ? DS.ColorToken.verified : DS.ColorToken.attention)
                                    VStack(alignment: .leading, spacing: 2) {
                                        let n = report.repairActions.count
                                        Text(report.isHealthy ? "Both copies verified" : "\(n.formatted()) \(n == 1 ? "item needs" : "items need") copying")
                                            .font(.headline)
                                        Text("\(report.healthyItemCount.formatted()) of \(report.checkedItemCount.formatted()) items confirmed on both clouds.")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }

                                if let progress = multiCopy.mirrorProgress, progress.total > 0 {
                                    MultiCopyProgressStrip(done: progress.done, total: progress.total) {
                                        multiCopy.stopMirroring()
                                    }
                                } else if !needsReconnect && !report.repairActions.isEmpty {
                                    Button {
                                        Task { await multiCopy.repairMissingParts() }
                                    } label: {
                                        HStack(spacing: DS.Spacing.xs) {
                                            if multiCopy.isRepairing { ProgressView().controlSize(.small).tint(.white) }
                                            let n = report.repairActions.count
                                            Text(multiCopy.isRepairing ? "Copying…" : "Copy & repair \(n.formatted()) \(n == 1 ? "item" : "items")")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .foregroundStyle(.white)
                                        .background(fill, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(multiCopy.isRepairing)
                                }
                            }
                        }
                    } else if multiCopy.isAuditing {
                        SurfaceCard {
                            HStack(spacing: DS.Spacing.sm) {
                                ProgressView()
                                Text("Checking both copies…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if hasPrimaryAction {
                        Button {
                            Task { await multiCopy.runIntegrityAudit() }
                        } label: {
                            HStack(spacing: DS.Spacing.xs) {
                                if multiCopy.isAuditing { ProgressView().controlSize(.small) }
                                Text(multiCopy.isAuditing ? "Checking copies…" : "Check again")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(multiCopy.isAuditing || multiCopy.isRepairing)
                    } else {
                        Button {
                            Task { await multiCopy.runIntegrityAudit() }
                        } label: {
                            HStack(spacing: DS.Spacing.xs) {
                                if multiCopy.isAuditing { ProgressView().controlSize(.small).tint(.white) }
                                Text(multiCopy.isAuditing ? "Checking copies…" : "Verify copies")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .foregroundStyle(.white)
                            .background(fill, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(multiCopy.isAuditing || multiCopy.isRepairing)
                    }

                    if let status = multiCopy.statusMessage {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                    if let err = multiCopy.errorMessage {
                        Text(err).font(.caption).foregroundStyle(DS.ColorToken.destructive)
                    }

                    Text("Repair copies encrypted files directly between your clouds, even if the original photo is no longer on this \(Device.name).")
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
            .navigationTitle("Verify Copies")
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
                if multiCopy.lastAuditReport == nil && !multiCopy.isRepairing {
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
        .macSheetSize(width: 460, height: 540)
    }
}
