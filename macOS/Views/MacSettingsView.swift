import SwiftUI
import LelvoCore
import ServiceManagement
import Security

/// Lelvo → Settings… (⌘,): native macOS tabbed preferences window (Apple Photos / Safari pattern).
struct MacSettingsView: View {
    @EnvironmentObject private var app: AppModel
    @State private var selectedTab: SettingsTab = .general

    enum SettingsTab: Hashable {
        case general, plus, backup, libraries, storage, diagnostics
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            MacGeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)

            if PlusStore.offered {
                PlusPaywallView(isModal: false)
                    .tabItem { Label("Plus", systemImage: "sparkles") }
                    .tag(SettingsTab.plus)
            }

            MacBackupSettingsTab()
                .tabItem { Label("Backup", systemImage: "icloud.and.arrow.up") }
                .tag(SettingsTab.backup)

            MacLibrariesSettingsTab()
                .tabItem { Label("Libraries", systemImage: "photo.stack") }
                .tag(SettingsTab.libraries)

            MacStorageSettingsTab()
                .tabItem { Label("Storage", systemImage: "internaldrive") }
                .tag(SettingsTab.storage)

            MacDiagnosticsSettingsTab()
                .tabItem { Label("Logs", systemImage: "doc.text.magnifyingglass") }
                .tag(SettingsTab.diagnostics)
        }
        .tint(Color.brandAccent)
        .frame(width: 700, height: 560)
    }
}

private struct MacSubTabBar<Tab: Hashable & Identifiable>: View {
    let tabs: [(tab: Tab, title: String)]
    @Binding var selection: Tab

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selection) {
                ForEach(tabs, id: \.tab) { item in
                    Text(item.title).tag(item.tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
        }
    }
}

private struct MacBackupSettingsTab: View {
    private enum SubTab: String, Identifiable, Hashable {
        case options, secondCopy
        var id: String { rawValue }
    }
    @State private var subTab: SubTab = .options

    var body: some View {
        VStack(spacing: 0) {
            if PlusStore.offered && PlusReleaseFlags.macSecondCopy {
                MacSubTabBar(tabs: [(.options, "Backup"), (.secondCopy, "Second Copy")], selection: $subTab)
            }
            switch subTab {
            case .options:
                NavigationStack { BackupOptionsView().formStyle(.grouped) }
            case .secondCopy:
                MacSecondCopyView()
            }
        }
    }
}

private struct MacLibrariesSettingsTab: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var shareLinks = ShareLinkService.shared
    private enum SubTab: String, Identifiable, Hashable {
        case libraries, encryption, memories, locked, shareLinks
        var id: String { rawValue }
    }
    @State private var subTab: SubTab = .libraries

    private var availableTabs: [(tab: SubTab, title: String)] {
        var list: [(SubTab, String)] = []
        if app.onboardingComplete {
            list.append((.libraries, "Libraries"))
            if AppEnvironment.shared.library.isEncrypted {
                list.append((.encryption, "Encryption"))
            }
        }
        list.append((.memories, "Memories"))
        if PlusStore.offered && PlusReleaseFlags.lockedFolder {
            list.append((.locked, "Locked Folder"))
        }
        if PlusStore.offered && PlusReleaseFlags.encryptedSharing {
            let caps = StorageCapabilities.forKind(AppEnvironment.shared.library.location?.kind ?? .telegram)
            if app.onboardingComplete && (caps.supportsPublicShareLinks || GoogleSignIn.isSignedIn || !shareLinks.activeLinks.isEmpty) {
                list.append((.shareLinks, "Share Links"))
            }
        }
        return list
    }

    var body: some View {
        let tabs = availableTabs
        let active = tabs.contains(where: { $0.tab == subTab }) ? subTab : (tabs.first?.tab ?? .memories)
        VStack(spacing: 0) {
            if tabs.count > 1 {
                MacSubTabBar(tabs: tabs, selection: Binding(get: { active }, set: { subTab = $0 }))
            }
            switch active {
            case .libraries:
                NavigationStack { LibrarySettingsView() }
            case .encryption:
                NavigationStack { EncryptionSettingsView().formStyle(.grouped) }
            case .memories:
                MemoriesSettingsView()
            case .locked:
                LockedFolderSettingsView(onOpenLockedFolder: {
                    MacNavigation.shared.selection = .locked
                    openWindow(id: MacNavigation.mainWindowId)
                    NSApp.activate(ignoringOtherApps: true)
                }).formStyle(.grouped)
            case .shareLinks:
                ShareLinksView().formStyle(.grouped)
            }
        }
    }
}

