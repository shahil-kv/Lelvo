import SwiftUI
import LelvoCore

/// Shows a new recovery key once. Nothing in Lelvo or Telegram keeps a readable copy, so the user has to save it now.
struct RecoveryKeyView: View {
    let key: RecoveryKey
    var initiallySavedToCloud = false
    var doneTitle: String? = nil
    var libraryTitle: String = AppEnvironment.shared.library.currentTitle
    var shortId: String? = AppEnvironment.shared.library.location?.shortId
    let onDone: () -> Void
    @State private var copied = false
    @State private var savedToCloud = false
    @State private var cloudSaveFailed = false
    @State private var cloudBounce = 0
    @State private var confirmingOfflineCopy = false
    #if os(iOS)
    @State private var recoverySheetURL: URL?
    #endif

    private var isSavedToCloud: Bool { initiallySavedToCloud || savedToCloud }

    private var canSaveToCloud: Bool {
        KeychainStore.isCloudBackupAvailable && AppEnvironment.shared.library.location != nil
    }

    private var primaryButtonTitle: String {
        if let doneTitle { return doneTitle }
        if initiallySavedToCloud { return "Done" }
        return isSavedToCloud ? "Continue" : "I've saved it"
    }

    /// Groups of four, arranged into three balanced rows (4 + 4 + remaining) so there is never an orphan chip.
    private var keyLines: [String] {
        let groups = key.groups
        guard groups.count > 8 else { return [groups.joined(separator: "-")] }
        let line1 = groups[0..<4].joined(separator: "-")
        let line2 = groups[4..<8].joined(separator: "-")
        let line3 = groups[8...].joined(separator: "-")
        return [line1, line2, line3]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: DS.Spacing.xs) {
                    LelvoLockMark(
                        height: 48,
                        tint: isSavedToCloud ? DS.ColorToken.verified : DS.ColorToken.brand,
                        badgeSymbol: isSavedToCloud ? "checkmark" : "key.fill"
                    )
                    Text("Your recovery key")
                        .font(.title2.weight(.bold))
                        .padding(.top, 2)
                    Text("If you forget your passphrase or switch devices, this key is the only way back into your photos.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, DS.Spacing.sm)
                .animation(Motion.tap, value: isSavedToCloud)

                // Clean Apple-style monospace key card with compact side-by-side Copy & Save PDF actions.
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        ForEach(Array(keyLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.callout, design: .monospaced).weight(.semibold))
                                .foregroundStyle(.primary)
                                .tracking(0.6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .padding(.horizontal, 14)
                    .textSelection(.enabled)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Recovery key")
                    .accessibilityValue(key.text.replacingOccurrences(of: "-", with: " "))

                    Divider()

                    HStack(spacing: 0) {
                        Button {
                            PlatformActions.copySecret(key.text)
                            copied = true
                            Haptics.success()
                        } label: {
                            Label(copied ? "Copied" : "Copy key", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.medium))
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(copied ? DS.ColorToken.verified : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        #if os(iOS)
                        if let pdfURL = recoverySheetURL {
                            Divider().frame(height: 22)
                            ShareLink(item: pdfURL) {
                                Label("Save PDF", systemImage: "doc.richtext")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        #endif
                    }
                }
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                )

                if canSaveToCloud {
                    cloudBackupCard
                }

                Text("Keep a copy in a password manager or on paper. If you lose both your passphrase and recovery key, neither Lelvo nor \(StorageWords.current.name) can recover your photos.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                PrimaryCapsuleButton(title: primaryButtonTitle) {
                    if isSavedToCloud {
                        onDone()
                    } else {
                        confirmingOfflineCopy = true
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .background(.bar)
        }
        .sheet(isPresented: $confirmingOfflineCopy) {
            ConfirmRecoveryKeySheet(
                key: key,
                canSaveToCloud: canSaveToCloud,
                onSaveToCloud: {
                    if saveToCloud() {
                        confirmingOfflineCopy = false
                        onDone()
                    }
                },
                onConfirmed: {
                    confirmingOfflineCopy = false
                    onDone()
                }
            )
        }
        #if os(iOS)
        .task(id: key.text) {
            let text = key.text
            let qr = key.qrPayload(shortId: shortId)
            let provider = StorageWords.current.name
            let title = libraryTitle
            let idSuffix = shortId
            let url = await Task.detached(priority: .utility) {
                RecoverySheetPDF.make(keyText: text, qrPayload: qr, providerName: provider, libraryTitle: title, shortId: idSuffix)
            }.value
            recoverySheetURL = url
        }
        #endif
    }

    /// Clean, single-row Apple grouped iCloud Keychain backup action (replaces the oversized purple box).
    private var cloudBackupCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: isSavedToCloud ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSavedToCloud ? DS.ColorToken.verified : DS.ColorToken.brand)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: cloudBounce)
                    .frame(width: 36, height: 36)
                    .background((isSavedToCloud ? DS.ColorToken.verified.opacity(0.14) : DS.ColorToken.brandSoft), in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isSavedToCloud ? "Saved to iCloud Keychain" : "Save to iCloud Keychain")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(isSavedToCloud
                         ? "Encrypted by Apple for one-tap recovery"
                         : "Recommended · Encrypted by Apple")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                if isSavedToCloud {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(DS.ColorToken.verified)
                } else {
                    Button("Save") {
                        _ = saveToCloud()
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(DS.ColorToken.brandFill, in: Capsule())
                    .foregroundStyle(.white)
                    .buttonStyle(.plain)
                }
            }

            if cloudSaveFailed {
                Text("Couldn't save to iCloud Keychain. Make sure iCloud Keychain is on in Settings, or copy the key above.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
        )
        .animation(Motion.tap, value: isSavedToCloud)
    }

    @discardableResult
    private func saveToCloud() -> Bool {
        cloudSaveFailed = false
        if AppEnvironment.shared.library.saveCloudRecoveryKey(key) {
            savedToCloud = true
            cloudBounce += 1
            Haptics.success()
            return true
        } else {
            cloudSaveFailed = true
            Haptics.error()
            return false
        }
    }
}

/// Resets a forgotten passphrase using the library's 52-character recovery key (or an opt-in iCloud Keychain copy),
/// updating the library header and leaving the library unlocked on this device.
struct ResetPassphraseSheet: View {
    let onReset: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var recoveryText = ""
    @State private var cloudRecoveryKey: RecoveryKey?
    @State private var newPassphrase = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var error: String?
    @State private var showingQRScanner = false
    private var library: LibraryService { AppEnvironment.shared.library }
    private var hasCloudKey: Bool { library.hasCloudRecoveryKey }
    private var needsUpgrade: Bool { library.needsHeaderUpgrade }

    private var passphraseProblem: String? {
        PassphraseSetup.problem(passphrase: newPassphrase, confirm: confirm, acknowledged: true)
    }

    private var effectiveRecoveryKey: String {
        cloudRecoveryKey?.text ?? recoveryText
    }

    private var ready: Bool {
        !needsUpgrade && !effectiveRecoveryKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && passphraseProblem == nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if needsUpgrade {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.ColorToken.attention)
                            Text("This older library doesn't have a recovery key yet. Open Lelvo on a device where it's already unlocked, then go to Settings → Passphrase & recovery to add one.")
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(DS.Spacing.sm)
                        .background(DS.ColorToken.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    } else {
                        Text("Enter your recovery key and choose a new passphrase. Your photos stay where they are, and your recovery key keeps working.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if hasCloudKey {
                            if cloudRecoveryKey != nil {
                                HStack(spacing: 10) {
                                    Image(systemName: "checkmark.icloud.fill").foregroundStyle(DS.ColorToken.verified)
                                    Text("Using recovery key from iCloud Keychain")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DS.ColorToken.verified)
                                    Spacer()
                                    Button("Type instead") { cloudRecoveryKey = nil }
                                        .font(.footnote.weight(.semibold))
                                }
                                .padding(12)
                                .background(DS.ColorToken.verified.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                            } else {
                                Button {
                                    loadFromCloudKeychain()
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "icloud.and.arrow.down.fill").foregroundStyle(DS.ColorToken.brand)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Use iCloud Keychain recovery key")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text("Confirm with \(BiometricGate.biometryTitle) to fill it automatically.")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                                    }
                                    .padding(12)
                                    .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(busy)
                            }
                        }

                        if cloudRecoveryKey == nil {
                            OnboardingField(placeholder: "Recovery key (52 characters)", text: $recoveryText, secure: true, autofocus: !hasCloudKey)
                            Button {
                                showingQRScanner = true
                            } label: {
                                Label("Scan recovery QR", systemImage: "qrcode.viewfinder")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .disabled(busy)
                        }

                        PassphraseFields(
                            account: library.autofillAccount,
                            passphrasePlaceholder: "New passphrase",
                            confirmPlaceholder: "Confirm new passphrase",
                            passphrase: $newPassphrase,
                            confirm: $confirm
                        )
                        if let error {
                            Text(error).font(.footnote).foregroundStyle(.red)
                        }
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                if !needsUpgrade {
                    PrimaryCapsuleButton(title: "Reset passphrase & unlock", enabled: ready && !busy, busy: busy, busyTitle: "Updating passphrase…") {
                        submit()
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Reset passphrase")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .sheet(isPresented: $showingQRScanner) {
                ScanRecoveryQRSheet(expectedShortId: library.location?.shortId) { payload in
                    if let key = payload.recoveryKey {
                        recoveryText = key.text
                        error = nil
                    } else {
                        error = "That QR code links a device. To reset your passphrase, scan your Recovery Sheet PDF or type your 52-character recovery key."
                    }
                }
            }
        }
    }

    private func loadFromCloudKeychain() {
        error = nil
        Task {
            guard BiometricGate.canEvaluate else {
                self.error = "Set a device passcode or Touch ID in Settings before using your iCloud Keychain recovery key."
                return
            }
            do {
                try await BiometricGate.unlock(reason: "Use your iCloud Keychain recovery key")
            } catch BiometricGate.Failure.cancelled {
                return
            } catch {
                self.error = error.localizedDescription
                return
            }
            if let key = library.cloudRecoveryKey() {
                cloudRecoveryKey = key
                Haptics.success()
            } else {
                self.error = "Couldn't read the recovery key from iCloud Keychain. Enter your saved recovery key below."
            }
        }
    }

    private func submit() {
        busy = true
        error = nil
        let key = effectiveRecoveryKey
        let next = newPassphrase
        Task {
            defer { busy = false }
            do {
                try await library.resetPassphrase(recoveryKey: key, to: next)
                Haptics.success()
                ToastCenter.shared.show(.success, "Passphrase reset", detail: "Use the new one on your other devices.")
                dismiss()
                onReset()
            } catch {
                Haptics.error()
                self.error = error.localizedDescription
            }
        }
    }
}

/// Settings for an encrypted library: change the passphrase, make a new recovery key, or add one to a library from
/// before recovery keys (which upgrades its header; the photos in Telegram stay exactly as they are).
struct EncryptionSettingsView: View {
    private enum Sheet: Identifiable {
        case changePassphrase, newRecoveryKey, show(RecoveryKey, savedToCloud: Bool)
        var id: String {
            switch self {
            case .changePassphrase: return "change"
            case .newRecoveryKey: return "new"
            case .show(let k, let saved): return "\(k.text)-\(saved)"
            }
        }
    }

    @ObservedObject private var linkedDevices = LinkedDevicesService.shared
    @State private var sheet: Sheet?
    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""
    @State private var cloudRecoveryKey: RecoveryKey?
    @State private var busy = false
    @State private var error: String?
    @State private var needsUpgrade = AppEnvironment.shared.library.needsHeaderUpgrade
    @State private var hasCloudBackup = AppEnvironment.shared.library.hasCloudRecoveryKey
    @State private var confirmRemoveCloud = false
    private var library: LibraryService { AppEnvironment.shared.library }

    var body: some View {
        let libraryLabel: String = {
            if let shortId = library.location?.shortId {
                return "\(library.currentTitle) · #\(shortId)"
            }
            return library.currentTitle
        }()
        Form {
            Section {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    HStack(spacing: 8) {
                        StatusPill(
                            text: needsUpgrade ? "Recovery key missing" : "End-to-end encrypted",
                            symbol: needsUpgrade ? "exclamationmark.triangle.fill" : "lock.shield.fill",
                            tint: needsUpgrade ? DS.ColorToken.attention : DS.ColorToken.verified
                        )
                        Spacer(minLength: 4)
                        Text(libraryLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(needsUpgrade
                         ? "This library has no recovery key yet: if you forget its passphrase, your photos can't be opened. Add one now. Your photos in \(StorageWords.current.name) stay exactly as they are."
                         : "Your photos are encrypted on your devices before upload. Your passphrase or recovery key unlocks them on a new device.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }
            Section {
                settingsActionRow(
                    title: "Change passphrase",
                    subtitle: needsUpgrade ? "Upgrades library and adds a recovery key" : "Your recovery key keeps working",
                    symbol: "lock.rotation",
                    tint: DS.ColorToken.brand,
                    macButtonTitle: "Change…"
                ) { open(.changePassphrase) }

                settingsActionRow(
                    title: needsUpgrade ? "Add recovery key" : "New recovery key",
                    subtitle: needsUpgrade ? "Lets you recover if you forget your passphrase" : "Replaces your old recovery key",
                    symbol: "key.horizontal",
                    tint: DS.ColorToken.brand,
                    macButtonTitle: needsUpgrade ? "Add…" : "Replace…"
                ) { open(.newRecoveryKey) }

                if !needsUpgrade {
                    let count = max(1, linkedDevices.devices.count)
                    NavigationLink {
                        LinkedDevicesView()
                    } label: {
                        ToolLabel("Linked devices",
                                  "\(count) \(count == 1 ? "device" : "devices") · Link with QR",
                                  symbol: "laptopcomputer.and.iphone",
                                  tint: DS.ColorToken.brand)
                    }
                }
                if PlusStore.offered && PlusReleaseFlags.recoveryKeyDrill {
                    NavigationLink { RecoveryKeyDrillView() } label: {
                        ToolLabel("Test recovery key or passphrase", symbol: "checkmark.shield", tint: DS.ColorToken.verified)
                    }
                }
            }
            if KeychainStore.isCloudBackupAvailable && !needsUpgrade {
                Section {
                    LabeledContent {
                        Text(hasCloudBackup ? "Saved" : "Not saved")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(hasCloudBackup ? DS.ColorToken.verified : DS.ColorToken.attention)
                    } label: {
                        ToolLabel("Recovery key", symbol: hasCloudBackup ? "checkmark.icloud" : "exclamationmark.icloud",
                                  tint: hasCloudBackup ? DS.ColorToken.verified : DS.ColorToken.attention)
                    }
                    if hasCloudBackup {
                        settingsActionRow(
                            title: "View recovery key",
                            subtitle: nil,
                            symbol: "eye",
                            tint: .secondary,
                            macButtonTitle: "View…"
                        ) { viewCloudRecoveryKey() }

                        settingsActionRow(
                            title: "Remove from iCloud Keychain",
                            subtitle: nil,
                            symbol: "trash",
                            tint: DS.ColorToken.destructive,
                            macButtonTitle: "Remove",
                            role: .destructive
                        ) { confirmRemoveCloud = true }
                    } else {
                        settingsActionRow(
                            title: "Create & back up key",
                            subtitle: "Generates a new key and saves it to iCloud",
                            symbol: "icloud.and.arrow.up",
                            tint: DS.ColorToken.brand,
                            macButtonTitle: "Create…"
                        ) { open(.newRecoveryKey) }
                    }
                } header: {
                    Text("iCloud Keychain")
                } footer: {
                    Text(hasCloudBackup
                         ? "An Apple-encrypted copy is stored in your iCloud Keychain so you can unlock or reset your passphrase in one tap on your Apple devices."
                         : "Lelvo never keeps a readable copy of your existing recovery key. Creating a new one lets you back it up to iCloud Keychain right away.")
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Passphrase & recovery")
        .inlineNavigationTitle()
        // What the library has now, not a copy saved earlier: decides between "Add" and "New Recovery Key".
        .task {
            if (try? await library.refreshHeader()) != nil { needsUpgrade = library.needsHeaderUpgrade }
            hasCloudBackup = library.hasCloudRecoveryKey
        }
        .alert("Remove iCloud Keychain copy?", isPresented: $confirmRemoveCloud) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                if library.deleteCloudRecoveryKey() {
                    hasCloudBackup = false
                    ToastCenter.shared.show(.success, "Removed from iCloud Keychain")
                }
            }
        } message: {
            Text("Your recovery key still works, but you'll need your own copy if you forget your passphrase.")
        }
        .sheet(item: $sheet) { s in
            NavigationStack { content(for: s) }
                .interactiveDismissDisabled(busy || { if case .show(_, let saved) = s { return !saved }; return false }())
        }
    }

    /// Native row style: full-row button on iOS, Apple System Settings `LabeledContent` + trailing button on macOS
    /// (avoids chunky macOS bordered bevel boxes around full ToolLabel rows inside grouped Forms).
    @ViewBuilder
    private func settingsActionRow(
        title: String,
        subtitle: String?,
        symbol: String,
        tint: Color,
        macButtonTitle: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        LabeledContent {
            Button(macButtonTitle, role: role, action: action)
        } label: {
            ToolLabel(title, subtitle, symbol: symbol, tint: tint)
        }
        #else
        Button(role: role, action: action) {
            ToolLabel(title, subtitle, symbol: symbol, tint: tint)
        }
        .foregroundStyle(role == .destructive ? DS.ColorToken.destructive : .primary)
        #endif
    }

    private func open(_ s: Sheet) {
        current = ""; new = ""; confirm = ""; cloudRecoveryKey = nil; error = nil
        sheet = s
    }

    private func viewCloudRecoveryKey() {
        Task {
            guard BiometricGate.canEvaluate else {
                ToastCenter.shared.show(.failure, "Passcode required", detail: "Set a device passcode or biometric lock in Settings to view your saved recovery key.")
                return
            }
            do {
                try await BiometricGate.unlock(reason: "View your saved recovery key")
            } catch BiometricGate.Failure.cancelled {
                return
            } catch {
                ToastCenter.shared.show(.failure, "Couldn't verify", detail: error.localizedDescription)
                return
            }
            if let key = library.cloudRecoveryKey() {
                sheet = .show(key, savedToCloud: true)
            } else {
                hasCloudBackup = library.hasCloudRecoveryKey
                ToastCenter.shared.show(.failure, "Recovery key not found", detail: "Couldn't read it from iCloud Keychain.")
            }
        }
    }

    @ViewBuilder private func content(for s: Sheet) -> some View {
        switch s {
        case .show(let key, let saved):
            RecoveryKeyView(key: key, initiallySavedToCloud: saved, doneTitle: saved ? "Done" : "Continue") {
                sheet = nil
                needsUpgrade = library.needsHeaderUpgrade
                hasCloudBackup = library.hasCloudRecoveryKey
            }
                .navigationTitle("Recovery key").inlineNavigationTitle()
        case .newRecoveryKey:
            form(title: needsUpgrade ? "Add a Recovery Key" : "New Recovery Key",
                 note: needsUpgrade ? "Enter your passphrase to add a recovery key." : "Enter your passphrase. Your old recovery key will stop working.",
                 ready: !current.isEmpty) {
                OnboardingField(placeholder: "Passphrase", text: $current, secure: true, content: .password, autofocus: true)
            } action: {
                try await library.newRecoveryKey(passphrase: current)
            }
        case .changePassphrase:
            let activeCurrent = cloudRecoveryKey?.text ?? current
            let sameAsCurrent = cloudRecoveryKey == nil && !current.isEmpty && !new.isEmpty
                && Passphrase.normalized(new).precomposedStringWithCanonicalMapping == Passphrase.normalized(current).precomposedStringWithCanonicalMapping
            let problem = sameAsCurrent
                ? "Choose a different passphrase from your current one."
                : PassphraseSetup.problem(passphrase: new, confirm: confirm, acknowledged: true)
            form(title: "Change Passphrase",
                 note: needsUpgrade ? "Your library also gets a recovery key." : "Your recovery key keeps working.",
                 ready: !activeCurrent.isEmpty && problem == nil) {
                if cloudRecoveryKey != nil {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.icloud.fill").foregroundStyle(DS.ColorToken.verified)
                        Text("Using iCloud Keychain recovery key")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DS.ColorToken.verified)
                        Spacer()
                        Button("Type instead") { cloudRecoveryKey = nil }
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(12)
                    .background(DS.ColorToken.verified.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                } else {
                    OnboardingField(placeholder: "Current passphrase or recovery key", text: $current, secure: true, content: .password, autofocus: true)
                    if hasCloudBackup {
                        Button("Forgot current passphrase? Use iCloud Keychain") {
                            Task {
                                error = nil
                                guard BiometricGate.canEvaluate else {
                                    self.error = "Set a device passcode or Touch ID in Settings before using your iCloud Keychain recovery key."
                                    return
                                }
                                do {
                                    try await BiometricGate.unlock(reason: "Use your iCloud Keychain recovery key")
                                } catch BiometricGate.Failure.cancelled {
                                    return
                                } catch {
                                    self.error = error.localizedDescription
                                    return
                                }
                                if let key = library.cloudRecoveryKey() {
                                    cloudRecoveryKey = key
                                    Haptics.success()
                                } else {
                                    self.error = "Couldn't read the recovery key from iCloud Keychain."
                                }
                            }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
                PassphraseFields(
                    account: library.autofillAccount,
                    passphrasePlaceholder: "New passphrase",
                    confirmPlaceholder: "Confirm new passphrase",
                    customError: sameAsCurrent ? "Choose a different passphrase from your current one." : nil,
                    passphrase: $new,
                    confirm: $confirm
                )
            } action: {
                let key = try await library.changePassphrase(current: activeCurrent, to: new)
                Haptics.success()
                if key == nil {
                    ToastCenter.shared.show(.success, "Passphrase changed", detail: "Use the new one on your other devices.")
                }
                return key
            }
        }
    }

    /// A small form whose action may return a recovery key to show next.
    private func form<Fields: View>(title: String, note: String, ready: Bool, @ViewBuilder fields: () -> Fields,
                                    action: @escaping () async throws -> RecoveryKey?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(note).font(.subheadline).foregroundStyle(.secondary)
                fields()
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                PrimaryCapsuleButton(title: "Continue", enabled: ready && !busy, busy: busy) {
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false }
                        do {
                            if let key = try await action() {
                                sheet = .show(key, savedToCloud: library.hasCloudRecoveryKey)
                            } else {
                                sheet = nil
                            }
                            needsUpgrade = library.needsHeaderUpgrade
                            hasCloudBackup = library.hasCloudRecoveryKey
                        } catch {
                            Haptics.error()
                            self.error = error.localizedDescription
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .background(.bar)
        }
        #if os(iOS)
        .presentationBackground(Color.screenBackground)
        #endif
        .navigationTitle(title)
        .inlineNavigationTitle()
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil }.disabled(busy) } }
    }
}

/// Quick 2-group confirmation shown only when the user skips iCloud Keychain backup, so nobody accidentally blows
/// past the recovery key screen without saving a working copy.
private struct ConfirmRecoveryKeySheet: View {
    let key: RecoveryKey
    let canSaveToCloud: Bool
    let onSaveToCloud: () -> Void
    let onConfirmed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var firstGroup = ""
    @State private var lastGroup = ""

    private var firstIndex: Int { RecoveryKey.confirmationIndices[0] }
    private var lastIndex: Int { RecoveryKey.confirmationIndices[1] }
    private var firstMatches: Bool { key.matchesGroup(firstGroup, at: firstIndex) }
    private var lastMatches: Bool { key.matchesGroup(lastGroup, at: lastIndex) }
    private var ready: Bool { firstMatches && lastMatches }

    private var firstValidation: FieldValidation {
        if firstMatches { return .valid }
        return firstGroup.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4 ? .invalid : .neutral
    }

    private var lastValidation: FieldValidation {
        if lastMatches { return .valid }
        return lastGroup.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4 ? .invalid : .neutral
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Enter the first and last 4 characters from your saved recovery key to confirm you have a working copy.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("First 4")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            OnboardingField(placeholder: "ABCD", text: $firstGroup, autofocus: true, validation: firstValidation)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Last 4")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            OnboardingField(placeholder: "WXYZ", text: $lastGroup, validation: lastValidation) {
                                if ready { Haptics.success(); onConfirmed() }
                            }
                        }
                    }

                    if canSaveToCloud {
                        Button(action: onSaveToCloud) {
                            HStack(spacing: 12) {
                                Image(systemName: "icloud.and.arrow.up")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(DS.ColorToken.brand)
                                    .frame(width: 34, height: 34)
                                    .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Save to iCloud Keychain instead")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Encrypted by Apple · skip typing")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    Divider()
                    PrimaryCapsuleButton(title: "Confirm & continue", enabled: ready) {
                        Haptics.success()
                        onConfirmed()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
                .background(.bar)
            }
            #if os(iOS)
            .presentationBackground(Color.screenBackground)
            #endif
            .navigationTitle("Confirm recovery key")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Go back") { dismiss() }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .macSheetSize(width: 440, height: 380)
        #endif
    }
}

/// A recovery key as a sheet item.
struct IdentifiedKey: Identifiable {
    let key: RecoveryKey
    var id: String { key.text }
}

#if os(iOS)
import UIKit

/// Renders a clean 1-page printable Emergency Recovery Sheet PDF with the user's recovery key
/// and plain-English restore steps so they (or family) never lose access to an encrypted library.
enum RecoverySheetPDF {
    static func make(keyText: String, qrPayload: String? = nil, providerName: String, libraryTitle: String = LibraryService.titleDefault, shortId: String? = nil) -> URL? {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lelvo-Recovery-Sheet.pdf")
        let qrImage = RecoveryQRImage.cgImage(for: qrPayload ?? keyText, scale: 10)
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            // Always draw explicit print-safe light-mode colors so Dark Mode on iPhone never produces white text on white paper.
            UIColor.white.setFill()
            ctx.fill(pageRect)

            let inkPrimary = UIColor(white: 0.10, alpha: 1.0)
            let inkSecondary = UIColor(white: 0.40, alpha: 1.0)
            let brandViolet = UIColor(red: 78 / 255, green: 1 / 255, blue: 241 / 255, alpha: 1.0)
            let keyCardFill = UIColor(white: 0.95, alpha: 1.0)
            let keyCardBorder = UIColor(white: 0.82, alpha: 1.0)
            let warnFill = UIColor(red: 1.0, green: 0.95, blue: 0.88, alpha: 1.0)
            let warnBorder = UIColor(red: 0.90, green: 0.62, blue: 0.22, alpha: 0.55)
            let warnInk = UIColor(red: 0.45, green: 0.24, blue: 0.02, alpha: 1.0)

            let margin: CGFloat = 54
            let contentW = pageRect.width - margin * 2
            var y: CGFloat = 56

            // Brand header bar with real Lelvo camel-cloud mark
            let badgeRect = CGRect(x: margin, y: y, width: 32, height: 32)
            brandViolet.setFill()
            UIBezierPath(roundedRect: badgeRect, cornerRadius: 8).fill()
            let markW: CGFloat = 22
            let markH = markW / LelvoMark.aspectRatio
            let markRect = CGRect(x: badgeRect.midX - markW / 2, y: badgeRect.midY - markH / 2, width: markW, height: markH)
            UIColor.white.setFill()
            ctx.cgContext.saveGState()
            ctx.cgContext.addPath(LelvoMark().path(in: markRect).cgPath)
            ctx.cgContext.fillPath()
            ctx.cgContext.restoreGState()
            "Lelvo Emergency Recovery Sheet".draw(at: CGPoint(x: margin + 44, y: y + 2), withAttributes: [
                .font: UIFont.systemFont(ofSize: 23, weight: .bold),
                .foregroundColor: inkPrimary
            ])
            y += 44

            let dateStr = DateFormatter.localizedString(from: Date(), dateStyle: .long, timeStyle: .none)
            let libraryLabel = shortId.map { "\(libraryTitle) (#\($0))" } ?? libraryTitle
            "Library: \(libraryLabel)  ·  \(providerName)".draw(at: CGPoint(x: margin, y: y), withAttributes: [
                .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: inkPrimary
            ])
            y += 19
            "Created \(dateStr)".draw(at: CGPoint(x: margin, y: y), withAttributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: inkSecondary
            ])
            y += 26

            // Warning box
            let warnRect = CGRect(x: margin, y: y, width: contentW, height: 68)
            warnFill.setFill()
            let warnPath = UIBezierPath(roundedRect: warnRect, cornerRadius: 10)
            warnPath.fill()
            warnBorder.setStroke()
            warnPath.lineWidth = 1
            warnPath.stroke()
            "Keep this sheet in a safe place (such as a home safe or locked drawer). Anyone with your \(providerName) account and this key can unlock your encrypted Lelvo photos. Neither Lelvo nor \(providerName) has a copy."
                .draw(in: warnRect.insetBy(dx: 14, dy: 12), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: warnInk
                ])
            y += 90

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 11.5, weight: .bold),
                .foregroundColor: inkSecondary
            ]
            "SCAN OR ENTER YOUR RECOVERY KEY".draw(at: CGPoint(x: margin, y: y), withAttributes: labelAttrs)
            y += 20

            let cardH: CGFloat = 152
            let keyRect = CGRect(x: margin, y: y, width: contentW, height: cardH)
            keyCardFill.setFill()
            let keyPath = UIBezierPath(roundedRect: keyRect, cornerRadius: 12)
            keyPath.fill()
            keyCardBorder.setStroke()
            keyPath.lineWidth = 1
            keyPath.stroke()

            let textX: CGFloat
            let textW: CGFloat
            if let qrImage {
                let qrFrame = CGRect(x: margin + 14, y: y + 14, width: 124, height: 124)
                UIColor.white.setFill()
                let qrBg = UIBezierPath(roundedRect: qrFrame, cornerRadius: 8)
                qrBg.fill()
                keyCardBorder.setStroke()
                qrBg.lineWidth = 0.75
                qrBg.stroke()

                let cg = ctx.cgContext
                cg.saveGState()
                cg.interpolationQuality = .high
                UIImage(cgImage: qrImage).draw(in: qrFrame.insetBy(dx: 4, dy: 4))
                cg.restoreGState()

                textX = qrFrame.maxX + 18
                textW = keyRect.maxX - textX - 16
            } else {
                textX = margin + 18
                textW = contentW - 36
            }

            let groups = keyText.split(separator: "-").map(String.init)
            let formattedKey: String
            if groups.count == 13 {
                formattedKey = [
                    groups[0..<4].joined(separator: "-"),
                    groups[4..<8].joined(separator: "-"),
                    groups[8..<13].joined(separator: "-")
                ].joined(separator: "\n")
            } else {
                formattedKey = keyText
            }
            "52-CHARACTER KEY".draw(at: CGPoint(x: textX, y: y + 18), withAttributes: [
                .font: UIFont.systemFont(ofSize: 10, weight: .bold),
                .foregroundColor: inkSecondary
            ])
            let keyStyle = NSMutableParagraphStyle()
            keyStyle.lineSpacing = 6
            formattedKey.draw(in: CGRect(x: textX, y: y + 36, width: textW, height: 80), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 13.5, weight: .bold),
                .foregroundColor: inkPrimary,
                .paragraphStyle: keyStyle
            ])
            "Scan the QR code in Lelvo on any device, or type the key above."
                .draw(in: CGRect(x: textX, y: y + 112, width: textW, height: 30), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 10.5, weight: .medium),
                    .foregroundColor: inkSecondary
                ])
            y += cardH + 26

            "HOW TO RESTORE YOUR PHOTOS ON A NEW DEVICE".draw(at: CGPoint(x: margin, y: y), withAttributes: labelAttrs)
            y += 22

            let steps = [
                "1.  Install Lelvo on an iPhone, Mac, or Android phone (lelvo.app).",
                "2.  Sign in to the same \(providerName) account where your library is stored.",
                "3.  When asked for your passphrase, tap “Scan recovery QR” to scan this sheet, or tap “Forgot passphrase?” and type the key above.",
                "4.  Your photos, videos, albums, and dates will load automatically. Use “Save all to Photos” or “Download a copy” anytime."
            ]
            let bodyStyle = NSMutableParagraphStyle()
            bodyStyle.lineSpacing = 3
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: inkPrimary,
                .paragraphStyle: bodyStyle
            ]
            for step in steps {
                let rect = CGRect(x: margin, y: y, width: contentW, height: 42)
                step.draw(in: rect, withAttributes: bodyAttrs)
                y += 38
            }

            // Quiet footer
            let footerLine = CGRect(x: margin, y: pageRect.height - 76, width: contentW, height: 0.75)
            keyCardBorder.setFill()
            ctx.fill(footerLine)
            "Lelvo · End-to-end encrypted photo backup · Open format documented at lelvo.app"
                .draw(at: CGPoint(x: margin, y: pageRect.height - 64), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
                    .foregroundColor: inkSecondary
                ])
        }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
#endif
