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
                    subtitle: "\(backedUpCount.formatted()) backed up",
                    dimmed: false,
                    statusText: "Primary",
                    statusTint: .secondary
                )
            }

            if let secondary = multiCopy.secondaryDestination {
                let state = MultiCopyPlan.effectiveState(for: secondary, isPlus: plus.isPlus)
                let confirmed = min(multiCopy.verifiedSecondaryItemCount, backedUpCount)
                let remaining = max(backedUpCount - confirmed, 0)
                let status = MultiCopyCopy.secondaryStatus(state: state, isRepairing: multiCopy.isRepairing, remaining: remaining)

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

                if state == .pausedByExpiration {
                    Button {
                        showPaywall = true
                    } label: {
                        Label("Your second copy stays viewable and exportable. Renew Plus to resume copying.", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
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
            if let footer = MultiCopyCopy.footer(multiCopy: multiCopy) {
                Text(footer)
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
        case .s3: return "server.rack"
        }
    }

    static func icon(for kind: StorageKind) -> String {
        switch kind {
        case .telegram: return "paperplane"
        case .drive: return "externaldrive"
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
/// When Telegram sign-in is needed, pushes a dedicated Apple-native sign-in screen instead of cramming raw inputs
/// into the overview sheet.
struct AddSecondCopySheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var tdAuth: TDService.AuthStep = AppEnvironment.shared.td.auth
    @State private var authObserverId: UUID?
    @State private var showTelegramSignIn = false

    private var primaryKind: StorageKind { multiCopy.primaryDestination?.location.kind ?? .telegram }
    private var primaryName: String {
        switch primaryKind {
        case .drive: return "Google Drive"
        case .telegram: return "Telegram"
        default: return multiCopy.primaryDestination?.displayName ?? "Primary cloud"
        }
    }
    private var targetKind: StorageKind { multiCopy.targetSecondCopyKind ?? .drive }
    private var isTelegramTarget: Bool { targetKind == .telegram }
    private var libraryIsEncrypted: Bool { AppEnvironment.shared.library.isEncrypted }

    private var providerAvailable: Bool {
        isTelegramTarget ? (TDCredentials.load() != nil) : (GoogleSignIn.oauth != nil)
    }

    private var telegramSignedIn: Bool { tdAuth == .ready }

    private var primaryButtonEnabled: Bool {
        libraryIsEncrypted && providerAvailable && !multiCopy.isConnecting
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    cloudRow(
                        kind: primaryKind,
                        title: primaryName,
                        subtitle: "Primary library",
                        status: "Connected",
                        statusTint: DS.ColorToken.verified,
                        connected: true
                    )

                    cloudRow(
                        kind: targetKind,
                        title: isTelegramTarget ? "Telegram" : "Google Drive",
                        subtitle: "Second copy",
                        status: targetStatusText,
                        statusTint: targetStatusTint,
                        connected: isTelegramTarget ? telegramSignedIn : GoogleSignIn.isSignedIn
                    )
                } header: {
                    Text("Backup destinations")
                } footer: {
                    Text(isTelegramTarget
                         ? "Lelvo creates a separate private channel in your Telegram account using the same encryption key."
                         : "Lelvo only accesses the encrypted folder it creates in your Google Drive.")
                }

                if !libraryIsEncrypted {
                    Section {
                        Label("Second-copy backups are always end-to-end encrypted. Switch to an encrypted library to add a second copy.",
                              systemImage: "lock.trianglebadge.exclamationmark")
                            .font(.subheadline)
                            .foregroundStyle(DS.ColorToken.attention)
                    }
                }

                Section("How two-copy backup works") {
                    benefitRow("lock.fill", "Same recovery key", "Encrypted on this \(Device.name) before upload. One key unlocks either cloud.")
                    benefitRow("checkmark.shield.fill", "Free Up Space waits for both", "Photos stay on this \(Device.name) until both clouds confirm every part.")
                    benefitRow("arrow.triangle.2.circlepath", "Independent restore", "If one account becomes unavailable, restore your library from the other.")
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
            .navigationDestination(isPresented: $showTelegramSignIn) {
                TelegramSecondCopySignInView {
                    await multiCopy.connectTelegramSecondCopy(startMirroring: true)
                    if multiCopy.secondaryDestination != nil {
                        Haptics.success()
                        dismiss()
                    }
                }
            }
            .onAppear {
                multiCopy.errorMessage = nil
                guard isTelegramTarget && TDCredentials.load() != nil else { return }
                let td = AppEnvironment.shared.td
                authObserverId = td.observeAuth { step in
                    Task { @MainActor in tdAuth = step }
                }
                if !td.isReady && (td.auth == .closed || td.auth == .needsCredentials) {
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
        .interactiveDismissDisabled(multiCopy.isConnecting)
        .macSheetSize(width: 460, height: 540)
    }

    private var targetStatusText: String {
        guard providerAvailable else { return "Unavailable" }
        if isTelegramTarget {
            switch tdAuth {
            case .ready: return "Signed in"
            case .starting, .closed, .needsCredentials: return "Checking…"
            default: return "Not signed in"
            }
        }
        return GoogleSignIn.isSignedIn ? "Signed in" : "Not connected"
    }

    private var targetStatusTint: Color {
        guard providerAvailable else { return .secondary }
        if isTelegramTarget {
            return telegramSignedIn ? DS.ColorToken.verified : .secondary
        }
        return GoogleSignIn.isSignedIn ? DS.ColorToken.verified : .secondary
    }

    private var primaryButtonTitle: String {
        if multiCopy.isConnecting {
            return isTelegramTarget ? "Connecting Telegram…" : "Connecting Google Drive…"
        }
        if isTelegramTarget {
            return telegramSignedIn ? "Connect Telegram & Start Copying" : "Sign in to Telegram"
        }
        return GoogleSignIn.isSignedIn ? "Connect Google Drive & Start Copying" : "Sign in to Google Drive"
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                Haptics.selection()
                if isTelegramTarget && !telegramSignedIn {
                    showTelegramSignIn = true
                } else {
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
                }
            } label: {
                let fill = MultiCopyCopy.ctaFillColor(for: colorScheme)
                HStack(spacing: DS.Spacing.xs) {
                    if multiCopy.isConnecting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(primaryButtonTitle)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
                .foregroundStyle(.white)
                .background(
                    primaryButtonEnabled ? fill : fill.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!primaryButtonEnabled)
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.vertical, DS.Spacing.md)
        }
        .background(.bar)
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
            Image(systemName: MultiCopyCopy.icon(for: kind))
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.72))
                .frame(width: 24, height: 24)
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
        .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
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

/// Dedicated native Apple sign-in screen pushed from `AddSecondCopySheet` or `IntegrityAuditSheet` when the user
/// wants to attach or reconnect Telegram as Copy 2 while Google Drive is their primary library.
private struct TelegramSecondCopySignInView: View {
    let onReady: () async -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var tdAuth: TDService.AuthStep = AppEnvironment.shared.td.auth
    @State private var authObserverId: UUID?
    @State private var dialCode = Countries.defaultDialCode
    @State private var nationalNumber = ""
    @State private var codeInput = ""
    @State private var passwordInput = ""
    @State private var busy = false
    @State private var finishing = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private enum Field { case phone, code, password }

    private var fullPhone: String {
        let digits = nationalNumber.filter { $0.isNumber }
        let prefix = dialCode.hasPrefix("+") ? dialCode : "+\(dialCode)"
        return "\(prefix)\(digits)"
    }

    var body: some View {
        Form {
            switch tdAuth {
            case .ready:
                Section {
                    HStack(spacing: DS.Spacing.sm) {
                        ProgressView()
                        Text("Creating Telegram second copy…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

            case .starting, .closed, .needsCredentials, .loggingOut:
                Section {
                    HStack(spacing: DS.Spacing.sm) {
                        ProgressView()
                        Text("Connecting to Telegram…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

            case .waitPhone:
                Section {
                    HStack(spacing: DS.Spacing.sm) {
                        TextField("+1", text: $dialCode)
                            #if os(iOS)
                            .keyboardType(.phonePad)
                            #endif
                            .frame(width: 64)
                            .multilineTextAlignment(.center)
                            .disabled(busy)
                        Divider()
                        TextField("Phone number", text: $nationalNumber)
                            #if os(iOS)
                            .keyboardType(.phonePad)
                            .textContentType(.telephoneNumber)
                            #endif
                            .focused($focusedField, equals: .phone)
                            .disabled(busy)
                            .onSubmit { submitPhone() }
                    }
                } header: {
                    Text("Telegram phone number")
                } footer: {
                    Text("Telegram will send a login code to your Telegram app or via SMS.")
                }

            case .waitCode(let info, _, _, let resend):
                Section {
                    TextField("Login code", text: $codeInput)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        #endif
                        .focused($focusedField, equals: .code)
                        .disabled(busy)
                        .onSubmit { submitCode() }

                    if let resend {
                        Button(resend.label) {
                            Task {
                                errorMessage = nil
                                do { try await AppEnvironment.shared.td.resendCode() }
                                catch { errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't resend code." }
                            }
                        }
                        .disabled(busy)
                    }
                } header: {
                    Text("Verification code")
                } footer: {
                    Text(info.isEmpty ? "Enter the code Telegram sent to \(fullPhone)." : info)
                }

            case .waitPassword(let hint):
                Section {
                    SecureField("Two-step password", text: $passwordInput)
                        .focused($focusedField, equals: .password)
                        .disabled(busy)
                        .onSubmit { submitPassword() }
                } header: {
                    Text("Two-step verification")
                } footer: {
                    Text(hint.isEmpty ? "Enter your Telegram cloud password." : "Hint: \(hint)")
                }

            case .waitOtherDevice(let link):
                Section("Confirm on another device") {
                    Text("Open Telegram on a device where you're signed in and approve this login.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !link.isEmpty {
                        Text(link).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }

            default:
                Section {
                    Text("Open the Telegram app to finish setting up your account, then try again.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(DS.ColorToken.destructive)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Sign in to Telegram")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom) {
            if let action = currentAction {
                VStack(spacing: 0) {
                    Divider()
                    Button(action: action.run) {
                        let fill = MultiCopyCopy.ctaFillColor(for: colorScheme)
                        HStack(spacing: DS.Spacing.xs) {
                            if busy { ProgressView().controlSize(.small).tint(.white) }
                            Text(busy ? action.busyTitle : action.title)
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 50)
                        .foregroundStyle(.white)
                        .background(
                            action.enabled && !busy ? fill : fill.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!action.enabled || busy)
                    .padding(.horizontal, DS.Spacing.lg)
                    .padding(.vertical, DS.Spacing.md)
                }
                .background(.bar)
            }
        }
        .onAppear {
            let td = AppEnvironment.shared.td
            authObserverId = td.observeAuth { step in
                Task { @MainActor in
                    tdAuth = step
                    switch step {
                    case .waitPhone: focusedField = .phone
                    case .waitCode: focusedField = .code
                    case .waitPassword: focusedField = .password
                    case .ready: triggerFinishIfNeeded()
                    default: break
                    }
                }
            }
            if !td.isReady && (td.auth == .closed || td.auth == .needsCredentials) {
                td.start()
            } else if td.isReady {
                triggerFinishIfNeeded()
            }
        }
        .onDisappear {
            if let id = authObserverId {
                AppEnvironment.shared.td.removeObserver(id)
                authObserverId = nil
            }
        }
    }

    private struct StepAction {
        let title: String
        let busyTitle: String
        let enabled: Bool
        let run: () -> Void
    }

    private var currentAction: StepAction? {
        switch tdAuth {
        case .waitPhone:
            return StepAction(
                title: "Send code",
                busyTitle: "Sending code…",
                enabled: nationalNumber.filter(\.isNumber).count >= 5,
                run: submitPhone
            )
        case .waitCode:
            return StepAction(
                title: "Verify code",
                busyTitle: "Checking code…",
                enabled: !codeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                run: submitCode
            )
        case .waitPassword:
            return StepAction(
                title: "Continue",
                busyTitle: "Signing in…",
                enabled: !passwordInput.isEmpty,
                run: submitPassword
            )
        default:
            return nil
        }
    }

    private func triggerFinishIfNeeded() {
        guard !finishing else { return }
        finishing = true
        Task {
            await onReady()
            finishing = false
        }
    }

    private func submitPhone() {
        let phone = fullPhone
        guard nationalNumber.filter(\.isNumber).count >= 5 else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await AppEnvironment.shared.td.submitPhone(phone)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't send the code. Check the number and try again."
            }
        }
    }

    private func submitCode() {
        let code = codeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await AppEnvironment.shared.td.submitCode(code)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "That code wasn't accepted. Try again."
            }
        }
    }

    private func submitPassword() {
        let pwd = passwordInput
        guard !pwd.isEmpty else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await AppEnvironment.shared.td.submitPassword(pwd)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? "That password wasn't accepted. Try again."
            }
        }
    }
}

/// Native grouped copy verification & repair sheet.
struct IntegrityAuditSheet: View {
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDisconnect = false
    @State private var showTelegramReconnect = false

    private var needsReconnect: Bool { multiCopy.secondaryDestination?.state == .needsReconnect }
    private var isTelegramSecondary: Bool { multiCopy.secondaryDestination?.location.kind == .telegram }
    private var quotaFull: Bool { multiCopy.secondaryDestination?.state == .quotaFull }

    var body: some View {
        NavigationStack {
            Form {
                if needsReconnect {
                    let name = multiCopy.secondaryProviderName
                    Section {
                        Label("Sign in to \(name) again to check and copy files to your second cloud.", systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(DS.ColorToken.attention)
                        Button("Reconnect \(name)") {
                            if isTelegramSecondary && !AppEnvironment.shared.td.isReady {
                                showTelegramReconnect = true
                            } else {
                                Task { await multiCopy.reconnectSecondary() }
                            }
                        }
                    } header: { Text("Connection needed") }
                } else if quotaFull {
                    let name = multiCopy.secondaryProviderName
                    Section {
                        Label("\(name) is full. Free up space there, then verify again to resume copying.", systemImage: "externaldrive.badge.exclamationmark")
                            .font(.subheadline)
                            .foregroundStyle(DS.ColorToken.destructive)
                    } header: { Text("Storage full") }
                }

                Section {
                    if let report = multiCopy.lastAuditReport {
                        let n = report.repairActions.count
                        LabeledContent("Status") {
                            Text(report.isHealthy ? "Verified" : "\(n.formatted()) to copy")
                                .foregroundStyle(report.isHealthy ? DS.ColorToken.verified : DS.ColorToken.attention)
                        }
                        LabeledContent("Confirmed on both") {
                            Text("\(report.healthyItemCount.formatted()) of \(report.checkedItemCount.formatted())")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    } else if multiCopy.isAuditing {
                        HStack(spacing: DS.Spacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Checking both copies…")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let progress = multiCopy.mirrorProgress, progress.total > 0 {
                        MultiCopyProgressStrip(done: progress.done, total: progress.total) {
                            multiCopy.stopMirroring()
                        }
                    }
                } header: {
                    Text("Copy status")
                } footer: {
                    Text("Repair copies encrypted files directly between your clouds, even if the original photo is no longer on this \(Device.name).")
                }

                Section {
                    if !needsReconnect, let report = multiCopy.lastAuditReport, !report.repairActions.isEmpty, multiCopy.mirrorProgress == nil {
                        let n = report.repairActions.count
                        Button {
                            Task { await multiCopy.repairMissingParts() }
                        } label: {
                            HStack {
                                Text(multiCopy.isRepairing ? "Copying…" : "Copy \(n.formatted()) missing \(n == 1 ? "item" : "items")")
                                Spacer()
                                if multiCopy.isRepairing { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(multiCopy.isRepairing || multiCopy.isAuditing)
                    }

                    Button {
                        Task { await multiCopy.runIntegrityAudit() }
                    } label: {
                        HStack {
                            Text(multiCopy.isAuditing ? "Checking copies…" : "Verify copies now")
                            Spacer()
                            if multiCopy.isAuditing { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(multiCopy.isAuditing || multiCopy.isRepairing)
                }

                if let status = multiCopy.statusMessage {
                    Section {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let err = multiCopy.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(DS.ColorToken.destructive)
                    }
                }

                Section {
                    Button("Disconnect second copy", role: .destructive) {
                        confirmDisconnect = true
                    }
                } footer: {
                    Text("Existing files in both clouds stay untouched.")
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Verify Copies")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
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
            .navigationDestination(isPresented: $showTelegramReconnect) {
                TelegramSecondCopySignInView {
                    await multiCopy.reconnectSecondary()
                    showTelegramReconnect = false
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
        .macSheetSize(width: 460, height: 520)
    }
}
