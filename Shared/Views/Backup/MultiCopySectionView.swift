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
                    MultiCopyAddRow(
                        targetName: multiCopy.secondaryProviderName,
                        showBadge: !plus.isPlus
                    )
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
                            MultiCopyAddRow(
                                targetName: multiCopy.secondaryProviderName,
                                showBadge: !plus.isPlus
                            )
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
        let name = multiCopy.secondaryProviderName
        if multiCopy.isRepairing, let p = multiCopy.mirrorProgress, p.total > 0 {
            return "Copying \(p.done.formatted()) of \(p.total.formatted())…"
        }
        if multiCopy.secondaryDestination?.state == .needsReconnect {
            return "\(name) needs reconnecting"
        }
        if multiCopy.secondaryDestination?.state == .quotaFull {
            return "\(name) storage is full"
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
        return "Automatic second-copy mirroring supports Telegram and Google Drive libraries."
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
    let targetName: String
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
                Text("Keep a second encrypted copy in \(targetName)")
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

/// Setup sheet to attach Google Drive (from Telegram primary) or Telegram (from Google Drive primary)
/// as a second encrypted cloud destination.
struct AddSecondCopySheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var tdAuth: TDService.AuthStep = AppEnvironment.shared.td.auth
    @State private var authObserverId: UUID?
    @State private var phoneInput = Countries.defaultDialCode + " "
    @State private var codeInput = ""
    @State private var passwordInput = ""
    @State private var authBusy = false
    @State private var authError: String?

    private var targetKind: StorageKind { multiCopy.targetSecondCopyKind ?? .drive }
    private var isTelegramTarget: Bool { targetKind == .telegram }
    private var libraryIsEncrypted: Bool { AppEnvironment.shared.library.isEncrypted }

    private var providerAvailable: Bool {
        isTelegramTarget ? (TDCredentials.load() != nil) : (GoogleSignIn.oauth != nil)
    }

    private var telegramSignedIn: Bool { tdAuth == .ready }

    private var canConnect: Bool {
        guard libraryIsEncrypted && providerAvailable && !multiCopy.isConnecting && !authBusy else { return false }
        if isTelegramTarget { return telegramSignedIn }
        return true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                    SurfaceCard {
                        HStack(spacing: DS.Spacing.sm) {
                            Image(systemName: isTelegramTarget ? "paperplane.fill" : "externaldrive.fill.badge.icloud")
                                .font(.title3)
                                .foregroundStyle(DS.ColorToken.brand)
                                .frame(width: 36, height: 36)
                                .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isTelegramTarget ? "Telegram" : "Google Drive").font(.headline)
                                Text(isTelegramTarget
                                     ? "Lelvo creates a separate private channel in your Telegram account for Copy 2."
                                     : "Lelvo only accesses the encrypted folder it creates in your Google Drive.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            StatusPill(
                                text: statusPillTitle,
                                symbol: statusPillSymbol,
                                tint: statusPillTint
                            )
                        }
                    }

                    if !libraryIsEncrypted {
                        SurfaceCard {
                            HStack(alignment: .top, spacing: DS.Spacing.sm) {
                                Image(systemName: "lock.trianglebadge.exclamationmark")
                                    .foregroundStyle(DS.ColorToken.attention)
                                Text("Second-copy backups are always end-to-end encrypted. Switch to an encrypted library to add a second copy.")
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if isTelegramTarget && libraryIsEncrypted && providerAvailable && !telegramSignedIn {
                        telegramSignInCard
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

                    if let err = authError ?? multiCopy.errorMessage {
                        Text(err).font(.footnote).foregroundStyle(DS.ColorToken.destructive)
                    }

                    Button {
                        Task {
                            if isTelegramTarget {
                                await multiCopy.connectTelegramSecondCopy(startMirroring: true)
                            } else {
                                await multiCopy.connectGoogleDriveSecondCopy(startMirroring: true)
                            }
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
                            Text(connectButtonTitle)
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
                        .disabled(multiCopy.isConnecting || authBusy)
                }
            }
            .onAppear {
                guard isTelegramTarget && TDCredentials.load() != nil else { return }
                let td = AppEnvironment.shared.td
                authObserverId = td.observeAuth { step in
                    Task { @MainActor in
                        tdAuth = step
                        if step == .ready { authError = nil }
                    }
                }
                if !td.isReady && td.auth == .closed {
                    td.start()
                }
            }
            .onDisappear {
                if let id = authObserverId {
                    AppEnvironment.shared.td.removeObserver(id)
                    authObserverId = nil
                }
            }
        }
        .interactiveDismissDisabled(multiCopy.isConnecting || authBusy)
        .macSheetSize(width: 460, height: 560)
    }

    private var statusPillTitle: String {
        guard providerAvailable else { return "Unavailable" }
        if isTelegramTarget {
            return telegramSignedIn ? "Signed in" : "Sign in"
        }
        return "Ready"
    }

    private var statusPillSymbol: String {
        guard providerAvailable else { return "exclamationmark.circle" }
        if isTelegramTarget {
            return telegramSignedIn ? "checkmark.circle.fill" : "person.crop.circle"
        }
        return "checkmark.circle.fill"
    }

    private var statusPillTint: Color {
        guard providerAvailable else { return .secondary }
        if isTelegramTarget {
            return telegramSignedIn ? DS.ColorToken.verified : DS.ColorToken.brand
        }
        return DS.ColorToken.verified
    }

    private var connectButtonTitle: String {
        if multiCopy.isConnecting {
            return isTelegramTarget ? "Connecting Telegram…" : "Connecting Google Drive…"
        }
        if isTelegramTarget {
            return telegramSignedIn ? "Connect Telegram & Start Copying" : "Sign in to Telegram above first"
        }
        return "Connect Google Drive & Start Copying"
    }

    @ViewBuilder
    private var telegramSignInCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                Text("Sign in to Telegram").font(.subheadline.weight(.semibold))
                switch tdAuth {
                case .starting, .closed, .loggingOut:
                    HStack(spacing: DS.Spacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Connecting to Telegram…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .waitPhone:
                    Text("Enter your phone number with country code (for example +1 555 123 4567).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("+1 555 123 4567", text: $phoneInput)
                        #if os(iOS)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                        #endif
                        .textFieldStyle(.roundedBorder)
                        .disabled(authBusy)
                    Button {
                        submitTelegramPhone()
                    } label: {
                        HStack(spacing: 6) {
                            if authBusy { ProgressView().controlSize(.small) }
                            Text(authBusy ? "Sending code…" : "Send login code")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DS.ColorToken.brand)
                    .disabled(authBusy || phoneInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)
                case .waitCode(let info, _, _, let resend):
                    Text(info.isEmpty ? "Enter the login code Telegram sent you." : info)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Login code", text: $codeInput)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        #endif
                        .textFieldStyle(.roundedBorder)
                        .disabled(authBusy)
                    HStack {
                        Button {
                            submitTelegramCode()
                        } label: {
                            HStack(spacing: 6) {
                                if authBusy { ProgressView().controlSize(.small) }
                                Text(authBusy ? "Checking…" : "Verify code")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DS.ColorToken.brand)
                        .disabled(authBusy || codeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if let resend {
                            Button(resend.label) {
                                Task { try? await AppEnvironment.shared.td.resendCode() }
                            }
                            .font(.caption.weight(.semibold))
                            .disabled(authBusy)
                        }
                    }
                case .waitPassword(let hint):
                    Text(hint.isEmpty ? "Enter your Telegram two-step verification password." : "Hint: \(hint)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SecureField("Two-step password", text: $passwordInput)
                        .textFieldStyle(.roundedBorder)
                        .disabled(authBusy)
                    Button {
                        submitTelegramPassword()
                    } label: {
                        HStack(spacing: 6) {
                            if authBusy { ProgressView().controlSize(.small) }
                            Text(authBusy ? "Signing in…" : "Continue")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DS.ColorToken.brand)
                    .disabled(authBusy || passwordInput.isEmpty)
                default:
                    Text("Finish signing in to Telegram to attach Copy 2.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func submitTelegramPhone() {
        let phone = phoneInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phone.isEmpty else { return }
        authBusy = true
        authError = nil
        Task {
            defer { authBusy = false }
            do {
                try await AppEnvironment.shared.td.submitPhone(phone)
            } catch {
                authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't send the code. Check the number and try again."
            }
        }
    }

    private func submitTelegramCode() {
        let code = codeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        authBusy = true
        authError = nil
        Task {
            defer { authBusy = false }
            do {
                try await AppEnvironment.shared.td.submitCode(code)
            } catch {
                authError = (error as? LocalizedError)?.errorDescription ?? "That code wasn't accepted. Try again."
            }
        }
    }

    private func submitTelegramPassword() {
        let pwd = passwordInput
        guard !pwd.isEmpty else { return }
        authBusy = true
        authError = nil
        Task {
            defer { authBusy = false }
            do {
                try await AppEnvironment.shared.td.submitPassword(pwd)
            } catch {
                authError = (error as? LocalizedError)?.errorDescription ?? "That password wasn't accepted. Try again."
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
                        let name = multiCopy.secondaryProviderName
                        SurfaceCard {
                            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                                HStack(spacing: DS.Spacing.sm) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.title2)
                                        .foregroundStyle(DS.ColorToken.attention)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Reconnect \(name)").font(.headline)
                                        Text("Sign in again so Lelvo can verify and copy files to your second cloud.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                Button {
                                    Task { await multiCopy.reconnectSecondary() }
                                } label: {
                                    Text("Reconnect \(name)")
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
                        let name = multiCopy.secondaryProviderName
                        SurfaceCard {
                            HStack(alignment: .top, spacing: DS.Spacing.sm) {
                                Image(systemName: "externaldrive.badge.exclamationmark")
                                    .font(.title3)
                                    .foregroundStyle(DS.ColorToken.destructive)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(name) is full").font(.headline)
                                    Text("Free up space in \(name), then verify again to resume copying.")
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
