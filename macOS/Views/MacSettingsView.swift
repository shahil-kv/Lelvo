import SwiftUI
import LelvoCore
import ServiceManagement

/// Lelvo → Settings… (⌘,): native macOS sidebar-detail settings window.
struct MacSettingsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var selectedPane: SettingsPane? = .general

    enum SettingsPane: String, Identifiable, Hashable {
        case general, backup, libraries, encryption, memories, locked, storage, saveAll, secondCopy, export, logs, about
        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: return "General"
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
            case .backup: return "icloud.and.arrow.up"
            case .libraries: return "photo.stack"
            case .encryption: return "lock.shield"
            case .memories: return "photo.on.rectangle.angled"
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
            case .backup, .libraries: return DS.ColorToken.brand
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
                    if ProStore.offered {
                        paneRow(.locked)
                    }
                    paneRow(.storage)
                    if app.onboardingComplete {
                        paneRow(.saveAll)
                    }
                    if ProStore.offered {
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
    @ObservedObject private var updater = MacUpdateChecker.shared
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
            Section("Updates") {
                LabeledContent("Version", value: updater.currentVersion)
                HStack {
                    if updater.checking {
                        ProgressView().controlSize(.small)
                        Text("Checking for updates…").foregroundStyle(.secondary)
                    } else if let available = updater.available {
                        Label("Lelvo \(available.version) is available", systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(DS.ColorToken.brand)
                        Spacer()
                        Button("Download Update") { updater.openDownload() }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Text(updater.statusText ?? "You're up to date.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Check for Updates") {
                            Task { await updater.checkNow() }
                        }
                    }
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

/// Checks GitHub Releases for a newer macOS build (zero extra dependencies). Quietly checks at most once every 12 h
/// on launch; shows a one-time dismissible banner only when a newer version is available, and does nothing on latest.
@MainActor
final class MacUpdateChecker: ObservableObject {
    static let shared = MacUpdateChecker()

    struct AvailableUpdate: Equatable {
        let version: String
        let downloadURL: URL
    }

    @Published private(set) var available: AvailableUpdate?
    @Published private(set) var checking = false
    @Published private(set) var statusText: String?
    @Published private var dismissedVersion: String?

    private static let dismissedKey = "dismissedMacUpdateVersion"
    private static let lastCheckKey = "lastMacUpdateCheck"
    private static let releaseEndpoint = URL(string: "https://api.github.com/repos/shahil-kv/Lelvo/releases/latest")!
    private static let fallbackReleaseURL = URL(string: "https://github.com/shahil-kv/Lelvo/releases/latest")!

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    /// Non-nil only when a newer version exists and hasn't been dismissed with the × button.
    var bannerUpdate: AvailableUpdate? {
        guard let available, dismissedVersion != available.version else { return nil }
        return available
    }

    private init() {
        dismissedVersion = UserDefaults.standard.string(forKey: Self.dismissedKey)
    }

    func dismissBanner() {
        guard let version = available?.version else { return }
        dismissedVersion = version
        UserDefaults.standard.set(version, forKey: Self.dismissedKey)
    }

    func openDownload() {
        NSWorkspace.shared.open(available?.downloadURL ?? Self.fallbackReleaseURL)
    }

    /// Automatic quiet check on launch (at most once every 12 hours; skipped in demo/UI tests).
    func checkIfDue() async {
        guard !DemoMode.isActive, !UITestSupport.isRunning else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        if last > 0, Date().timeIntervalSince1970 - last < 12 * 3600 { return }
        await fetch(manual: false)
    }

    /// Explicit "Check for Updates" in Settings.
    func checkNow() async {
        await fetch(manual: true)
    }

    private func fetch(manual: Bool) async {
        guard !checking else { return }
        checking = true
        if manual { statusText = nil }
        defer { checking = false }
        var req = URLRequest(url: Self.releaseEndpoint)
        req.timeoutInterval = 10
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Lelvo-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                if manual { statusText = "Couldn't check for updates right now." }
                return
            }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let latest = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            if Self.isNewer(latest, than: currentVersion) {
                let dmgURL = release.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
                    .flatMap { URL(string: $0.browser_download_url) }
                let pageURL = URL(string: release.html_url) ?? Self.fallbackReleaseURL
                available = AvailableUpdate(version: latest, downloadURL: dmgURL ?? pageURL)
                statusText = nil
            } else {
                available = nil
                if manual { statusText = "You're on the latest version." }
            }
        } catch {
            if manual { statusText = "Couldn't check for updates. Check your connection." }
        }
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
        let tag_name: String
        let html_url: String
        let assets: [Asset]
    }

    private static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let b = current.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }
}

/// Subtle, dismissible top bar shown once when a newer macOS release is available.
struct MacUpdateBanner: View {
    let update: MacUpdateChecker.AvailableUpdate
    let onUpdate: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(DS.ColorToken.brand)
            Text("Lelvo \(update.version) is available.")
                .font(.subheadline.weight(.medium))
            Spacer()
            Button("Download", action: onUpdate)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss update notice")
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, 8)
        .background(DS.ColorToken.surfaceSubtle)
    }
}