private struct MacStorageSettingsTab: View {
    @EnvironmentObject private var app: AppModel
    private enum SubTab: String, Identifiable, Hashable {
        case cache, insights, saveAll, export
        var id: String { rawValue }
    }
    @State private var subTab: SubTab = .cache

    private var availableTabs: [(tab: SubTab, title: String)] {
        var list: [(SubTab, String)] = [(.cache, "Cache")]
        if app.onboardingComplete {
            if PlusStore.offered && PlusReleaseFlags.offlineTravelAndInsights {
                list.append((.insights, "Insights"))
            }
            list.append((.saveAll, "Save All to Photos"))
            list.append((.export, "Export"))
        }
        return list
    }

    var body: some View {
        let tabs = availableTabs
        let active = tabs.contains(where: { $0.tab == subTab }) ? subTab : .cache
        VStack(spacing: 0) {
            if tabs.count > 1 {
                MacSubTabBar(tabs: tabs, selection: Binding(get: { active }, set: { subTab = $0 }))
            }
            switch active {
            case .cache:
                StorageSettingsView().formStyle(.grouped)
            case .insights:
                LibraryInsightsView()
            case .saveAll:
                NavigationStack { SaveAllToPhotosView().formStyle(.grouped) }
            case .export:
                ExportLibraryView().formStyle(.grouped)
            }
        }
    }
}

private struct MacDiagnosticsSettingsTab: View {
    private enum SubTab: String, Identifiable, Hashable {
        case logs, about
        var id: String { rawValue }
    }
    @State private var subTab: SubTab = .logs

    var body: some View {
        VStack(spacing: 0) {
            MacSubTabBar(tabs: [(.logs, "Logs"), (.about, "About")], selection: $subTab)
            switch subTab {
            case .logs:
                MacLogsView()
            case .about:
                NavigationStack { AboutView() }
            }
        }
    }
}

/// Native macOS diagnostics log viewer with a fixed top control bar (no overlapping floating pills)
/// and a selectable SF Mono console view.
private struct MacLogsView: View {
    @State private var days: [AppLog.LogDay] = []
    @State private var selectedDay: String? = nil
    @State private var initialized = false
    @State private var chunks: [String] = []
    @State private var copied = false

