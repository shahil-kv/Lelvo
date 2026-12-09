import SwiftUI
import LelvoCore
import ServiceManagement

/// Lelvo → Settings… (⌘,): native macOS sidebar-detail settings window.
struct MacSettingsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var selectedPane: SettingsPane? = .general

    enum SettingsPane: String, Identifiable, Hashable {
        case general, plus, backup, libraries, encryption, memories, locked, storage, saveAll, secondCopy, export, logs, about
        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: return "General"
            case .plus: return "Lelvo Plus"
            case .backup: return "Backup"
            case .libraries: return "Libraries"
            case .encryption: return "Encryption"
            case .memories: return "Memories"
            case .locked: return "Locked Folder"
            case .storage: return "Storage"
            case .saveAll: return "Save All to Photos"
            case .secondCopy: return "Second Copy"
            case .export: return "Export"
            case .logs: return "Logs"
            case .about: return "About"
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .plus: return "sparkles"
            case .backup: return "icloud.and.arrow.up"
            case .libraries: return "photo.stack"
            case .encryption: return "lock.shield"
            case .memories: return "sparkles"
            case .locked: return "lock.fill"
            case .storage: return "internaldrive"
            case .saveAll: return "photo.on.rectangle.angled"
            case .secondCopy: return "externaldrive.badge.checkmark"
            case .export: return "square.and.arrow.down.on.square"
            case .logs: return "doc.text.magnifyingglass"
            case .about: return "info.circle"
            }
        }

        var tint: Color {
            switch self {
            case .general: return .secondary
            case .plus, .backup, .libraries: return DS.ColorToken.brand
            case .encryption: return DS.ColorToken.verified
            case .memories: return .orange
            case .locked: return .indigo
            case .storage, .saveAll, .secondCopy, .export: return .blue
            case .logs, .about: return .secondary
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedPane) {
                Section("Account & Backup") {
                    paneRow(.general)
                    if PlusStore.offered {
                        paneRow(.plus)
                    }
                    paneRow(.backup)
                    if app.onboardingComplete {
                        paneRow(.libraries)
                        if AppEnvironment.shared.library.isEncrypted {
                            paneRow(.encryption)
                        }
                    }
                }
                Section("Library & Data") {
                    paneRow(.memories)
                    if PlusStore.offered {
                        paneRow(.locked)
                    }
                    paneRow(.storage)
                    if app.onboardingComplete {
                        paneRow(.saveAll)
                    }
                    if PlusStore.offered {
                        paneRow(.secondCopy)
                    }
                    if app.onboardingComplete {
                        paneRow(.export)
                    }
                }
                Section("Diagnostics") {
                    paneRow(.logs)
                    paneRow(.about)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 235)
        } detail: {
            detailView(for: selectedPane ?? .general)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 780, height: 560)
        .onChange(of: app.onboardingComplete) { _, connected in
            if !connected, [.libraries, .encryption, .saveAll, .export].contains(selectedPane) {
                selectedPane = .general
            }
        }
    }

    private func paneRow(_ pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            Image(systemName: pane.symbol)
                .foregroundStyle(pane.tint)
        }
        .tag(pane)
    }

    @ViewBuilder
    private func detailView(for pane: SettingsPane) -> some View {
        switch pane {
        case .general:
            MacGeneralSettings()
        case .plus:
            PlusPaywallView(isModal: false)
        case .backup:
            NavigationStack { BackupOptionsView().formStyle(.grouped) }
        case .libraries:
            NavigationStack { LibrarySettingsView() }
        case .encryption:
            NavigationStack { EncryptionSettingsView().formStyle(.grouped) }
        case .memories:
            MemoriesSettingsView()
        case .locked:
            LockedFolderSettingsView().formStyle(.grouped)
        case .storage:
            StorageSettingsView().formStyle(.grouped)
        case .saveAll:
            NavigationStack { SaveAllToPhotosView().formStyle(.grouped) }
        case .secondCopy:
            MacSecondCopyView()
        case .export:
            ExportLibraryView().formStyle(.grouped)
        case .logs:
            NavigationStack { LogsView() }
        case .about:
            NavigationStack { AboutView() }
        }
    }
}

