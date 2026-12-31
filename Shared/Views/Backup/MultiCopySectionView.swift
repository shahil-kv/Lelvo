import SwiftUI
import LelvoCore

/// Compact 1-row Second Copy section embedded inside `BackupDashboardView` (iOS).
/// Shows only ONE calm row (no duplicate Primary row or separate Verify row):
/// - Not connected: opens `AddSecondCopySheet` (or Plus paywall).
/// - Connected: pushes the native `SecondCopyView` (`NavigationLink`).
struct MultiCopySectionView: View {
    let backedUpCount: Int
    @Binding var showPaywall: Bool
    @Binding var showAddSecondCopy: Bool

    @ObservedObject private var multiCopy = MultiCopyService.shared
    @ObservedObject private var plus = PlusStore.shared

    var body: some View {
        Section {
            if let secondary = multiCopy.secondaryDestination {
                let state = MultiCopyPlan.effectiveState(for: secondary, isPlus: plus.isPlus)
                let confirmed = min(multiCopy.verifiedSecondaryItemCount, backedUpCount)
                let remaining = max(backedUpCount - confirmed, 0)
                let status = MultiCopyCopy.secondaryStatus(state: state, isRepairing: multiCopy.isRepairing, remaining: remaining)

                NavigationLink {
                    SecondCopyView(backedUpCount: backedUpCount)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: MultiCopyCopy.icon(for: secondary.location))
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(state == .pausedByExpiration ? .secondary : Color.primary.opacity(0.72))
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(secondary.displayName)
                                .foregroundStyle(state == .pausedByExpiration ? .secondary : .primary)
                            Text(rowSubtitle(confirmed: confirmed, total: backedUpCount, state: state))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if multiCopy.isRepairing {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                if let eta = multiCopy.shortOverallTimeLeft {
                                    Text(eta)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text(status.text)
                                .font(.subheadline)
                                .foregroundStyle(status.tint)
                        }
                    }
                    .padding(.vertical, 2)
                    .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
                }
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
            Text("Second copy")
        } footer: {
            if let footer = MultiCopyCopy.footer(multiCopy: multiCopy) {
                Text(footer)
            }
        }
    }

    private func rowSubtitle(confirmed: Int, total: Int, state: CopyDestinationState) -> String {
        if state == .pausedByExpiration { return "Paused · Renew Plus to resume" }
        if state == .needsReconnect { return "Sign in again to continue" }
        if state == .quotaFull { return "Cloud storage full" }
        if multiCopy.isRepairing {
            return "Copying · \(confirmed.formatted()) of \(total.formatted())"
        }
        return "\(confirmed.formatted()) of \(total.formatted()) copied"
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
                            subtitle: "\(backedUpCount.formatted()) backed up",
                            dimmed: false,
                            statusText: "Primary",
                            statusTint: .secondary
                        )
                        .padding(.horizontal, DS.Spacing.md)
                        .padding(.vertical, DS.Spacing.sm)
                    }

                    if let secondary = multiCopy.secondaryDestination {
                        let state = MultiCopyPlan.effectiveState(for: secondary, isPlus: plus.isPlus)
                        let confirmed = min(multiCopy.verifiedSecondaryItemCount, backedUpCount)
                        let remaining = max(backedUpCount - confirmed, 0)
                        let status = MultiCopyCopy.secondaryStatus(state: state, isRepairing: multiCopy.isRepairing, remaining: remaining)

                        Divider().padding(.leading, 52)

                        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                            Button {
                                showAuditSheet = true
                            } label: {
                                MultiCopyDestinationRow(
                                    location: secondary.location,
                                    title: secondary.displayName,
                                    subtitle: "Second copy · \(confirmed.formatted()) of \(backedUpCount.formatted())",
                                    dimmed: state == .pausedByExpiration,
                                    statusText: status.text,
                                    statusTint: status.tint,
                                    showsChevron: true
                                )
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
            if let footer = MultiCopyCopy.footer(multiCopy: multiCopy) {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DS.Spacing.xxs)
                    .fixedSize(horizontal: false, vertical: true)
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
}

// MARK: - Shared Rows & Helpers

enum MultiCopyCopy {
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

    @MainActor static func footer(multiCopy: MultiCopyService) -> String? {
        if multiCopy.hasActiveSecondCopy {
            return "Free up space waits until both clouds confirm every part."
        }
        return nil
    }

    static func secondaryStatus(
        state: CopyDestinationState,
        isRepairing: Bool,
        remaining: Int
    ) -> (text: String, tint: Color) {
        switch state {
        case .pausedByExpiration: return ("Paused", .secondary)
        case .needsReconnect: return ("Reconnect", DS.ColorToken.attention)
        case .quotaFull: return ("Full", DS.ColorToken.destructive)
        case .rateLimited: return ("Waiting", DS.ColorToken.attention)
        case .active, .syncing:
            if isRepairing { return ("Copying…", .secondary) }
            if remaining == 0 { return ("Synced", DS.ColorToken.verified) }
            return ("\(remaining.formatted()) left", .secondary)
        }
    }

    static func icon(for location: LibraryLocation) -> String {
        switch location {
        case .telegram: return "paperplane"
        case .drive: return "externaldrive"
        case .dropbox: return "shippingbox"
        case .onedrive: return "icloud"
        case .s3, .webdav: return "server.rack"
        }
    }

    static func icon(for kind: StorageKind) -> String {
        switch kind {
        case .telegram: return "paperplane"
        case .drive: return "externaldrive"
        case .dropbox: return "shippingbox"
        case .onedrive: return "icloud"
        case .s3: return "externaldrive.badge.icloud"
        case .webdav: return "server.rack"
        default: return "icloud"
        }
    }

    static func ctaFillColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.43, green: 0.24, blue: 1.0) : DS.ColorToken.brand
    }
}