    private var selectedLabel: String {
        if let selectedDay, let day = days.first(where: { $0.dateString == selectedDay }) {
            return "\(day.dateString) · \(Format.bytes(day.bytes))"
        }
        let totalBytes = days.reduce(Int64(0)) { $0 + $1.bytes }
        return "All (\(days.count) \(days.count == 1 ? "day" : "days")) · \(Format.bytes(totalBytes))"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !days.isEmpty {
                    Menu {
                        ForEach(days) { day in
                            Button {
                                selectedDay = day.dateString
                            } label: {
                                if selectedDay == day.dateString {
                                    Label("\(day.dateString) (\(Format.bytes(day.bytes)))", systemImage: "checkmark")
                                } else {
                                    Text("\(day.dateString) (\(Format.bytes(day.bytes)))")
                                }
                            }
                        }
                        if days.count > 1 {
                            Divider()
                            Button {
                                selectedDay = nil
                            } label: {
                                if selectedDay == nil {
                                    Label("All (\(days.count) days)", systemImage: "checkmark")
                                } else {
                                    Text("All (\(days.count) days)")
                                }
                            }
                        }
                    } label: {
                        Label(selectedLabel, systemImage: "calendar")
                    }
                    .controlSize(.small)
                } else {
                    Text("No logs yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    let text = chunks.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(chunks.isEmpty)

                Button {
                    Task {
                        let url = await Task.detached(priority: .userInitiated) {
                            AppLog.shared.exportFile(day: nil)
                        }.value
                        if let url {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .controlSize(.small)
                .disabled(days.isEmpty && chunks.isEmpty)

                Button(role: .destructive) {
                    AppLog.shared.clear()
                    days = []
                    selectedDay = nil
                    chunks = []
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .disabled(days.isEmpty && chunks.isEmpty)
                .help("Clear logs")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            ScrollView {
                if chunks.isEmpty {
                    Text("No log entries yet.")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(chunks.enumerated()), id: \.offset) { _, block in
                            Text(block)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(14)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .task {
            let loadedDays = await Task.detached(priority: .userInitiated) { AppLog.shared.availableDays() }.value
            days = loadedDays
            if !initialized {
                selectedDay = loadedDays.first?.dateString
                initialized = true
            }
            await reloadSelected()
        }
        .onChange(of: selectedDay) { _, _ in
            Task { await reloadSelected() }
        }
    }

    private func reloadSelected() async {
        let day = selectedDay
        let blocks = await Task.detached(priority: .userInitiated) {
            let text = AppLog.shared.contents(day: day)
            guard !text.isEmpty else { return [String]() }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let strideSize = 80
            var out: [String] = []
            out.reserveCapacity((lines.count + strideSize - 1) / strideSize)
            var i = 0
            while i < lines.count {
                let end = min(i + strideSize, lines.count)
                out.append(lines[i..<end].joined(separator: "\n"))
                i = end
            }
            return out
        }.value
        chunks = blocks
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
    @State private var showS3Setup = false
    @State private var showWebDAVSetup = false
    @ObservedObject private var plus = PlusStore.shared
    @ObservedObject private var s3 = S3ConnectionService.shared
    @ObservedObject private var webdav = WebDAVConnectionService.shared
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
                    LabeledContent("Storage") {
                        HStack(spacing: 12) {
                            Text("Not connected")
                                .foregroundStyle(.secondary)
                            Button(OnboardingCopy.current.backupCardButton) {
                                dismiss()
                                openWindow(id: MacNavigation.mainWindowId)
                                app.showStorageChooser = true
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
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
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if updater.checking {
                            ProgressView().controlSize(.small)
                            Text("Checking for updates…").foregroundStyle(.secondary)
                        } else if case .downloading(let progress) = updater.installPhase {
                            ProgressView(value: progress)
                                .frame(maxWidth: 180)
                            Text("Downloading \(Int((progress * 100).rounded()))%…")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Spacer()
                            Button("Cancel") { updater.cancelInstall() }
                        } else if case .verifying = updater.installPhase {
                            ProgressView().controlSize(.small)
                            Text("Verifying update…").foregroundStyle(.secondary)
                        } else if case .installing = updater.installPhase {
                            ProgressView().controlSize(.small)
                            Text("Installing and relaunching…").foregroundStyle(.secondary)
                        } else if let available = updater.available {
                            Label("Lelvo \(available.version) is available", systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(DS.ColorToken.brand)
                            Spacer()
                            if available.zipURL != nil {
                                Button("Update & Relaunch") { updater.installUpdate() }
                                    .buttonStyle(.borderedProminent)
                            } else {
                                Button("Download Update") { updater.openDownload() }
                                    .buttonStyle(.borderedProminent)
                            }
                        } else {
                            Text(updater.statusText ?? "You're up to date.")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Check for Updates") {
                                Task { await updater.checkNow() }
                            }
                        }
                    }
                    if case .failed(let message) = updater.installPhase {
                        HStack {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.red)
                            Spacer()
                            Button("Download Manually") { updater.openDownload() }
                                .controlSize(.small)
                        }
                    }
                }
            }
            if app.onboardingComplete {
                if PlusStore.offered && (s3.isConfigured || webdav.isConfigured || plus.isPlus) {
                    Section("Custom Storage") {
                        if PlusReleaseFlags.s3Storage {
                            LabeledContent("Cloud Storage (S3)") {
                                HStack(spacing: 10) {
                                    Text(s3.savedConfig?.bucket ?? "Not configured")
                                        .foregroundStyle(.secondary)
                                    Button(s3.isConfigured ? "Manage…" : "Set up…") { showS3Setup = true }
                                }
                            }
                        }
                        if PlusReleaseFlags.webdavStorage {
                            LabeledContent("Personal Server (WebDAV)") {
                                HStack(spacing: 10) {
                                    Text(webdav.savedConfig?.displayHost ?? "Not configured")
                                        .foregroundStyle(.secondary)
                                    Button(webdav.isConfigured ? "Manage…" : "Set up…") { showWebDAVSetup = true }
                                }
                            }
                        }
                    }
                }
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
        .sheet(isPresented: $showS3Setup) {
            S3SetupView()
        }
        .sheet(isPresented: $showWebDAVSetup) {
            WebDAVSetupView()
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
        let zipURL: URL?
        let downloadURL: URL
    }

    enum InstallPhase: Equatable {
        case idle
        case downloading(Double)
        case verifying
        case installing
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .downloading, .verifying, .installing: return true
            case .idle, .failed: return false
            }
        }
    }

    @Published private(set) var available: AvailableUpdate?
    @Published private(set) var checking = false
    @Published private(set) var statusText: String?
    @Published private(set) var installPhase: InstallPhase = .idle
    @Published private var dismissedVersion: String?

    private var installTask: Task<Void, Never>?
    private var activeDownload: UpdateDownloadDelegate?

    private static let dismissedKey = "dismissedMacUpdateVersion"
    private static let lastCheckKey = "lastMacUpdateCheck"
    private static let developerTeamId = "47PTVGK8BJ"
    private static let allowedDownloadHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]
    private static let releaseEndpoint = URL(string: "https://api.github.com/repos/shahil-kv/Lelvo/releases/latest")!
    private static let fallbackReleaseURL = URL(string: "https://github.com/shahil-kv/Lelvo/releases/latest")!

    private static func validatedDownloadURL(_ url: URL?) -> URL? {
        guard let url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedDownloadHosts.contains(host) else {
            return nil
        }
        return url
    }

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
        guard let version = available?.version, !installPhase.isBusy else { return }
        dismissedVersion = version
        UserDefaults.standard.set(version, forKey: Self.dismissedKey)
    }

    func openDownload() {
        let target = Self.validatedDownloadURL(available?.downloadURL) ?? Self.fallbackReleaseURL
        NSWorkspace.shared.open(target)
    }

    func cancelInstall() {
        activeDownload?.cancel()
        activeDownload = nil
        installTask?.cancel()
        installTask = nil
        installPhase = .idle
    }

    /// Downloads `Lelvo-mac.zip`, verifies its Developer ID signature and bundle ID, swaps the running `.app`
    /// atomically after exit, and relaunches the updated app automatically.
    func installUpdate() {
        guard let update = available, !installPhase.isBusy else { return }
        guard let zipURL = Self.validatedDownloadURL(update.zipURL) else {
            openDownload()
            return
        }
        let targetApp = Bundle.main.bundleURL
        let parentDir = targetApp.deletingLastPathComponent()
        guard targetApp.pathExtension == "app",
              !targetApp.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath: parentDir.path) else {
            installPhase = .failed("Move Lelvo to Applications to update automatically, or download the installer.")
            return
        }

        installPhase = .downloading(0)
        installTask = Task {
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("LelvoUpdate-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let zipFile = staging.appendingPathComponent("Lelvo-mac.zip")

                let downloader = UpdateDownloadDelegate { [weak self] progress in
                    Task { @MainActor in
                        if case .downloading = self?.installPhase {
                            self?.installPhase = .downloading(progress)
                        }
                    }
                }
                self.activeDownload = downloader
                let downloadedTemp = try await downloader.download(from: zipURL)
                self.activeDownload = nil
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: downloadedTemp, to: zipFile)

                self.installPhase = .verifying
                let expectedBundleId = Bundle.main.bundleIdentifier ?? "app.lelvo.mac"
                let currentVersion = self.currentVersion
                #if DEBUG
                let expectedTeamId = Self.signingTeamIdentifier(for: targetApp)
                #else
                let expectedTeamId = Self.signingTeamIdentifier(for: targetApp) ?? Self.developerTeamId
                #endif

                let extractedApp = try await Task.detached(priority: .userInitiated) {
                    try Self.extractAndVerify(zipFile: zipFile,
                                              staging: staging,
                                              expectedBundleId: expectedBundleId,
                                              expectedTeamId: expectedTeamId,
                                              currentVersion: currentVersion)
                }.value
                try Task.checkCancellation()

                self.installPhase = .installing
                try Self.launchSwapAndRelaunch(newApp: extractedApp, targetApp: targetApp, staging: staging)
                appLog("Updater: applying Lelvo \(update.version) and relaunching")
                NSApp.terminate(nil)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: staging)
                self.activeDownload = nil
                self.installPhase = .idle
            } catch {
                try? FileManager.default.removeItem(at: staging)
                self.activeDownload = nil
                AppLog.shared.error("Updater: failed (\(error.localizedDescription))")
                self.installPhase = .failed(error.localizedDescription)
            }
        }
    }

    private enum UpdateInstallError: LocalizedError {
        case downloadFailed
        case extractFailed
        case appNotFound
        case signatureInvalid
        case teamMismatch
        case notarizationFailed
        case downgradeRejected
        case launchFailed

        var errorDescription: String? {
            switch self {
            case .downloadFailed: return "Couldn't download the update. Check your connection and try again."
            case .extractFailed: return "Couldn't unpack the update archive."
            case .appNotFound: return "The downloaded archive didn't contain Lelvo.app."
            case .signatureInvalid: return "The downloaded update failed Apple code signature verification."
            case .teamMismatch: return "The downloaded update wasn't signed by the same developer."
            case .notarizationFailed: return "The downloaded update failed Apple notarization verification."
            case .downgradeRejected: return "The downloaded update isn't newer than this version of Lelvo."
            case .launchFailed: return "Couldn't start the update installer."
            }
        }
    }

    nonisolated private static func extractAndVerify(zipFile: URL, staging: URL,
                                                     expectedBundleId: String,
                                                     expectedTeamId: String?,
                                                     currentVersion: String) throws -> URL {
        // Fail closed whenever the running app has no Developer ID team (e.g. local ad-hoc builds)
        // so unsigned or mismatched bundles can never bypass signing verification.
        guard let expectedTeamId, !expectedTeamId.isEmpty,
              expectedTeamId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              expectedBundleId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else {
            throw UpdateInstallError.teamMismatch
        }

        let extractDir = staging.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-xk", zipFile.path, extractDir.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw UpdateInstallError.extractFailed }

        let contents = try FileManager.default.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
        guard let appURL = contents.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateInstallError.appNotFound
        }
        guard let extractedBundle = Bundle(url: appURL),
              extractedBundle.bundleIdentifier == expectedBundleId else {
            throw UpdateInstallError.signatureInvalid
        }
        guard let extractedVersion = extractedBundle.infoDictionary?["CFBundleShortVersionString"] as? String,
              Self.isNewer(extractedVersion, than: currentVersion) else {
            throw UpdateInstallError.downgradeRejected
        }

        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--deep", "--strict", appURL.path]
        verify.standardOutput = FileHandle.nullDevice
        verify.standardError = FileHandle.nullDevice
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else { throw UpdateInstallError.signatureInvalid }

        // Require an explicit Developer ID certificate chain anchored to Apple and our Team ID.
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            throw UpdateInstallError.signatureInvalid
        }
        let requirementString = "anchor apple generic and identifier \"\(expectedBundleId)\" and certificate leaf[subject.OU] = \"\(expectedTeamId)\" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementString as CFString, [], &requirement) == errSecSuccess,
              let req = requirement else {
            throw UpdateInstallError.signatureInvalid
        }
        let validityFlags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, validityFlags, req) == errSecSuccess,
              signingTeamIdentifier(for: appURL) == expectedTeamId else {
            throw UpdateInstallError.teamMismatch
        }

