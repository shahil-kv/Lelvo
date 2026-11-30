import SwiftUI
import LelvoCore
import ServiceManagement

/// Lelvo → Settings… (⌘,): one pane per topic, like the system apps.
struct MacSettingsView: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { MacGeneralSettings() }
            Tab("Backup", systemImage: "icloud.and.arrow.up") {
                NavigationStack { BackupOptionsView().formStyle(.grouped) }
            }
            // Libraries and Export are about a library; they appear once storage is connected.
            if app.onboardingComplete {
                Tab("Libraries", systemImage: "photo.stack") {
                    NavigationStack { LibrarySettingsView() }
                }
            }
            Tab("Memories", systemImage: "sparkles") { MemoriesSettingsView() }
            if ProStore.offered { Tab("Locked", systemImage: "lock.fill") { LockedFolderSettingsView().formStyle(.grouped) } }
            Tab("Storage", systemImage: "internaldrive") { StorageSettingsView().formStyle(.grouped) }
            if ProStore.offered { Tab("Second Copy", systemImage: "externaldrive.badge.checkmark") { MacSecondCopyView() } }
            if app.onboardingComplete {
                Tab("Export", systemImage: "square.and.arrow.down.on.square") { ExportLibraryView().formStyle(.grouped) }
            }
            Tab("Logs", systemImage: "doc.text.magnifyingglass") { NavigationStack { LogsView() } }
            Tab("About", systemImage: "info.circle") { NavigationStack { AboutView() } }
        }
        // Wide enough for all ten tabs: at 620 pt the last ones (About) went into an overflow menu.
        .frame(width: 860, height: 520)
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
                } header: { Text("Backup") } footer: { Text(OnboardingCopy.current.noStorageBackupBody) }
            } else {
                Section(StorageWords.current.name) {
                    LabeledContent("Signed in as", value: accountName)
                    LabeledContent("Library", value: libraryName)
                    LabeledContent("Encryption", value: env.library.isEncrypted ? "End-to-end" : "Standard")
                    if let days = accountTtl {
                        if days >= 730 {
                            Label("Account kept for 2 years without use", systemImage: "checkmark.shield.fill").foregroundStyle(.green)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Telegram deletes inactive accounts after \(days >= 365 ? "\(days / 365) year" : "\(days / 30) months"), and your library with them.",
                                      systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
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
                Section {
                    Button("Sign Out and Reset This Mac…", role: .destructive) { confirmReset = true }
                } footer: {
                    Text("Signs this Mac out of \(StorageWords.current.name) and removes Lelvo's local data. \(StorageWords.current.YourLibrary) isn't touched.")
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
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
            Button("Sign Out", role: .destructive) {
                app.reset()
                // Settings is its own window: close it and show the welcome screen in the main window.
                dismiss()
                openWindow(id: MacNavigation.mainWindowId)
            }
        } message: {
            Text("This Mac is signed out of \(StorageWords.current.name) and Lelvo's local data is removed. Your backup in \(StorageWords.current.name) isn't touched; sign in again to get it back.")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: !app.onboardingComplete ? "icloud.slash" : (activity.isRunning ? "icloud.and.arrow.up.fill" : "checkmark.icloud.fill"))
                    .font(.title2)
                    .foregroundStyle(!app.onboardingComplete ? Color.secondary : (activity.isRunning ? Color.accentColor : .green))
                    .symbolEffect(.pulse, isActive: activity.isRunning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(!app.onboardingComplete ? "Backup off" : (activity.isRunning ? "Backing up" : (paused ? "Backup paused" : "Lelvo")))
                        .font(.headline)
                    Text(statusText).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if activity.isRunning && activity.total > 0 {
                ProgressView(value: Double(activity.done), total: Double(max(activity.total, 1)))
                ForEach(activity.lanes.sorted(by: { $0.key < $1.key }), id: \.key) { _, lane in
                    HStack {
                        Text(lane.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if lane.total > 0 {
                            Text("\(Int(Double(lane.sent) / Double(max(lane.total, 1)) * 100))%").monospacedDigit()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                if app.onboardingComplete {
                    if activity.isRunning {
                        Button("Pause") { AppEnvironment.shared.engine.pause() }
                    } else {
                        Button("Back Up Now") { ContinuedBackup.start(everything: true) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                Spacer()
                Button("Open Lelvo") {
                    openWindow(id: MacNavigation.mainWindowId)
                    NSApp.activate()
                }
            }
            HStack {
                SettingsLink { Text("Settings…") }.buttonStyle(.link)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.link)
            }
            .font(.caption)
        }
        .padding(16)
        .frame(width: 300)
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
