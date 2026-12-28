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
    @State private var unlockTask: Task<Void, Never>?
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
            unlockTask?.cancel()
            unlockTask = nil
            locked.lockSession()
            didAutoPrompt = false
        }
        .onAppear {
            // Trigger Face ID once immediately on entry without cancelling it if background sync updates `isSetUp`.
            guard canAccessExistingVault,
                  (locked.isSetUp || locked.count > 0),
                  !locked.unlockedThisSession,
                  !didAutoPrompt,
                  !unlocking,
                  BiometricGate.canEvaluate else { return }
            didAutoPrompt = true
            unlockTask = Task { await unlock() }
        }
        .task(id: locked.unlockedThisSession) {
            // Sync remote MetaLog lock notes after unlock so network I/O never slows down or interrupts Face ID.
            guard canAccessExistingVault, locked.unlockedThisSession else { return }
            await locked.syncFromChannel()
        }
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
        } catch BiometricGate.Failure.cancelled, BiometricGate.Failure.interrupted {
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
        } catch BiometricGate.Failure.cancelled, BiometricGate.Failure.interrupted {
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
                                } catch BiometricGate.Failure.cancelled, BiometricGate.Failure.interrupted {
                                    // Keep toggle off when cancelled or interrupted.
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
                Picker("Auto-lock", selection: $autoLockMs) {
                    ForEach(LockedFolderPolicy.autoLockOptionsMs, id: \.self) { ms in
                        Text(LockedFolderPolicy.autoLockLabel(ms: ms)).tag(ms)
                    }
                }
            } header: {
                Text("App Lock")
            } footer: {
                Text("Locks Lelvo and blurs the app switcher after this time in the background. Applies to both App Lock and an open Locked Folder.")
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
                LabeledContent("Unlock with", value: BiometricGate.biometryTitle)
            } header: {
                Text("Locked Folder")
            } footer: {
                Text("Keeps chosen photos hidden from timeline, search, and exports, synced encrypted across your devices. When hidden, Locked Folder stays reachable here. Existing locked items remain viewable even if Plus ends.")
            }
        }
        .navigationTitle("App Lock & Locked Folder")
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