private struct MacGeneralSettings: View {
    @EnvironmentObject private var app: AppModel
    @AppStorage(Prefs.Key.autoBackup) private var autoBackup = false
    @AppStorage(MacPrefs.showMenuBarExtra) private var showMenuBarExtra = true
    @State private var accountName = "…"
    @State private var libraryName = LibraryService.titleDefault
    @State private var accountTtl: Int?
    @State private var confirmReset = false
    @State private var confirmSwitch = false
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @State private var error: String?
    /// Off until the person turns it on: a login item needs their consent (App Store guideline 2.4.5).
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    private var env: AppEnvironment { AppEnvironment.shared }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            AppLog.shared.warn("Open at login not changed: \(error.localizedDescription)")
            self.error = on ? "Lelvo couldn't be added to your login items. Add it in System Settings > General > Login Items."
                            : "Lelvo couldn't be removed from your login items. Remove it in System Settings > General > Login Items."
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    var body: some View {
        Form {
            if !app.onboardingComplete {
                Section {
                    LabeledContent("Storage", value: "Not connected")
                    Button(OnboardingCopy.current.backupCardButton) {
                        dismiss()
                        openWindow(id: MacNavigation.mainWindowId)
                        app.showStorageChooser = true
                    }
                    .buttonStyle(.borderedProminent)
                } header: { Text("Backup") } footer: { Text(OnboardingCopy.current.noStorageBackupBody) }
            } else {
                Section(StorageWords.current.name) {
                    LabeledContent("Signed in as", value: accountName)
                    LabeledContent("Library", value: libraryName)
                    LabeledContent("Encryption") {
                        StatusPill(
                            text: env.library.isEncrypted
                                ? (env.library.needsHeaderUpgrade ? "Add recovery key" : "End-to-end")
                                : "Standard",
                            symbol: env.library.isEncrypted
                                ? (env.library.needsHeaderUpgrade ? "exclamationmark.triangle.fill" : "lock.fill")
                                : "lock.open",
                            tint: env.library.isEncrypted
                                ? (env.library.needsHeaderUpgrade ? DS.ColorToken.attention : DS.ColorToken.verified)
                                : .secondary
                        )
                    }
                    if let days = accountTtl {
                        if days >= 730 {
                            Label("Account kept for 2 years without use", systemImage: "checkmark.shield.fill")
                                .foregroundStyle(DS.ColorToken.verified)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Telegram deletes inactive accounts after \(days >= 365 ? "\(days / 365) year" : "\(days / 30) months"), and your library with them.",
                                      systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(DS.ColorToken.attention)
                                Button("Change to 2 years (the maximum)") {
                                    Task {
                                        do { try await env.td.setAccountTtl(days: 730); accountTtl = 730 }
                                        catch { self.error = error.localizedDescription }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Section {
                // Does nothing without storage, so it comes with it, as on iPhone and Android.
                if app.onboardingComplete { Toggle("Back up new photos automatically", isOn: $autoBackup) }
                Toggle("Show Lelvo in the menu bar", isOn: $showMenuBarExtra)
                Toggle("Open at login", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
            } header: { Text(app.onboardingComplete ? "Backup" : "App") } footer: {
                if app.onboardingComplete {
                    Text(autoBackup ? "While Lelvo is open (even with its window closed), new photos are backed up about a minute after they reach Photos. Turn on Open at login so this continues after a restart."
                                    : "Nothing uploads on its own: use Back Up Now, or Back Up on the photos you choose.")
                }
            }
            if app.onboardingComplete {
                Section("Account") {
                    if OnboardingCopy.current.kinds.count > 1 {
                        Button("Change Storage…") { confirmSwitch = true }
                    }
                    Button("Sign Out and Reset This Mac…", role: .destructive) { confirmReset = true }
                }
                Section {
                    Button("Delete Library…", role: .destructive) { deleting = true }
                } header: {
                    Text("Danger zone").foregroundStyle(.red)
                } footer: {
                    Text(StorageWords.current.deleteSummary(libraryName: libraryName, deviceName: "Mac"))
                }
            }
            if let error { Text(error).foregroundStyle(DS.ColorToken.destructive).font(.callout) }
        }
        .formStyle(.grouped)
        .task {
            guard app.onboardingComplete else { return }
            if env.usesTelegram {
                accountName = await env.td.displayName() ?? (env.td.isReady ? "—" : "Not connected")
            } else {
                // The Google account's name, from Drive; never Telegram's state for a Drive library.
                accountName = (try? await env.storage?.account().displayName).flatMap { $0.isEmpty ? nil : $0 } ?? "Not connected"
            }
            libraryName = await env.library.title()
            if env.usesTelegram { accountTtl = await env.td.accountTtlDays() }
        }
        .alert("Sign out of Lelvo?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) { leave(chooseStorage: false) }
        } message: {
            Text("This Mac is signed out of \(StorageWords.current.name) and Lelvo's local data is removed. Your backup in \(StorageWords.current.name) isn't touched; sign in again to get it back.")
        }
        .alert("Sign out of \(StorageWords.current.name)?", isPresented: $confirmSwitch) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out and Choose", role: .destructive) { leave(chooseStorage: true) }
        } message: {
            Text("\(StorageWords.current.YourLibrary) stays as it is. Next, choose where to back up.")
        }
        .sheet(isPresented: $deleting) {
            DeleteLibraryView { chooseStorage in
                deleting = false
                leave(chooseStorage: chooseStorage)
            }
            .frame(minWidth: 460, minHeight: 420)
        }
    }

    private func leave(chooseStorage: Bool) {
        app.reset()
        // Settings is its own window: close it and show the welcome screen in the main window.
        dismiss()
        openWindow(id: MacNavigation.mainWindowId)
        guard chooseStorage else { return }
        Task {
            await app.waitForReset()
            app.showStorageChooser = true
        }
    }
}

// MARK: - Menu bar

struct MenuBarIcon: View {
    @EnvironmentObject private var activity: BackupActivity

    var body: some View {
        Image(systemName: activity.isRunning ? "arrow.triangle.2.circlepath.icloud" : "photo.on.rectangle.angled")
    }
}

/// The menu bar panel: backup status at a glance, with Back Up Now / Pause and a way back to the window.
struct MenuBarStatusView: View {
    @EnvironmentObject private var activity: BackupActivity
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var navigation: MacNavigation
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.Key.backupPaused) private var paused = false

    private var statusColor: Color {
        if !app.onboardingComplete { return .secondary }
        if activity.isRunning { return DS.ColorToken.brand }
        if paused { return DS.ColorToken.attention }
        return DS.ColorToken.verified
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                Image(systemName: !app.onboardingComplete ? "icloud.slash" : (activity.isRunning ? "icloud.and.arrow.up.fill" : "checkmark.icloud.fill"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .frame(width: 34, height: 34)
                    .background(statusColor.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                    .symbolEffect(.pulse, isActive: activity.isRunning)

                VStack(alignment: .leading, spacing: 2) {
                    Text(!app.onboardingComplete ? "Backup off" : (activity.isRunning ? "Backing up" : (paused ? "Backup paused" : "Lelvo")))
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }

            if activity.isRunning && activity.total > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(activity.done), total: Double(max(activity.total, 1)))
                        .tint(DS.ColorToken.brand)
                    ForEach(activity.lanes.sorted(by: { $0.key < $1.key }), id: \.key) { _, lane in
                        HStack {
                            Text(lane.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if lane.total > 0 {
                                Text("\(Int(Double(lane.sent) / Double(max(lane.total, 1)) * 100))%").monospacedDigit()
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(DS.ColorToken.surfaceSubtle, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
            }

            HStack(spacing: DS.Spacing.xs) {
                if app.onboardingComplete {
                    if activity.isRunning {
                        Button("Pause") { AppEnvironment.shared.engine.pause() }
                            .frame(maxWidth: .infinity)
                    } else {
                        Button("Back Up Now") { ContinuedBackup.start(everything: true) }
                            .buttonStyle(.borderedProminent)
                            .frame(maxWidth: .infinity)
                    }
                }
                Button("Open Lelvo") {
                    openWindow(id: MacNavigation.mainWindowId)
                    NSApp.activate()
                }
                .frame(maxWidth: app.onboardingComplete ? nil : .infinity)
            }

            Divider()

            HStack {
                SettingsLink { Text("Settings…") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(DS.Spacing.md)
        .frame(width: 310)
    }

    private var statusText: String {
        if !app.onboardingComplete { return "Open Lelvo to turn on backup." }
        if activity.isRunning {
            if let notice = activity.notice { return notice }
            return activity.total > 0 ? "\(activity.done) of \(activity.total) done · \(activity.remaining) left" : "Preparing…"
        }
        if let summary = activity.lastSummary { return summary.text }
        if let last = UserDefaults.standard.object(forKey: Prefs.Key.lastBackupAt) as? Date { return "Last upload \(Format.relative(last))" }
        return "Your photos, in your own \(StorageWords.current.name)."
    }
}
