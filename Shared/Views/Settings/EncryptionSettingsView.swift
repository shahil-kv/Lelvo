import SwiftUI
import LelvoCore

/// Shows a new recovery key once. Nothing in Lelvo or Telegram keeps a readable copy, so the user has to save it now.
struct RecoveryKeyView: View {
    let key: RecoveryKey
    var initiallySavedToCloud = false
    let onDone: () -> Void
    @State private var copied = false
    @State private var savedToCloud = false
    @State private var cloudSaveFailed = false
    @State private var cloudBounce = 0
    @State private var confirmSkipSave = false
    #if os(iOS)
    @State private var recoverySheetURL: URL?
    #endif

    private var isSavedToCloud: Bool { initiallySavedToCloud || savedToCloud }
    private var hasSavedAnywhere: Bool { isSavedToCloud || copied }

    private var canSaveToCloud: Bool {
        KeychainStore.isCloudBackupAvailable && AppEnvironment.shared.library.location != nil
    }

    /// Groups of four, in rows of four: easy to copy onto paper without losing your place.
    private var groups: [String] { key.text.split(separator: "-").map(String.init) }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: DS.Spacing.sm) {
                    Image(systemName: isSavedToCloud ? "checkmark.shield.fill" : "key.horizontal.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(isSavedToCloud ? DS.ColorToken.verified : DS.ColorToken.brand)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 60, height: 60)
                        .background(
                            (isSavedToCloud ? DS.ColorToken.verified.opacity(0.14) : DS.ColorToken.brandSoft),
                            in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                .strokeBorder((isSavedToCloud ? DS.ColorToken.verified : DS.ColorToken.brand).opacity(0.25), lineWidth: 0.75)
                        )
                        .accessibilityHidden(true)
                    Text("Your recovery key").font(.title2.weight(.bold))
                    Text("If you forget your passphrase or switch devices, this key is the only way back into your photos.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, DS.Spacing.xs)
                .animation(Motion.tap, value: isSavedToCloud)

                if canSaveToCloud {
                    cloudBackupCard
                }

                SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.xl) {
                    VStack(spacing: DS.Spacing.sm) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                                Text(group)
                                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                                    .background(DS.ColorToken.surfaceSubtle, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                            }
                        }
                        .textSelection(.enabled)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Recovery key")
                        .accessibilityValue(key.text.replacingOccurrences(of: "-", with: " "))
                        Button {
                            PlatformActions.copySecret(key.text)
                            copied = true
                            Haptics.success()
                        } label: {
                            Label(copied ? "Copied" : "Copy recovery key", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.semibold))
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(copied ? DS.ColorToken.verified : Color.primary)
                                .frame(maxWidth: .infinity).padding(.vertical, 11)
                                .background(
                                    (copied ? DS.ColorToken.verified.opacity(0.12) : DS.ColorToken.surfaceSubtle),
                                    in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .motion(Motion.tap, value: copied)
                        #if os(iOS)
                        if let pdfURL = recoverySheetURL {
                            ShareLink(item: pdfURL) {
                                Label("Save or print recovery sheet (PDF)", systemImage: "doc.richtext")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DS.ColorToken.brand)
                                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                                    .background(DS.ColorToken.brandSoft, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        #endif
                        Text(canSaveToCloud
                             ? "Or paste it into a password manager or write it on paper."
                             : "Keep it in a password manager or write it on paper.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.ColorToken.attention)
                    (Text("Lose both and your photos are gone. ").foregroundStyle(DS.ColorToken.attention).fontWeight(.semibold)
                     + Text("Nobody can recover them. Not Lelvo, not \(StorageWords.current.name)."))
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(DS.Spacing.sm)
                .background(DS.ColorToken.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                .accessibilityElement(children: .combine)
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryCapsuleButton(title: initiallySavedToCloud ? "Done" : (hasSavedAnywhere ? "Continue" : "I've saved it")) {
                if hasSavedAnywhere {
                    onDone()
                } else {
                    confirmSkipSave = true
                }
            }
            .padding(20)
        }
        .alert("Save your recovery key?", isPresented: $confirmSkipSave) {
            if canSaveToCloud {
                Button("Save to iCloud Keychain") {
                    if saveToCloud() { onDone() }
                }
            }
            Button("Copy recovery key") {
                PlatformActions.copySecret(key.text)
                copied = true
                Haptics.success()
            }
            Button("I wrote it down") { onDone() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(canSaveToCloud
                 ? "Saving to iCloud Keychain lets you reset a forgotten passphrase in one tap on this or a new iPhone."
                 : "Make sure you have copied or written down your recovery key before continuing.")
        }
        #if os(iOS)
        .task(id: key.text) {
            let text = key.text
            let provider = StorageWords.current.name
            let url = await Task.detached(priority: .utility) {
                RecoverySheetPDF.make(keyText: text, providerName: provider)
            }.value
            recoverySheetURL = url
        }
        #endif
    }

    /// Highlighted recommended action: plain explanation of what iCloud Keychain does + smooth saved transition.
    private var cloudBackupCard: some View {
        let tint: Color = isSavedToCloud ? DS.ColorToken.verified : DS.ColorToken.brand
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSavedToCloud ? "checkmark.icloud.fill" : "icloud.and.arrow.up.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: cloudBounce)
                    .frame(width: 42, height: 42)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(isSavedToCloud ? "Saved to iCloud Keychain" : "Back up to iCloud Keychain")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if !isSavedToCloud {
                            Text("Recommended")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DS.ColorToken.brand)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DS.ColorToken.brand.opacity(0.16), in: Capsule())
                        }
                    }
                    Text(isSavedToCloud
                         ? "Encrypted by Apple. If you forget your passphrase or get a new \(Device.name), you can get back in with one tap."
                         : "Forget your passphrase or get a new \(Device.name)? Recover your photos in one tap. Encrypted by Apple.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if !isSavedToCloud {
                Button {
                    _ = saveToCloud()
                } label: {
                    Label("Save to iCloud Keychain", systemImage: "icloud.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(DS.ColorToken.brand, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if cloudSaveFailed {
                Text("Couldn't save to iCloud Keychain. Make sure iCloud Keychain is on in Settings, or copy the key below.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(tint.opacity(isSavedToCloud ? 0.1 : 0.08), in: RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.xl, style: .continuous)
                .strokeBorder(tint.opacity(isSavedToCloud ? 0.45 : 0.3), lineWidth: 1)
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
                        }

                        PassphraseFields(
                            account: "Lelvo Library",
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
        Form {
            Section {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    StatusPill(
                        text: needsUpgrade ? "Recovery key missing" : "End-to-end encrypted",
                        symbol: needsUpgrade ? "exclamationmark.triangle.fill" : "lock.shield.fill",
                        tint: needsUpgrade ? DS.ColorToken.attention : DS.ColorToken.verified
                    )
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
                Button(needsUpgrade ? "Add a Recovery Key" : "New Recovery Key") { open(.newRecoveryKey) }
                Button("Change Passphrase") { open(.changePassphrase) }
                if PlusStore.offered && PlusReleaseFlags.recoveryKeyDrill {
                    NavigationLink { RecoveryKeyDrillView() } label: {
                        Text("Test recovery key or passphrase")
                    }
                }
            }
            if KeychainStore.isCloudBackupAvailable && !needsUpgrade {
                Section {
                    HStack {
                        Label(hasCloudBackup ? "Saved in iCloud Keychain" : "Not saved in iCloud Keychain",
                              systemImage: hasCloudBackup ? "checkmark.icloud.fill" : "icloud.slash")
                            .foregroundStyle(hasCloudBackup ? DS.ColorToken.verified : .secondary)
                        Spacer()
                    }
                    if hasCloudBackup {
                        Button("View Recovery Key") { viewCloudRecoveryKey() }
                        Button("Remove from iCloud Keychain", role: .destructive) { confirmRemoveCloud = true }
                    }
                } header: {
                    Text("iCloud Keychain recovery")
                } footer: {
                    Text(hasCloudBackup
                         ? "An Apple-encrypted copy of your recovery key is stored in your iCloud Keychain so you can reset a forgotten passphrase on a new iPhone."
                         : "To save a copy of your recovery key in iCloud Keychain, tap New Recovery Key above.")
                }
            }
        }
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
            RecoveryKeyView(key: key, initiallySavedToCloud: saved) {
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
                    account: "Lelvo Library",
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
            PrimaryCapsuleButton(title: "Continue", enabled: ready && !busy, busy: busy) {
                busy = true
                error = nil
                Task {
                    defer { busy = false }
                    do {
                        if let key = try await action() { sheet = .show(key, savedToCloud: false) } else { sheet = nil }
                        needsUpgrade = library.needsHeaderUpgrade
                    } catch {
                        Haptics.error()
                        self.error = error.localizedDescription
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle(title)
        .inlineNavigationTitle()
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil }.disabled(busy) } }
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
    static func make(keyText: String, providerName: String) -> URL? {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lelvo-Recovery-Sheet.pdf")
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

            // Brand header bar
            let badgeRect = CGRect(x: margin, y: y, width: 32, height: 32)
            brandViolet.setFill()
            UIBezierPath(roundedRect: badgeRect, cornerRadius: 8).fill()
            "L".draw(at: CGPoint(x: margin + 10.5, y: y + 5), withAttributes: [
                .font: UIFont.systemFont(ofSize: 18, weight: .bold),
                .foregroundColor: UIColor.white
            ])
            "Lelvo Emergency Recovery Sheet".draw(at: CGPoint(x: margin + 44, y: y + 2), withAttributes: [
                .font: UIFont.systemFont(ofSize: 23, weight: .bold),
                .foregroundColor: inkPrimary
            ])
            y += 44

            let dateStr = DateFormatter.localizedString(from: Date(), dateStyle: .long, timeStyle: .none)
            "Created \(dateStr)  ·  Storage provider: \(providerName)".draw(at: CGPoint(x: margin, y: y), withAttributes: [
                .font: UIFont.systemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: inkSecondary
            ])
            y += 28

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
            y += 92

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 11.5, weight: .bold),
                .foregroundColor: inkSecondary
            ]
            "YOUR 52-CHARACTER RECOVERY KEY".draw(at: CGPoint(x: margin, y: y), withAttributes: labelAttrs)
            y += 20

            let keyRect = CGRect(x: margin, y: y, width: contentW, height: 86)
            keyCardFill.setFill()
            let keyPath = UIBezierPath(roundedRect: keyRect, cornerRadius: 12)
            keyPath.fill()
            keyCardBorder.setStroke()
            keyPath.lineWidth = 1
            keyPath.stroke()
            let keyStyle = NSMutableParagraphStyle()
            keyStyle.lineSpacing = 6
            keyText.draw(in: keyRect.insetBy(dx: 18, dy: 18), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 15.5, weight: .bold),
                .foregroundColor: inkPrimary,
                .paragraphStyle: keyStyle
            ])
            y += 114

            "HOW TO RESTORE YOUR PHOTOS ON A NEW DEVICE".draw(at: CGPoint(x: margin, y: y), withAttributes: labelAttrs)
            y += 22

            let steps = [
                "1.  Install Lelvo on an iPhone, Mac, or Android phone (lelvo.app).",
                "2.  Sign in to the same \(providerName) account where your library is stored.",
                "3.  When asked for your passphrase, tap “Forgot passphrase?” and enter the recovery key above.",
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
