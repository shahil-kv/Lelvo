import LelvoCore
import SwiftUI

/// Gate for Locked folder: Plus paywall, Google Photos–style first-time setup, then Face ID / passcode, then content.
/// Membership syncs via MetaLog (#129). Photos are never deleted from Telegram — only hidden in Lelvo on every device.
struct LockedFolderGate<Content: View>: View {
    @ObservedObject private var locked = LockedFolderStore.shared
    @ObservedObject private var plus = PlusStore.shared
    @State private var showPaywall = false
    @State private var authError: String?
    @State private var unlocking = false
    /// Avoid double Face ID prompts if the view reappears while a prompt is up (Apple Photos Hidden auto-prompt).
    @State private var didAutoPrompt = false
    @ViewBuilder var unlocked: () -> Content

    /// Expiration Promise: if the user already has a Locked Folder or locked items, they can ALWAYS
    /// unlock, view, unhide, and export them even if Plus expires. Plus only gates first-time setup and locking new items.
    private var canAccessExistingVault: Bool {
        LockedFolderPolicy.canAccessVault(isPlus: plus.isPlus, isSetUp: locked.isSetUp, lockedItemCount: locked.count)
    }

    var body: some View {
        Group {
            if !canAccessExistingVault {
                lockedOutPlus
            } else if !locked.isSetUp && locked.count == 0 {
                setupGate
            } else if !locked.unlockedThisSession {
                unlockGate
            } else {
                unlocked()
            }
        }
        .navigationTitle("Locked")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !canAccessExistingVault {
                ToolbarItem(placement: .topBarTrailing) { PlusBadge() }
            }
        }
        #endif
        .sheet(isPresented: $showPaywall) { PlusPaywallView(context: .lockedFolder) }
        // Google Photos: leaving Locked Folder re-locks so the next open needs Face ID again.
        .onDisappear {
            locked.lockSession()
            didAutoPrompt = false
        }
        .task(id: autoPromptKey) {
            // Apple Photos Hidden: open the folder → Face ID comes up on its own.
            guard canAccessExistingVault, (locked.isSetUp || locked.count > 0), !locked.unlockedThisSession, !didAutoPrompt, BiometricGate.canEvaluate else { return }
            didAutoPrompt = true
            await unlock()
        }
        .task(id: canAccessExistingVault) {
            // Second device: pull MetaLog lock notes so iPhone/Android membership shows here.
            guard canAccessExistingVault else { return }
            await locked.syncFromChannel()
        }
    }

    private var autoPromptKey: String {
        "\(plus.isPlus)-\(locked.isSetUp)-\(locked.unlockedThisSession)"
    }

    private var lockedOutPlus: some View {
        ContentUnavailableView {
            Label("Locked Folder", systemImage: "lock.fill")
        } description: {
            Text("Hide photos behind \(BiometricGate.biometryTitle). Included with Lelvo Plus.")
        } actions: {
            Button("See Lelvo Plus") { showPaywall = true }
                .buttonStyle(.borderedProminent)
        }
    }

    /// First visit: authenticate once to create the folder (Google Photos "Set up Locked Folder").
    private var setupGate: some View {
        ContentUnavailableView {
            Label("Locked Folder", systemImage: "lock.fill")
        } description: {
            Text("Photos you move here stay hidden in Lelvo on every device signed into this library. Unlock with \(BiometricGate.biometryTitle). \(StorageWords.current.YourLibrary) still holds the files.")
        } actions: {
            Button {
                Task { await setup() }
            } label: {
                if unlocking {
                    ProgressView()
                } else {
                    Text("Set up Locked Folder")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(unlocking || !BiometricGate.canEvaluate)
            if !BiometricGate.canEvaluate {
                Text(BiometricGate.Failure.unavailable.errorDescription ?? "Set a device passcode in Settings to use Locked Folder.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if let authError {
                Text(authError).font(.footnote).foregroundStyle(.red)
            }
            if !plus.isPlus && locked.count > 0 {
                Text("Your locked photos stay accessible anytime. Renew Lelvo Plus to lock new photos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
    }

    private var unlockGate: some View {
        ContentUnavailableView {
            Label("Locked Folder", systemImage: "lock.fill")
        } description: {
            Text(locked.count == 0
                 ? "Nothing here yet. Unlock to add photos, or select photos in your library and move them here."
                 : "Unlock with \(BiometricGate.biometryTitle) to see your hidden photos.")
        } actions: {
            Button {
                Task { await unlock() }
            } label: {
                if unlocking {
                    ProgressView()
                } else {
                    Text("Unlock with \(BiometricGate.biometryTitle)")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(unlocking || !BiometricGate.canEvaluate)
            if !BiometricGate.canEvaluate {
                Text(BiometricGate.Failure.unavailable.errorDescription ?? "Set a device passcode in Settings to use Locked Folder.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if let authError {
                Text(authError).font(.footnote).foregroundStyle(.red)
            }
            if !plus.isPlus && locked.count > 0 {
                Text("Your locked photos stay accessible anytime. Renew Lelvo Plus to lock new photos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
    }

    private func setup() async {
        unlocking = true
        authError = nil
        defer { unlocking = false }
        do {
            try await BiometricGate.unlock(reason: "Set up Locked folder")
            locked.markSetUp()
            locked.markSessionUnlocked()
            Haptics.success()
        } catch BiometricGate.Failure.cancelled {
            // quiet — user can tap Set up again
        } catch {
            authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't set up Locked folder. Try again."
            Haptics.error()
        }
    }

    private func unlock() async {
        guard !unlocking else { return }
        unlocking = true
        authError = nil
        defer { unlocking = false }
        do {
            try await BiometricGate.unlock()
            locked.markSessionUnlocked()
            Haptics.success()
        } catch BiometricGate.Failure.cancelled {
            // quiet — Unlock button remains
        } catch {
            authError = (error as? LocalizedError)?.errorDescription ?? "Couldn't unlock. Try again."
            Haptics.error()
        }
    }
}

#if os(iOS)
/// iPhone Locked folder: unlock, then the same grid as the rest of the app.
struct LockedFolderView: View {
    var body: some View {
        LockedFolderGate {
            GalleryView(filter: .locked, embedInNavigation: false)
        }
    }
}
#endif

/// Ente-style auto-lock grace for Locked folder (device auth still required to open and to move items in).
struct LockedFolderSettingsView: View {
    /// Optional Mac callback to bring the main window forward and jump straight to Locked Folder (even when hidden from Sidebar).
    var onOpenLockedFolder: (() -> Void)? = nil
    @AppStorage(Prefs.Key.lockedFolderAutoLockMs) private var autoLockMs = LockedFolderPolicy.defaultAutoLockMs
    @AppStorage(Prefs.Key.appLockEnabled) private var appLockEnabled = false
    @AppStorage(Prefs.Key.hideLockedFolderEntry) private var hideLockedFolderEntry = false
    @ObservedObject private var locked = LockedFolderStore.shared
    @ObservedObject private var plus = PlusStore.shared
    @State private var showPaywall = false
    @State private var appLockError: String?

    private var hideLocationTitle: String {
        #if os(macOS)
        "Hide Locked Folder in Sidebar"
        #else
        "Hide Locked Folder in Collections"
        #endif
    }

    var body: some View {
        Form {
            Section {
                Picker("Auto-lock", selection: $autoLockMs) {
                    ForEach(LockedFolderPolicy.autoLockOptionsMs, id: \.self) { ms in
                        Text(LockedFolderPolicy.autoLockLabel(ms: ms)).tag(ms)
                    }
                }
            } footer: {
                Text("After Lelvo has been in the background this long, Locked Folder needs \(BiometricGate.biometryTitle) again. The app switcher always blurs Locked Folder while it’s open, even before auto-lock.")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { appLockEnabled },
                    set: { enabled in
                        appLockError = nil
                        if enabled && !plus.isPlus {
                            showPaywall = true
                            return
                        }
                        if enabled {
                            Task {
                                do {
                                    try await BiometricGate.unlock(reason: "Turn on App Lock")
                                    appLockEnabled = true
                                    Haptics.success()
                                } catch BiometricGate.Failure.cancelled {
                                    // Keep toggle off when cancelled.
                                } catch {
                                    appLockError = (error as? LocalizedError)?.errorDescription ?? "Set a passcode in Settings first."
                                    Haptics.error()
                                }
                            }
                        } else {
                            appLockEnabled = false
                        }
                    }
                )) {
                    HStack(spacing: 8) {
                        Text("Lock Lelvo with \(BiometricGate.biometryTitle)")
                        if !plus.isPlus { PlusBadge() }
                    }
                }
                .disabled(!BiometricGate.canEvaluate && !appLockEnabled)
                if let appLockError {
                    Text(appLockError)
                        .font(.footnote)
                        .foregroundStyle(DS.ColorToken.destructive)
                }
                Toggle(isOn: Binding(
                    get: { hideLockedFolderEntry },
                    set: { enabled in
                        if enabled && !plus.isPlus {
                            showPaywall = true
                        } else {
                            hideLockedFolderEntry = enabled
                        }
                    }
                )) {
                    HStack(spacing: 8) {
                        Text(hideLocationTitle)
                        if !plus.isPlus { PlusBadge() }
                    }
                }
            } header: {
                Text("Privacy")
            } footer: {
                Text("When hidden, Locked Folder stays reachable from Settings. Existing locked items remain viewable and exportable even if Plus ends.")
            }

            Section {
                #if os(iOS)
                NavigationLink {
                    LockedFolderView()
                } label: {
                    Label("Open Locked Folder", systemImage: "lock.fill")
                }
                #else
                if let onOpenLockedFolder {
                    Button(action: onOpenLockedFolder) {
                        Label("Open Locked Folder", systemImage: "lock.fill")
                    }
                }
                #endif
                LabeledContent("Unlock with", value: BiometricGate.biometryTitle)
            } footer: {
                Text(AppEnvironment.shared.usesTelegram
                     ? "Locked membership syncs through \(StorageWords.current.yourLibrary) as a small note (like favorites), so every Lelvo device agrees. Photo files are never moved or deleted. Sharing and deleting are blocked inside Locked Folder. Opening the channel in Telegram can still list files unless the library is end-to-end encrypted."
                     : "Locked membership syncs through \(StorageWords.current.yourLibrary) as an encrypted note (like favorites), so every Lelvo device agrees. Photo files are never moved or deleted. Sharing and deleting are blocked inside Locked Folder.")
            }
        }
        .navigationTitle("Locked Folder")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !plus.isPlus {
                ToolbarItem(placement: .topBarTrailing) { PlusBadge() }
            }
        }
        #endif
        .sheet(isPresented: $showPaywall) { PlusPaywallView(context: .lockedFolder) }
    }
}