        // Verify Apple notarization via Gatekeeper before `apply-update.sh` clears com.apple.quarantine.
        let spctl = Process()
        spctl.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        spctl.arguments = ["--assess", "--type", "execute", "--verbose=2", appURL.path]
        spctl.standardOutput = FileHandle.nullDevice
        spctl.standardError = FileHandle.nullDevice
        try spctl.run()
        spctl.waitUntilExit()
        guard spctl.terminationStatus == 0 else { throw UpdateInstallError.notarizationFailed }

        return appURL
    }

    nonisolated private static func signingTeamIdentifier(for appURL: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Spawns a detached POSIX shell script (all paths passed as positional parameters, never interpolated) that
    /// waits for this process to quit, swaps the verified `.app` into place, cleans up, and relaunches Lelvo.
    private static func launchSwapAndRelaunch(newApp: URL, targetApp: URL, staging: URL) throws {
        let scriptURL = staging.appendingPathComponent("apply-update.sh")
        let script = """
        #!/bin/sh
        PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        STAGING="$4"
        BACKUP="${TARGET_APP}.prev"
        i=0
        while kill -0 "$PID" 2>/dev/null; do
          i=$((i + 1))
          if [ "$i" -ge 300 ]; then
            rm -rf "$STAGING"
            exit 1
          fi
          sleep 0.1
        done
        rm -rf "$BACKUP"
        if mv "$TARGET_APP" "$BACKUP"; then
          if mv "$NEW_APP" "$TARGET_APP"; then
            rm -rf "$BACKUP"
          else
            mv "$BACKUP" "$TARGET_APP"
            rm -rf "$STAGING"
            exit 1
          fi
        else
          rm -rf "$STAGING"
          exit 1
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
        rm -rf "$STAGING"
        /usr/bin/open -n "$TARGET_APP"
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [scriptURL.path,
                            String(ProcessInfo.processInfo.processIdentifier),
                            newApp.path,
                            targetApp.path,
                            staging.path]
        helper.standardInput = nil
        helper.standardOutput = nil
        helper.standardError = nil
        do {
            try helper.run()
        } catch {
            throw UpdateInstallError.launchFailed
        }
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
                let zipURL = release.assets.first(where: { $0.name.lowercased().hasSuffix("-mac.zip") })
                    .flatMap { Self.validatedDownloadURL(URL(string: $0.browser_download_url)) }
                let dmgURL = release.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
                    .flatMap { Self.validatedDownloadURL(URL(string: $0.browser_download_url)) }
                let pageURL = Self.validatedDownloadURL(URL(string: release.html_url)) ?? Self.fallbackReleaseURL
                available = AvailableUpdate(version: latest, zipURL: zipURL, downloadURL: dmgURL ?? pageURL)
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

    nonisolated private static func isNewer(_ candidate: String, than current: String) -> Bool {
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

/// Streams `Lelvo-mac.zip` to a temporary file while reporting download progress without buffering the archive in RAM.
private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var session: URLSession?
    private var finished = false

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func download(from url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let config = URLSessionConfiguration.ephemeral
            config.waitsForConnectivity = false
            let sess = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            let dl = sess.downloadTask(with: url)
            lock.withLock {
                self.continuation = cont
                self.session = sess
                self.task = dl
            }
            dl.resume()
        }
    }

    func cancel() {
        let (dl, sess, cont): (URLSessionDownloadTask?, URLSession?, CheckedContinuation<URL, Error>?) = lock.withLock {
            guard !finished else { return (nil, nil, nil) }
            finished = true
            let c = continuation
            continuation = nil
            return (task, session, c)
        }
        dl?.cancel()
        sess?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("lelvo-dl-\(UUID().uuidString).zip")
        do {
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                throw URLError(.badServerResponse)
            }
            try FileManager.default.moveItem(at: location, to: dest)
            finish(.success(dest))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let err: Error = (error as NSError).code == NSURLErrorCancelled ? CancellationError() : error
            finish(.failure(err))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        let (sess, cont): (URLSession?, CheckedContinuation<URL, Error>?) = lock.withLock {
            guard !finished else { return (nil, nil) }
            finished = true
            let c = continuation
            continuation = nil
            return (session, c)
        }
        sess?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }
}

/// Subtle, dismissible top bar shown once when a newer macOS release is available.
struct MacUpdateBanner: View {
    let update: MacUpdateChecker.AvailableUpdate
    let phase: MacUpdateChecker.InstallPhase
    let onUpdate: () -> Void
    let onCancel: () -> Void
    let onManualDownload: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(DS.ColorToken.brand)
            switch phase {
            case .idle:
                Text("Lelvo \(update.version) is available.")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button(update.zipURL != nil ? "Update & Relaunch" : "Download", action: onUpdate)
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
            case .downloading(let progress):
                Text("Downloading Lelvo \(update.version)… \(Int((progress * 100).rounded()))%")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                ProgressView(value: progress)
                    .frame(width: 140)
                Spacer()
                Button("Cancel", action: onCancel)
                    .controlSize(.small)
            case .verifying:
                ProgressView().controlSize(.small)
                Text("Verifying Lelvo \(update.version)…")
                    .font(.subheadline.weight(.medium))
                Spacer()
            case .installing:
                ProgressView().controlSize(.small)
                Text("Installing and relaunching…")
                    .font(.subheadline.weight(.medium))
                Spacer()
            case .failed(let message):
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                Spacer()
                Button("Download Manually", action: onManualDownload)
                    .controlSize(.small)
                Button("Retry", action: onUpdate)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, 8)
        .background(DS.ColorToken.surfaceSubtle)
    }
}