private struct MultiCopyDestinationRow: View {
    let location: LibraryLocation
    let title: String
    let subtitle: String
    let dimmed: Bool
    let statusText: String
    let statusTint: Color
    var showsChevron: Bool = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: MultiCopyCopy.icon(for: location))
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(dimmed ? .secondary : Color.primary.opacity(0.72))
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(dimmed ? .secondary : .primary)
                Text(subtitle)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            Text(statusText)
                .font(.subheadline)
                .foregroundStyle(statusTint)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
        .accessibilityElement(children: .combine)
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
        HStack(spacing: 14) {
            Image(systemName: needsRepair ? "exclamationmark.triangle" : "checkmark.shield")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(needsRepair ? DS.ColorToken.attention : Color.primary.opacity(0.72))
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Verify copies")
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
        .accessibilityElement(children: .combine)
    }
}

private struct MultiCopyAddRow: View {
    let targetName: String
    let showBadge: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.72))
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Add second copy")
                        .foregroundStyle(.primary)
                    if showBadge { PlusBadge() }
                }
                Text("Keep an encrypted copy in \(targetName)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
        .accessibilityElement(children: .combine)
    }
}

/// Native grouped setup sheet showing both the connected primary cloud and the second copy being added.
/// When the second cloud isn't signed in yet, opens the exact same `OnboardingView` sign-in flow used at initial
/// backup setup (Telegram phone/code/2FA or Google Sign-In), then immediately attaches Copy 2 once authenticated.
struct AddSecondCopySheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var tdAuth: TDService.AuthStep = AppEnvironment.shared.td.auth
    @State private var authObserverId: UUID?
    @State private var showProviderSignIn = false
    @State private var serverSetupKind: StorageKind?
    @State private var selectedTarget: StorageKind?

    private var primaryKind: StorageKind { multiCopy.primaryDestination?.location.kind ?? .telegram }
    private var primaryName: String { StorageWords(kind: primaryKind).name }

    private var availableTargets: [StorageKind] {
        var all: [StorageKind] = []
        if GoogleSignIn.oauth != nil { all.append(.drive) }
        if TDCredentials.load() != nil { all.append(.telegram) }
        if DropboxSignIn.oauth != nil { all.append(.dropbox) }
        if OneDriveSignIn.oauth != nil { all.append(.onedrive) }
        if PlusReleaseFlags.s3Storage { all.append(.s3) }
        if PlusReleaseFlags.webdavStorage { all.append(.webdav) }
        return MultiCopyPlan.candidateSecondaryKinds(for: primaryKind, available: all)
    }

    private var targetKind: StorageKind {
        if let selectedTarget, availableTargets.contains(selectedTarget) { return selectedTarget }
        if let preferred = multiCopy.targetSecondCopyKind, availableTargets.contains(preferred) { return preferred }
        return availableTargets.first ?? .drive
    }
    private var targetName: String { StorageWords(kind: targetKind).name }
    private var isTelegramTarget: Bool { targetKind == .telegram }
    private var libraryIsEncrypted: Bool { AppEnvironment.shared.library.isEncrypted }

    private func isProviderAvailable(_ kind: StorageKind) -> Bool {
        switch kind {
        case .telegram: TDCredentials.load() != nil
        case .drive: GoogleSignIn.oauth != nil
        case .dropbox: DropboxSignIn.oauth != nil
        case .onedrive: OneDriveSignIn.oauth != nil
        case .s3: PlusReleaseFlags.s3Storage
        case .webdav: PlusReleaseFlags.webdavStorage
        case .lelvoCloud: false
        }
    }

    private func isProviderSignedIn(_ kind: StorageKind) -> Bool {
        switch kind {
        case .telegram: tdAuth == .ready
        case .drive: GoogleSignIn.isSignedIn
        case .dropbox: DropboxSignIn.isSignedIn
        case .onedrive: OneDriveSignIn.isSignedIn
        case .s3: S3ConnectionService.shared.isConfigured
        case .webdav: WebDAVConnectionService.shared.isConfigured
        case .lelvoCloud: false
        }
    }

    private func rowTitle(for kind: StorageKind) -> String {
        switch kind {
        case .s3: "Cloud Storage (S3)"
        case .webdav: "Personal Server (WebDAV)"
        default: StorageWords(kind: kind).name
        }
    }

    private func rowSubtitle(for kind: StorageKind, signedIn: Bool) -> String {
        if signedIn {
            return (kind == .s3 || kind == .webdav) ? "Connected" : "Signed in"
        }
        switch kind {
        case .s3: return "Cloudflare R2, Backblaze B2, S3, or MinIO"
        case .webdav: return "Nextcloud, Synology NAS, or server IP"
        default: return "Sign in to connect"
        }
    }

    private var providerAvailable: Bool { isProviderAvailable(targetKind) }
    private var targetSignedIn: Bool { isProviderSignedIn(targetKind) }

    private var primaryButtonEnabled: Bool {
        libraryIsEncrypted && providerAvailable && !multiCopy.isConnecting
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(availableTargets, id: \.self) { kind in
                        let isSelected = kind == targetKind
                        let signedIn = isProviderSignedIn(kind)
                        Button {
                            Haptics.selection()
                            selectedTarget = kind
                            if kind == .telegram && TDCredentials.load() != nil {
                                let td = AppEnvironment.shared.td
                                if !td.isReady && (td.auth == .closed || td.auth == .needsCredentials) { td.start() }
                            }
                        } label: {
                            HStack(spacing: 14) {
                                StorageProviderIcon(kind: kind, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rowTitle(for: kind))
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(rowSubtitle(for: kind, signedIn: signedIn))
                                        .font(.footnote)
                                        .foregroundStyle(signedIn ? DS.ColorToken.verified : .secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DS.ColorToken.brand)
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Choose second copy")
                } footer: {
                    Text("Encrypted files copy automatically from \(primaryName) using your same passphrase and recovery key. Free up space waits until both clouds confirm every file.")
                }

                if !libraryIsEncrypted {
                    Section {
                        Label("Second-copy backups are always end-to-end encrypted. Switch to an encrypted library to add a second copy.",
                              systemImage: "lock.trianglebadge.exclamationmark")
                            .font(.subheadline)
                            .foregroundStyle(DS.ColorToken.attention)
                    }
                }

                if let err = multiCopy.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(DS.ColorToken.destructive)
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Add Second Copy")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .safeAreaInset(edge: .bottom) {
                bottomBar
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(multiCopy.isConnecting)
                }
            }
            .navigationDestination(item: $serverSetupKind) { kind in
                if kind == .s3 {
                    S3SetupView(embeddedInNavigation: true) {
                        serverSetupKind = nil
                        Task { await connectTargetAndFinish() }
                    }
                } else {
                    WebDAVSetupView(embeddedInNavigation: true) {
                        serverSetupKind = nil
                        Task { await connectTargetAndFinish() }
                    }
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showProviderSignIn) {
                providerSignInFlow
            }
            #else
            .sheet(isPresented: $showProviderSignIn) {
                providerSignInFlow
            }
            #endif
            .onAppear {
                multiCopy.errorMessage = nil
                guard availableTargets.contains(.telegram) && TDCredentials.load() != nil else { return }
                let td = AppEnvironment.shared.td
                authObserverId = td.observeAuth { step in
                    Task { @MainActor in tdAuth = step }
                }
                if isTelegramTarget && !td.isReady && (td.auth == .closed || td.auth == .needsCredentials) {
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
        #if os(iOS)
        .presentationBackground(Color(.systemGroupedBackground))
        #endif
        .interactiveDismissDisabled(multiCopy.isConnecting)
        .macSheetSize(width: 460, height: 560)
    }

    private var providerSignInFlow: some View {
        OnboardingView(
            signInOnly: true,
            forcedStorageKind: targetKind,
            onLeave: { showProviderSignIn = false },
            onAuthenticated: {
                showProviderSignIn = false
                Task { await connectTargetAndFinish() }
            }
        )
        .environmentObject(app)
    }

    private func connectTargetAndFinish() async {
        switch targetKind {
        case .telegram:
            await multiCopy.connectTelegramSecondCopy(startMirroring: true)
        case .drive:
            await multiCopy.connectGoogleDriveSecondCopy(startMirroring: true)
        case .dropbox, .onedrive, .s3, .webdav:
            await multiCopy.connectCloudSecondCopy(kind: targetKind, startMirroring: true)
        case .lelvoCloud:
            break
        }
        if multiCopy.secondaryDestination != nil {
            Haptics.success()
            dismiss()
        }
    }

    private var primaryButtonTitle: String {
        if multiCopy.isConnecting {
            return "Connecting \(targetName)…"
        }
        if targetSignedIn {
            return "Connect \(targetName) & Start Copying"
        }
        if targetKind == .s3 || targetKind == .webdav {
            return "Set up \(rowTitle(for: targetKind))"
        }
        return "Sign in to \(targetName)"
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                Haptics.selection()
                if !targetSignedIn {
                    if targetKind == .s3 || targetKind == .webdav {
                        serverSetupKind = targetKind
                    } else {
                        showProviderSignIn = true
                    }
                } else {
                    Task { await connectTargetAndFinish() }
                }
            } label: {
                let fill = DS.ColorToken.brand
                HStack(spacing: DS.Spacing.xs) {
                    if multiCopy.isConnecting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(primaryButtonTitle)
                        .font(.headline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
                .foregroundStyle(.white)
                .background(
                    primaryButtonEnabled ? fill : fill.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!primaryButtonEnabled)
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.vertical, DS.Spacing.sm)
        }
        #if os(iOS)
        .background(Color(.systemGroupedBackground))
        #else
        .background(.bar)
        #endif
    }

    private func cloudRow(
        kind: StorageKind,
        title: String,
        subtitle: String,
        status: String,
        statusTint: Color,
        connected: Bool
    ) -> some View {
        HStack(spacing: 14) {
            StorageProviderIcon(kind: kind, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                if connected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                }
                Text(status)
                    .font(.subheadline)
            }
            .foregroundStyle(statusTint)
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 46 }
        .accessibilityElement(children: .combine)
    }

    private func benefitRow(_ symbol: String, _ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.72))
                .frame(width: 24, height: 24)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
        .accessibilityElement(children: .combine)
    }
}

/// Native pushed Second Copy detail screen (`< Backup` or `< Settings`).
/// Replaces the old modal Verify Copies sheet with one clean, responsive Apple Settings-style screen.
struct SecondCopyView: View {
    let backedUpCount: Int

    @ObservedObject private var multiCopy = MultiCopyService.shared
    @ObservedObject private var plus = PlusStore.shared
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDisconnect = false
    @State private var showProviderReconnect = false
    @State private var showPaywall = false

    private var secondary: CopyDestination? { multiCopy.secondaryDestination }
    private var secondaryKind: StorageKind { secondary?.location.kind ?? .drive }
    private var state: CopyDestinationState {
        guard let secondary else { return .active }
        return MultiCopyPlan.effectiveState(for: secondary, isPlus: plus.isPlus)
    }
    private var confirmedCount: Int { min(multiCopy.verifiedSecondaryItemCount, backedUpCount) }
    private var remainingCount: Int { max(backedUpCount - confirmedCount, 0) }

    var body: some View {
        Form {
            Section {
                if let primary = multiCopy.primaryDestination {
                    LabeledContent {
                        Text("\(backedUpCount.formatted()) items")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } label: {
                        Label(primary.displayName, systemImage: MultiCopyCopy.icon(for: primary.location))
                    }
                }

                if let secondary {
                    LabeledContent {
                        if multiCopy.isRepairing {
                            Text("Copying…")
                                .foregroundStyle(.secondary)
                        } else {
                            let st = MultiCopyCopy.secondaryStatus(state: state, isRepairing: false, remaining: remainingCount)
                            Text(st.text)
                                .monospacedDigit()
                                .foregroundStyle(st.tint)
                        }
                    } label: {
                        Label(secondary.displayName, systemImage: MultiCopyCopy.icon(for: secondary.location))
                    }

                    LabeledContent("Confirmed on both") {
                        Text("\(confirmedCount.formatted()) of \(backedUpCount.formatted())")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    if multiCopy.isRepairing {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: Double(confirmedCount), total: Double(max(backedUpCount, 1))) {
                                HStack {
                                    Text("\(confirmedCount.formatted()) of \(backedUpCount.formatted()) copied")
                                        .font(.subheadline.monospacedDigit())
                                    Spacer()
                                    if let shortEta = multiCopy.shortOverallTimeLeft {
                                        Text(shortEta).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    } else if multiCopy.isLongRun {
                                        Text(multiCopy.longRunLabel).font(.caption).foregroundStyle(.secondary)
                                    } else if multiCopy.isEstimatingTime {
                                        Text("Estimating…").font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text("\(remainingCount.formatted()) left").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .tint(DS.ColorToken.brand)

                            if let notice = multiCopy.notice {
                                Label(notice, systemImage: "hourglass")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }

                            if let lead = multiCopy.lanes.sorted(by: { $0.key < $1.key }).first {
                                let lane = lead.value
                                let others = multiCopy.lanes.count - 1
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.up.circle").foregroundStyle(.tint)
                                        Text(lane.name).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        if lane.total > 0 {
                                            if lane.sent >= lane.total {
                                                Text("Finishing…").font(.caption).foregroundStyle(.secondary)
                                            } else {
                                                Text("\(Format.bytes(lane.sent)) of \(Format.bytes(lane.total))")
                                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                            }
                                        } else {
                                            Text(lane.stage == "downloading" ? "Downloading…" : "Preparing…")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .font(.footnote)
                                    ProgressView(value: lane.total > 0 ? Double(min(lane.sent, lane.total)) : 0,
                                                 total: Double(max(lane.total, 1)))
                                        .tint(DS.ColorToken.brand)
                                        .animation(.linear(duration: 0.25), value: lane.sent)
                                    let leftText = multiCopy.secondsLeft[lead.key].flatMap { $0 >= 20 ? Format.timeLeft($0) : nil }
                                    let moreText = others > 0 ? "+\(others) more copying" : nil
                                    let subline = [moreText, leftText].compactMap { $0 }.joined(separator: " · ")
                                    if !subline.isEmpty {
                                        Text(subline).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("Destinations")
            } footer: {
                Text("Both clouds share the same recovery key. Free up space waits until both confirm every part.")
            }

            if state == .pausedByExpiration {
                Section {
                    Label("Your second copy stays viewable and exportable. Renew Plus to resume copying.", systemImage: "info.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Renew Lelvo Plus") { showPaywall = true }
                }
            } else if state == .needsReconnect {
                let name = multiCopy.secondaryProviderName
                Section {
                    Label("Sign in to \(name) again to check and copy files to your second cloud.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(DS.ColorToken.attention)
                    Button("Reconnect \(name)") {
                        if (secondaryKind == .telegram && !AppEnvironment.shared.td.isReady)
                            || (secondaryKind == .drive && !GoogleSignIn.isSignedIn)
                            || (secondaryKind == .dropbox && !DropboxSignIn.isSignedIn)
                            || (secondaryKind == .onedrive && !OneDriveSignIn.isSignedIn) {
                            showProviderReconnect = true
                        } else {
                            Task { await multiCopy.reconnectSecondary() }
                        }
                    }
                }
            } else if state == .quotaFull {
                let name = multiCopy.secondaryProviderName
                Section {
                    Label("\(name) is full. Free up space there, then verify again to resume copying.", systemImage: "externaldrive.badge.exclamationmark")
                        .font(.subheadline)
                        .foregroundStyle(DS.ColorToken.destructive)
                }
            } else {
                Section {
                    if multiCopy.isRepairing {
                        Button("Pause copying", role: .destructive) {
                            Haptics.selection()
                            multiCopy.stopMirroring(userInitiated: true)
                        }
                    } else if remainingCount > 0 {
                        Button {
                            Haptics.selection()
                            Task { await multiCopy.startMirroringNow() }
                        } label: {
                            HStack {
                                Text(multiCopy.isPausedByUser
                                     ? "Resume copying (\(remainingCount.formatted()) left)"
                                     : "Copy \(remainingCount.formatted()) remaining \(remainingCount == 1 ? "item" : "items")")
                                Spacer()
                                if multiCopy.isAuditing || multiCopy.isStartingCopy { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(multiCopy.isAuditing || multiCopy.isStartingCopy)
                    }

                    Button {
                        Haptics.selection()
                        Task { await multiCopy.runIntegrityAudit() }
                    } label: {
                        HStack {
                            Text(multiCopy.isAuditing ? "Checking both copies…" : "Verify both copies")
                            Spacer()
                            if multiCopy.isAuditing { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(multiCopy.isAuditing || multiCopy.isRepairing)
                } footer: {
                    if let err = multiCopy.errorMessage {
                        Text(err).foregroundStyle(DS.ColorToken.destructive)
                    } else if let last = multiCopy.lastCheckedDate {
                        Text("Last verified \(Format.relative(last)). Copying transfers encrypted files directly between your clouds.")
                    } else {
                        Text("Copying transfers encrypted files directly between your clouds, even if photos were removed from this \(Device.name).")
                    }
                }
            }

            Section {
                Button("Disconnect second copy", role: .destructive) {
                    confirmDisconnect = true
                }
                .disabled(multiCopy.isRepairing)
            } footer: {
                Text("Files already stored in both clouds stay untouched.")
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Second Copy")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .multiCopy)
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showProviderReconnect) {
            reconnectSignInFlow
        }
        #else
        .sheet(isPresented: $showProviderReconnect) {
            reconnectSignInFlow
        }
        #endif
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

    private var reconnectSignInFlow: some View {
        OnboardingView(
            signInOnly: true,
            forcedStorageKind: secondaryKind,
            onLeave: { showProviderReconnect = false },
            onAuthenticated: {
                showProviderReconnect = false
                Task { await multiCopy.reconnectSecondary() }
            }
        )
        .environmentObject(app)
    }
}

/// Modal wrapper used by macOS `MultiCopyDestinationsCard`.
struct IntegrityAuditSheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SecondCopyView(backedUpCount: max(multiCopy.lastAuditReport?.checkedItemCount ?? 0, multiCopy.verifiedSecondaryItemCount))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .macSheetSize(width: 460, height: 520)
    }
}
