import SwiftUI
import UniformTypeIdentifiers
import LelvoCore

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var plus = PlusStore.shared
    @ObservedObject private var locked = LockedFolderStore.shared
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @AppStorage(Prefs.Key.wifiOnly) private var wifiOnly = true
    @AppStorage(Prefs.Key.photosOnMobile) private var photosOnMobile = true
    @AppStorage(Prefs.Key.chargingOnly) private var chargingOnly = false
    @AppStorage(Prefs.Key.mediaFilter) private var mediaFilter = Prefs.MediaFilter.all.rawValue
    @AppStorage(Prefs.Key.autoBackup) private var autoBackup = false

    @State private var accountName = "…"
    @State private var libraryName = LibraryService.titleDefault
    @State private var accountTtl: Int?
    @State private var usage: CloudMediaService.CacheUsage?
    @State private var alert: GalleryAlert?
    @State private var busy = false
    @State private var confirmReset = false
    @State private var confirmSwitch = false
    @State private var deleting = false
    @State private var showHowBackupWorks = false
    @State private var showAddSecondCopy = false
    @State private var showSecondCopyPaywall = false
    @State private var backedUpCount = 0

    private var env: AppEnvironment { AppEnvironment.shared }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if !app.onboardingComplete {
                    // No storage yet: one row that says so, and the way to start. Library and account rows come once
                    // a storage kind is chosen.
                    Section {
                        LabeledContent("Storage", value: "Not connected")
                        Button(OnboardingCopy.current.backupCardButton) {
                            dismiss()
                            // After the sheet has gone: one sheet at a time.
                            Task { try? await Task.sleep(for: .milliseconds(450)); app.openStorageChooser() }
                        }
                    } header: { Text("Backup") } footer: { Text(OnboardingCopy.current.noStorageBackupBody) }
                } else {
                    Section {
                        NavigationLink { LibrarySettingsView() } label: {
                            AccountCard(name: accountName, storage: StorageWords.current.name, library: libraryName,
                                        storageKind: StorageWords.current.kind ?? .telegram)
                        }
                        .onAppear { Task { libraryName = await env.library.title() } }
                        // Only when Telegram would delete the account sooner than the maximum: a fix, not a status.
                        if let days = accountTtl, days < 730 {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Telegram deletes your account after \(days >= 365 ? "\(days / 365) year" : "\(days / 30) months") of inactivity, and your library with it.",
                                      systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote).foregroundStyle(.orange)
                                Button("Change to 2 years (the maximum)") {
                                    run("Set to 2 years") {
                                        try await env.td.setAccountTtl(days: 730)
                                        accountTtl = 730
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                if PlusStore.offered {
                    Section {
                        NavigationLink { PlusPaywallView(isModal: false) } label: {
                            let detail: String = if plus.hasBillingIssue {
                                "Update payment method"
                            } else if let plan = plus.activePlanLabel {
                                "\(plan) · Active"
                            } else if plus.isPlus {
                                "Active"
                            } else {
                                "Extra tools for your library"
                            }
                            ToolLabel("Lelvo Plus", detail, symbol: "sparkles",
                                      tint: plus.hasBillingIssue ? DS.ColorToken.attention : DS.ColorToken.brand)
                        }
                    }
                }

                // Backup rules and export do nothing without storage, so they come with it, as on Android.
                if app.onboardingComplete {
                    Section {
                        Toggle(isOn: $autoBackup) {
                            ToolLabel("Automatic backup", symbol: "icloud.and.arrow.up", tint: .accentColor)
                        }
                        #if os(iOS)
                        .onChange(of: autoBackup) { _, on in
                            Haptics.selection()
                            if on { BackgroundTasks.scheduleAll() }
                        }
                        #endif
                        NavigationLink { BackupOptionsView() } label: {
                            ToolLabel("Backup options", backupSummary, symbol: "slider.horizontal.3", tint: .gray)
                        }
                        if PlusStore.offered && PlusReleaseFlags.multiCopy && (multiCopy.secondaryDestination != nil || multiCopy.canAddSecondCopy) {
                            if let secondary = multiCopy.secondaryDestination {
                                NavigationLink { SecondCopyView(backedUpCount: backedUpCount) } label: {
                                    LabeledContent {
                                        Text(secondary.displayName)
                                            .foregroundStyle(.secondary)
                                    } label: {
                                        ToolLabel("Second copy", symbol: "checkmark.shield", tint: DS.ColorToken.brand)
                                    }
                                }
                            } else {
                                Button {
                                    Haptics.selection()
                                    if plus.isPlus {
                                        showAddSecondCopy = true
                                    } else {
                                        showSecondCopyPaywall = true
                                    }
                                } label: {
                                    LabeledContent {
                                        Text("Off").foregroundStyle(.secondary)
                                    } label: {
                                        ToolLabel("Second copy", symbol: "checkmark.shield", tint: DS.ColorToken.brand)
                                    }
                                }
                                .foregroundStyle(.primary)
                            }
                        }
                    } header: { Text("Backup") } footer: {
                        Text(autoBackup
                             ? "Lelvo backs up when you open it, in short background moments and overnight."
                             : "Nothing uploads on its own. Use Back up now on the Backup tab.")
                    }

                    Section("Privacy") {
                        if env.library.isEncrypted {
                            NavigationLink { EncryptionSettingsView() } label: {
                                LabeledContent {
                                    Text(env.library.needsHeaderUpgrade ? "Add key" : "End-to-end")
                                        .foregroundStyle(env.library.needsHeaderUpgrade ? DS.ColorToken.attention : .secondary)
                                } label: {
                                    ToolLabel("Encryption", "Passphrase & recovery", symbol: "lock", tint: DS.ColorToken.verified)
                                }
                            }
                        } else {
                            LabeledContent { Text("Standard") } label: {
                                ToolLabel("Encryption", symbol: "lock.open", tint: .gray)
                            }
                        }
                        if PlusStore.offered && PlusReleaseFlags.lockedFolder {
                            NavigationLink { LockedFolderSettingsView() } label: {
                                ToolLabel("App Lock & Locked Folder", symbol: "lock.rectangle.stack", tint: DS.ColorToken.brand)
                            }
                        }
                    }
                }

                Section("Photos & Data") {
                    NavigationLink { MemoriesSettingsView() } label: {
                        ToolLabel("Memories", symbol: "photo.on.rectangle.angled", tint: .secondary)
                    }
                    NavigationLink { StorageSettingsView() } label: {
                        LabeledContent {
                            Text(usage.map { Format.bytes($0.thumbnails + $0.originals + $0.telegram) } ?? "…")
                                .monospacedDigit()
                        } label: {
                            ToolLabel("Storage", symbol: "internaldrive", tint: .secondary)
                        }
                    }
                    if app.onboardingComplete {
                        if PlusStore.offered && PlusReleaseFlags.encryptedSharing {
                            let caps = StorageCapabilities.forKind(AppEnvironment.shared.library.location?.kind ?? .telegram)
                            if caps.supportsPublicShareLinks || GoogleSignIn.isSignedIn || !ShareLinkService.shared.activeLinks.isEmpty {
                                NavigationLink { ShareLinksView() } label: {
                                    ToolLabel("Share links", symbol: "link", tint: .secondary)
                                }
                            }
                            #if DEBUG
                            if caps.supportsCollaborativeAlbums || GoogleSignIn.isSignedIn {
                                NavigationLink { SharedAlbumsView() } label: {
                                    ToolLabel("Shared albums", symbol: "person.2.wave.2", tint: .secondary)
                                }
                            }
                            #endif
                        }
                        if PlusStore.offered && PlusReleaseFlags.people {
                            NavigationLink { PeopleView() } label: {
                                ToolLabel("People & Pets", symbol: "person.2", tint: .secondary)
                            }
                        }
                        if PlusStore.offered && PlusReleaseFlags.offlineTravelAndInsights {
                            NavigationLink { LibraryInsightsView() } label: {
                                ToolLabel("Library Insights", symbol: "chart.bar.xaxis", tint: .secondary)
                            }
                        }
                        NavigationLink { ExportLibraryView() } label: {
                            ToolLabel("Download a copy", symbol: "square.and.arrow.down", tint: .secondary)
                        }
                    }
                }

                Section {
                    NavigationLink { HelpSupportView(showHowBackupWorks: $showHowBackupWorks) } label: {
                        ToolLabel("Help & support", symbol: "questionmark.circle", tint: .secondary)
                    }
                    NavigationLink { AboutView() } label: {
                        ToolLabel("About", symbol: "info.circle", tint: .secondary)
                    }
                }
                .foregroundStyle(.primary)

                if app.onboardingComplete {
                    Section {
                        // Only when there's another kind to move to in this build (D-009: no rows that lead nowhere).
                        if OnboardingCopy.current.kinds.count > 1 {
                            Button { confirmSwitch = true } label: {
                                ToolLabel("Change storage", symbol: "arrow.left.arrow.right", tint: .secondary)
                            }
                            .foregroundStyle(.primary)
                        }
                        Button { confirmReset = true } label: {
                            ToolLabel("Sign out", symbol: "rectangle.portrait.and.arrow.right", tint: .secondary)
                        }
                        .foregroundStyle(.primary)
                        Button(role: .destructive) { deleting = true } label: {
                            ToolLabel("Delete library", symbol: "trash", tint: DS.ColorToken.destructive)
                        }
                        .foregroundStyle(DS.ColorToken.destructive)
                    } header: {
                        Text("Account")
                    } footer: {
                        Text(StorageWords.current.deleteSummary(libraryName: libraryName, deviceName: Device.name))
                    }
                }

                Section {} footer: { SettingsFooter() }
            }
            .navigationTitle("Settings")
            // Opened as a sheet from the gear in Photos.
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        Haptics.selection()
                        dismiss()
                    }
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .onAppear { refreshUsage() }
            .sheet(isPresented: $showAddSecondCopy) {
                AddSecondCopySheet()
            }
            .sheet(isPresented: $showSecondCopyPaywall) {
                PlusPaywallView(context: .multiCopy)
            }
            .task {
                refreshUsage()
                backedUpCount = await Task.detached(priority: .utility) {
                    (try? AppEnvironment.shared.store.counts()[.backedUp]) ?? 0
                }.value
                if DemoMode.isActive {
                    accountName = "Demo account"
                    libraryName = "Demo library"
                    return
                }
                guard app.onboardingComplete else { return }
                if env.usesTelegram {
                    accountName = await env.td.displayName() ?? (env.td.isReady ? "—" : "Not connected")
                } else {
                    // The Google account's name, from Drive; never Telegram's state for a Drive library.
                    accountName = (try? await env.storage?.account().displayName).flatMap { $0.isEmpty ? nil : $0 } ?? "Not connected"
                }
                libraryName = await env.library.title()
                // Telegram deletes inactive accounts; Drive doesn't, so there's nothing to warn about there.
                if env.usesTelegram { accountTtl = await env.td.accountTtlDays() }
            }
            .sheet(isPresented: $showHowBackupWorks) {
                HowBackupWorksSheet()
                    #if os(iOS)
                    .presentationDetents([.large])
                    #endif
            }
            .alert("Sign out of Lelvo?", isPresented: $confirmReset) {
                Button("Cancel", role: .cancel) {}
                Button("Sign Out", role: .destructive) { leave(chooseStorage: false) }
            } message: {
                Text("This \(Device.name) is signed out of \(StorageWords.current.name) and Lelvo's local data is removed. Your backup in \(StorageWords.current.name) isn't touched; sign in again to get it back.")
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
            }
            .alert(item: $alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        }
    }

    /// Closes Settings smoothly, wipes local caches/session, and optionally opens the storage chooser afterward.
    private func leave(chooseStorage: Bool) {
        dismiss()
        app.reset(afterSheetDismissal: true, openStorageChooser: chooseStorage)
    }

    private var backupSummary: String {
        let filter = Prefs.MediaFilter(rawValue: mediaFilter) ?? .all
        var parts: [String] = [filter == .all && wifiOnly && photosOnMobile ? "All" : filter.title]
        if wifiOnly { parts.append(photosOnMobile ? "Videos on Wi-Fi" : "Wi-Fi only") }
        if chargingOnly { parts.append("Charging") }
        return parts.joined(separator: " · ")
    }

    private func refreshUsage() {
        Task.detached { let u = AppEnvironment.shared.media.cacheUsage; await MainActor.run { usage = u } }
    }

    private func run(_ success: String?, _ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            do {
                try await work()
                if let success, alert == nil { alert = GalleryAlert(title: success, message: "") }
            } catch {
                alert = GalleryAlert(title: "Something went wrong", message: error.localizedDescription)
                Haptics.error()
            }
            busy = false
        }
    }
}

struct AlbumPickerView: View {
    @AppStorage(Prefs.Key.albumMode) private var mode = Prefs.AlbumMode.all.rawValue
    @State private var albums: [AlbumInfo] = []
    @State private var selected = Prefs.albumIds

    var body: some View {
        List {
            Section {
                Picker("Back up", selection: $mode) {
                    ForEach(Prefs.AlbumMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
            } footer: {
                Text("Shared albums aren't backed up: they hold smaller copies. To back up a photo from one, save it to your library in Photos first.")
            }
            if mode != Prefs.AlbumMode.all.rawValue {
                Section(mode == Prefs.AlbumMode.include.rawValue ? "Include" : "Exclude") {
                    ForEach(albums) { album in
                        Button {
                            if selected.contains(album.id) { selected.remove(album.id) } else { selected.insert(album.id) }
                            Prefs.albumIds = selected
                        } label: {
                            HStack {
                                Text(album.title).foregroundStyle(.primary)
                                Spacer()
                                Text("\(album.count)").foregroundStyle(.secondary)
                                if selected.contains(album.id) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                        .accessibilityAddTraits(selected.contains(album.id) ? .isSelected : [])
                    }
                }
            }
        }
        .navigationTitle("Albums")
        .task {
            albums = await Task.detached(priority: .userInitiated) {
                AppEnvironment.shared.photos.userAlbums()
            }.value
        }
    }
}

struct LogsView: View {
    @State private var days: [AppLog.LogDay] = []
    /// `nil` means all retained days combined; otherwise a specific `"YYYY-MM-DD"` day.
    @State private var selectedDay: String? = nil
    @State private var initialized = false
    /// Split into small line blocks so a 3,000-line log never exceeds iOS Metal's 16,384 px texture height
    /// (a single `Text` with thousands of lines renders completely blank on iOS).
    @State private var chunks: [String] = []
    @State private var share: ShareItems?
    @State private var exporting = false

    private var selectedLabel: String {
        if let selectedDay, let day = days.first(where: { $0.dateString == selectedDay }) {
            return "\(day.dateString) · \(Format.bytes(day.bytes))"
        }
        let totalBytes = days.reduce(Int64(0)) { $0 + $1.bytes }
        return "All (\(days.count) \(days.count == 1 ? "day" : "days")) · \(Format.bytes(totalBytes))"
    }

    var body: some View {
        ScrollView {
            if chunks.isEmpty {
                Text("No log entries yet.")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, block in
                        Text(block)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
        }
        .navigationTitle("Logs")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                // Always share all retained days (up to 10 days) in one tap so bug reports have full context
                // without asking the user to pick dates.
                Button {
                    exportAll()
                } label: {
                    Image(systemName: Device.name == "Mac" ? "folder" : "square.and.arrow.up")
                }
                .disabled(exporting || (days.isEmpty && chunks.isEmpty))
                .accessibilityLabel(Device.name == "Mac" ? "Show all logs in Finder" : "Share all logs")
                Button(role: .destructive) {
                    AppLog.shared.clear()
                    days = []
                    selectedDay = nil
                    chunks = []
                } label: { Image(systemName: "trash") }
                    .disabled(days.isEmpty && chunks.isEmpty)
                    .accessibilityLabel("Clear logs")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if !days.isEmpty {
                    HStack(spacing: 12) {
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
                            HStack(spacing: 5) {
                                Text(selectedLabel)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(DS.ColorToken.brand)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(DS.ColorToken.brandSoft, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .accessibilityLabel("Select log day")
                        Spacer(minLength: 8)
                        Text("Kept for \(AppLog.retentionDays) days")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(Feedback.logPrivacyNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
        }
        .task {
            let found = await Task.detached(priority: .userInitiated) { AppLog.shared.availableDays() }.value
            days = found
            if !initialized {
                initialized = true
                selectedDay = found.first?.dateString
            }
            await loadSelected()
        }
        .onChange(of: selectedDay) { _, _ in
            guard initialized else { return }
            Task { await loadSelected() }
        }
        #if os(iOS)
        .sheet(item: $share) { ActivityView(items: $0.urls) }
        #endif
    }

    private func loadSelected() async {
        let day = selectedDay
        chunks = await Task.detached(priority: .userInitiated) {
            let raw = AppLog.shared.contents(day: day)
            guard !raw.isEmpty else { return [] }
            let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
            let blockSize = 40
            var out: [String] = []
            out.reserveCapacity((lines.count + blockSize - 1) / blockSize)
            var i = 0
            while i < lines.count {
                let end = min(i + blockSize, lines.count)
                out.append(lines[i..<end].joined(separator: "\n"))
                i = end
            }
            return out
        }.value
    }

    private func exportAll() {
        guard !exporting else { return }
        exporting = true
        Task {
            let url = await Task.detached(priority: .userInitiated) {
                AppLog.shared.exportFile(day: nil)
            }.value
            exporting = false
            guard let url else { return }
            #if os(macOS)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            #else
            share = ShareItems(urls: [url])
            #endif
        }
    }
}

struct HelpSupportView: View {
    @Binding var showHowBackupWorks: Bool

    var body: some View {
        Form {
            Section("Guides") {
                Button { showHowBackupWorks = true } label: {
                    ToolLabel("How backup works", symbol: "book.pages", tint: DS.ColorToken.brand)
                }
                .foregroundStyle(.primary)
                Link(destination: AppLinks.faq) {
                    HStack {
                        ToolLabel("Questions and answers", symbol: "questionmark.circle", tint: .teal)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(.primary)
            }

            Section("Community") {
                communityLink(AppLinks.discord, title: "Discord community") { DiscordGlyph() }
                communityLink(AppLinks.whatsappCommunity, title: "WhatsApp community") { WhatsAppGlyph() }
                communityLink(AppLinks.community, title: "Telegram community") { TelegramGlyph() }
            }

            Section("Contact") {
                NavigationLink { FeedbackView(kind: .bug) } label: {
                    ToolLabel("Send feedback", symbol: "envelope", tint: DS.ColorToken.attention)
                }
            }
        }
        .navigationTitle("Help & support")
    }

    private func communityLink<S: Shape>(_ url: URL, title: String, @ViewBuilder glyph: () -> S) -> some View {
        Link(destination: url) {
            HStack(spacing: 14) {
                glyph()
                    .fill(Color.primary.opacity(0.72), style: FillStyle(eoFill: true))
                    .frame(width: 19, height: 19)
                    .frame(width: 24, height: 24)
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] + 38 }
        }
        .foregroundStyle(.primary)
    }
}

struct AboutView: View {
    var body: some View {
        List {
            Section {
                LabeledContent("Version", value: Bundle.main.displayVersion)
                Text(StorageWords.current.aboutStorage)
            }
            #if DEBUG
            // Developer builds only, kept out of the main Settings list.
            Section("Developer") {
                #if os(iOS)
                NavigationLink("Background lab") { BackgroundLabView() }
                #endif
                NavigationLink("Scroll library") { ScrollLibraryLabView() }
            }
            #endif
            Section {
                #if os(macOS)
                Link(destination: AppLinks.faq) { Label("Questions and answers", systemImage: "questionmark.circle") }
                Link(destination: AppLinks.community) { Label("Lelvo group on Telegram", systemImage: "bubble.left.and.bubble.right") }
                NavigationLink { FeedbackView(kind: .bug) } label: { Label("Report a problem", systemImage: "ladybug") }
                NavigationLink { FeedbackView(kind: .idea) } label: { Label("Suggest a feature", systemImage: "lightbulb") }
                #endif
                Link(destination: AppLinks.privacyPolicy) { Label("Privacy policy", systemImage: "hand.raised") }
                Link(destination: AppLinks.termsOfUse) { Label("Terms of use", systemImage: "doc.plaintext") }
                NavigationLink { LogsView() } label: { Label("Logs", systemImage: "doc.text.magnifyingglass") }
            } header: {
                #if os(macOS)
                Text("Help")
                #else
                Text("Legal and diagnostics")
                #endif
            }
            Section {
                Text("Lelvo is free software: you can redistribute it and modify it under the terms of the GNU General Public License, version 3. It comes with no warranty.")
                Link(destination: AppLinks.repository) { Label("Source code", systemImage: "chevron.left.forwardslash.chevron.right") }
                Link(destination: AppLinks.license) { Label("GNU General Public License v3.0", systemImage: "doc.text") }
                NavigationLink { AcknowledgementsView() } label: { Label("Acknowledgements", systemImage: "heart.text.square") }
            } header: { Text("Free and open source") }
            if AppEnvironment.shared.usesTelegram || OnboardingCopy.current.kinds.contains(.telegram) {
                Section {
                    Text("Lelvo uses the Telegram API. It isn't made, endorsed or supported by Telegram.")
                        .foregroundStyle(.secondary)
                } header: { Text("Telegram") }
            }
            if !AppEnvironment.shared.usesTelegram || OnboardingCopy.current.kinds.contains(.drive) {
                Section {
                    Text("Lelvo uses the Google Drive API with access only to files it creates. It isn't made, endorsed or supported by Google.")
                        .foregroundStyle(.secondary)
                } header: { Text("Google Drive") }
            }
            if OnboardingCopy.current.kinds.contains(.dropbox) {
                Section {
                    Text("Lelvo uses the Dropbox API with access only to its own Apps/Lelvo folder. It isn't made, endorsed or supported by Dropbox.")
                        .foregroundStyle(.secondary)
                } header: { Text("Dropbox") }
            }
            if OnboardingCopy.current.kinds.contains(.onedrive) {
                Section {
                    Text("Lelvo uses the Microsoft Graph API with access only to its own Apps/Lelvo folder. It isn't made, endorsed or supported by Microsoft.")
                        .foregroundStyle(.secondary)
                } header: { Text("OneDrive") }
            }
        }
        .navigationTitle("About")
    }
}

/// Licenses of the third-party code inside the app.
struct AcknowledgementsView: View {
    private static let mitNotice = """
    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated \
    documentation files (the "Software"), to deal in the Software without restriction, including without limitation \
    the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and \
    to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of \
    the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO \
    THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE \
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF \
    CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER \
    DEALINGS IN THE SOFTWARE.
    """

    var body: some View {
        List {
            Section {
                ForEach(Acknowledgement.allCases) { a in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(a.name).font(.headline)
                        Text(a.detail).font(.subheadline).foregroundStyle(.secondary)
                        Link("License text", destination: a.url).font(.subheadline)
                    }
                    .padding(.vertical, 2)
                }
            }
            Section("MIT License (TDLibKit, TDLibFramework, ThumbHash)") {
                Text(Self.mitNotice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .navigationTitle("Acknowledgements")
    }
}

/// Every library in this cloud account: rename any, switch to another, or create a new one.
/// The same choice as during sign-in, without signing out.
struct LibrarySettingsView: View {
    @ObservedObject private var plus = PlusStore.shared
    @State private var channels: [LibraryService.ChannelChoice] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var busy: String?
    @State private var alert: GalleryAlert?
    @State private var renaming: LibraryService.ChannelChoice?
    @State private var renameText = ""
    @State private var switching: LibraryService.ChannelChoice?
    @State private var switchPassphrase = ""
    @State private var switchBusy = false
    @State private var switchError: String?
    @State private var showingSwitchQR = false
    @State private var creating = false
    @State private var createBusy = false
    @State private var createError: String?
    @State private var showPlusPaywall = false
    @State private var newName = ""
    @State private var newPassphrase = ""
    @State private var newConfirm = ""
    @State private var newAcknowledged = false
    @State private var newSaveToCloud = KeychainStore.isCloudBackupAvailable
    @State private var newRecoveryKey: RecoveryKey?
    @State private var newRecoverySavedToCloud = false
    @State private var duplicateCount = 0
    @State private var confirmCleanDuplicates = false
    private var env: AppEnvironment { AppEnvironment.shared }

    private var s3BucketLabel: String? {
        guard case .s3(let bucket, let prefix)? = env.library.location else { return nil }
        return prefix.isEmpty ? bucket : "\(bucket)/\(prefix)"
    }

    private var isS3: Bool { s3BucketLabel != nil }

    private var libraries: [LibraryService.ChannelChoice] {
        channels.filter(\.isLibrary).sorted { a, b in
            (isCurrent(a) ? 0 : 1, a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending ? 0 : 1, a.title)
                < (isCurrent(b) ? 0 : 1, b.title.localizedCaseInsensitiveCompare(a.title) == .orderedAscending ? 0 : 1, b.title)
        }
    }

    /// The open library: a cloud library by its id (its folder may have moved), a channel by its id.
    private func isCurrent(_ c: LibraryService.ChannelChoice) -> Bool {
        if let drive = c.drive {
            if case .drive(_, let id)? = env.library.location { return id == drive.libraryId }
            return false
        }
        if let cloud = c.cloud {
            return env.library.location?.key == cloud.location.key
        }
        return c.id == env.library.chatId
    }

    var body: some View {
        Form {
            Section {
                if let bucketLabel = s3BucketLabel {
                    LibraryCard(title: bucketLabel, encrypted: true, selected: true, badge: "CURRENT", embeddedInForm: true)
                } else {
                    if loading && libraries.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Looking for your libraries…").foregroundStyle(.secondary)
                        }
                    } else if let loadError, libraries.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Couldn't load your libraries", systemImage: "wifi.exclamationmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DS.ColorToken.attention)
                            Text(loadError)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Try again") { Task { await load() } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        .padding(.vertical, 4)
                    }
                    ForEach(libraries) { c in
                        let current = isCurrent(c)
                        LibraryCard(title: c.title, encrypted: c.encrypted, selected: current, badge: current ? "CURRENT" : nil,
                                    shortId: libraries.count > 1 ? c.shortId : nil,
                                    createdAt: c.createdAt,
                                    modifiedAt: c.modifiedAt,
                                    hasSavedKey: c.hasCloudRecoveryKey,
                                    embeddedInForm: true,
                                    onRename: { renameText = c.title; renaming = c })
                            .onTapGesture {
                                guard !current else { return }
                                Haptics.selection()
                                switchPassphrase = ""
                                switchError = nil
                                switching = c
                            }
                            .contextMenu {
                                Button { renameText = c.title; renaming = c } label: { Label("Rename", systemImage: "pencil") }
                                if !current {
                                    Button {
                                        switchPassphrase = ""
                                        switchError = nil
                                        switching = c
                                    } label: { Label("Switch to this library", systemImage: "arrow.left.arrow.right") }
                                }
                            }
                    }
                    if loading && !libraries.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Checking for other libraries…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Your photos live in one library at a time. Tap another to switch; nothing is deleted from either.")
            }

            Section("Manage") {
                Button { rescan() } label: {
                    ToolLabel("Re-scan from \(StorageWords.current.name)", symbol: "arrow.triangle.2.circlepath", tint: DS.ColorToken.brand)
                }
                .foregroundStyle(.primary)
                if env.usesTelegram && duplicateCount > 0 {
                    Button { confirmCleanDuplicates = true } label: {
                        ToolLabel("Remove \(duplicateCount) duplicate \(duplicateCount == 1 ? "upload" : "uploads")",
                                  symbol: "sparkles", tint: DS.ColorToken.attention)
                    }
                    .foregroundStyle(.primary)
                }
                if env.library.isEncrypted {
                    NavigationLink { EncryptionSettingsView() } label: {
                        ToolLabel(env.library.needsHeaderUpgrade ? "Add recovery key" : "Passphrase & recovery",
                                  symbol: "key.horizontal", tint: DS.ColorToken.brand)
                    }
                }
            }

            if !isS3 {
                let existingCount = max(libraries.count, env.library.location != nil ? 1 : 0)
                let needsPlusToCreate = PlusStore.offered && PlusReleaseFlags.multipleLibraries && !MultiCopyPlan.canCreateAdditionalLibrary(existingLibraryCount: existingCount, isPlus: plus.isPlus)
                Section {
                    Button {
                        if needsPlusToCreate {
                            showPlusPaywall = true
                        } else {
                            newName = LibraryNames.unused(LibraryService.titleDefault, taken: channels.map(\.title))
                            newPassphrase = ""
                            newConfirm = ""
                            newAcknowledged = false
                            createError = nil
                            creating = true
                        }
                    } label: {
                        HStack {
                            ToolLabel("New library", symbol: "plus", tint: DS.ColorToken.brand)
                            Spacer()
                            if needsPlusToCreate { PlusBadge() }
                        }
                    }
                    .foregroundStyle(.primary)
                } footer: {
                    if needsPlusToCreate {
                        Text("Your existing \(libraries.count > 1 ? "libraries stay" : "library stays") accessible anytime. Lelvo Plus lets you create additional libraries.")
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Libraries")
        .refreshable { await load() }
        .disabled(busy != nil)
        .overlay {
            if let busy {
                ProgressView(busy).padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task { await load() }
        .sheet(item: Binding(get: { newRecoveryKey.map { IdentifiedKey(key: $0) } }, set: { newRecoveryKey = $0?.key })) { k in
            NavigationStack {
                RecoveryKeyView(key: k.key, initiallySavedToCloud: newRecoverySavedToCloud, doneTitle: "Continue") {
                    newRecoveryKey = nil
                    newRecoverySavedToCloud = false
                }
                .navigationTitle("Recovery key").inlineNavigationTitle()
            }
            .interactiveDismissDisabled()
            .macSheetSize(width: 480, height: 560)
        }
        .alert(item: $alert) { a in Alert(title: Text(a.title), message: Text(a.message)) }
        .alert("Rename library", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") { if let c = renaming { rename(c, to: renameText) }; renaming = nil }
        } message: { Text("Only the name changes. Your photos stay where they are.") }
        .confirmationDialog("Remove duplicate uploads?", isPresented: $confirmCleanDuplicates, titleVisibility: .visible) {
            Button("Remove \(duplicateCount) \(duplicateCount == 1 ? "duplicate" : "duplicates")", role: .destructive) {
                cleanDuplicates()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes extra copies of files that are already backed up in your Telegram library. Your photos and videos stay safe.")
        }
        .sheet(item: $switching, onDismiss: {
            switchPassphrase = ""
            switchError = nil
        }) { c in switchSheet(c) }
        .sheet(isPresented: $creating, onDismiss: {
            newPassphrase = ""
            newConfirm = ""
            newAcknowledged = false
            createError = nil
        }) { createSheet }
        .sheet(isPresented: $showPlusPaywall) { PlusPaywallView(context: .multipleLibraries) }
    }

    private func switchSheet(_ c: LibraryService.ChannelChoice) -> some View {
        let useCloudButton = c.encrypted && c.hasCloudRecoveryKey && switchPassphrase.isEmpty
        return NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                LibraryCard(title: c.title, encrypted: c.encrypted, selected: true,
                            shortId: libraries.count > 1 ? c.shortId : nil,
                            createdAt: c.createdAt,
                            modifiedAt: c.modifiedAt,
                            hasSavedKey: c.hasCloudRecoveryKey)
                Text("Lelvo loads this library from \(StorageWords.current.name) and links your \(Device.name) photos to it. Backups then go here.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if c.encrypted {
                    OnboardingField(placeholder: c.hasCloudRecoveryKey ? "Or enter passphrase" : "Passphrase or recovery key", text: $switchPassphrase, secure: true, content: .password, autofocus: !c.hasCloudRecoveryKey)
                        .disabled(switchBusy)
                        .onChange(of: switchPassphrase) { _, _ in switchError = nil }
                    Button {
                        showingSwitchQR = true
                    } label: {
                        Label("Scan recovery QR", systemImage: "qrcode.viewfinder")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(switchBusy)
                }
                if let switchError {
                    Text(switchError)
                        .font(.footnote)
                        .foregroundStyle(DS.ColorToken.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                PrimaryCapsuleButton(
                    title: useCloudButton ? "Switch with \(BiometricGate.biometryTitle)" : "Switch to “\(c.title)”",
                    enabled: !switchBusy && (!c.encrypted || useCloudButton || !switchPassphrase.isEmpty),
                    busy: switchBusy,
                    busyTitle: "Switching…"
                ) {
                    if useCloudButton {
                        switchWithCloudKeychain(c)
                    } else {
                        switchTo(c, passphrase: c.encrypted ? switchPassphrase : nil)
                    }
                }
            }
            .padding(20)
            .navigationTitle("Switch library")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { switching = nil }
                        .disabled(switchBusy)
                }
            }
            .sheet(isPresented: $showingSwitchQR) {
                ScanRecoveryQRSheet(expectedShortId: c.shortId) { payload in
                    switchTo(c, passphrase: payload.unlockSecret, scannedKey: payload.recoveryKey)
                }
            }
        }
        .interactiveDismissDisabled(switchBusy)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .macSheetSize(width: 460, height: 400)
        #endif
    }

    private var createSheet: some View {
        let problem = PassphraseSetup.problem(passphrase: newPassphrase, confirm: newConfirm, acknowledged: newAcknowledged)
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("A new, empty, end-to-end encrypted library in \(StorageWords.current.name). Your current library stays as it is.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    // No keyboard until a field is tapped: it would cover the warning about the passphrase before it's read.
                    OnboardingField(placeholder: "Library name", text: $newName)
                        .disabled(createBusy)
                    PassphraseSetup(account: "\(newName) (\(StorageWords.current.name))", passphrase: $newPassphrase, confirm: $newConfirm, acknowledged: $newAcknowledged, saveToCloud: $newSaveToCloud)
                        .disabled(createBusy)
                    if let createError {
                        Text(createError)
                            .font(.footnote)
                            .foregroundStyle(DS.ColorToken.destructive)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                PrimaryCapsuleButton(
                    title: "Create and switch",
                    enabled: !createBusy && problem == nil && !newName.trimmingCharacters(in: .whitespaces).isEmpty,
                    busy: createBusy,
                    busyTitle: "Creating library…"
                ) { create() }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background {
                        Color.screenBackground
                            .overlay(alignment: .top) {
                                LinearGradient(colors: [.clear, .screenBackground], startPoint: .top, endPoint: .bottom)
                                    .frame(height: 24).offset(y: -24)
                            }
                            .ignoresSafeArea(edges: .bottom)
                    }
            }
            .navigationTitle("New library")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { creating = false }
                        .disabled(createBusy)
                }
            }
        }
        .interactiveDismissDisabled(createBusy)
        .macSheetSize(width: 480, height: 560)
    }

    private func load() async {
        guard !isS3 else {
            channels = []
            loadError = nil
            loading = false
            return
        }
        // Show cached libraries (or at least the open library) immediately while refreshing from the cloud.
        if channels.isEmpty {
            channels = env.library.cachedChoices(usesTelegram: env.usesTelegram)
        }
        loading = true
        loadError = nil
        duplicateCount = env.usesTelegram ? env.library.duplicateMessageIds.count : 0
        do {
            switch env.library.location?.kind {
            case .telegram, nil:
                channels = try await env.library.candidateChannels()
            case .drive:
                channels = try await env.library.driveChoices()
            case .dropbox:
                channels = try await env.library.cloudChoices(for: .dropbox)
            case .onedrive:
                channels = try await env.library.cloudChoices(for: .onedrive)
            case .s3:
                channels = try await env.library.cloudChoices(for: .s3)
            case .webdav:
                channels = try await env.library.cloudChoices(for: .webdav)
            case .lelvoCloud:
                channels = []
            }
        } catch {
            if !(error is CancellationError) {
                loadError = (error as? LocalizedError)?.errorDescription ?? "Check your connection and try again."
            }
        }
        loading = false
    }

    private func cleanDuplicates() {
        Task {
            busy = "Removing duplicate uploads…"
            defer { busy = nil }
            do {
                try await env.waitForStorage(timeout: 20)
                let count = env.library.duplicateMessageIds.count
                try await env.library.removeDuplicateMessages()
                duplicateCount = env.library.duplicateMessageIds.count
                Haptics.success()
                ToastCenter.shared.show(.success, "Removed \(count) duplicate \(count == 1 ? "upload" : "uploads")")
            } catch {
                Haptics.error()
                alert = GalleryAlert(title: "Couldn't remove duplicates", message: error.localizedDescription)
            }
        }
    }

    private func rescan() {
        Task {
            busy = "Connecting to \(StorageWords.current.name)…"
            defer { busy = nil }
            do {
                try await env.waitForStorage(timeout: 20)
                busy = "Re-scanning…"
                let s = try await env.library.scan(full: true) { read in
                    Task { @MainActor in
                        if busy != nil { busy = "Re-scanning… (\(read.formatted()) files read)" }
                    }
                }
                busy = "Updating library…"
                _ = await Task.detached {
                    AppEnvironment.shared.engine.relinkRestoredItems()
                    return await TrashSync.shared.afterCatchUp()
                }.value
                duplicateCount = env.usesTelegram ? env.library.duplicateMessageIds.count : 0
                let foundText = "\(s.items) \(s.items == 1 ? "item" : "items") found"
                let dupText = s.orphans.isEmpty ? "" : ", \(s.orphans.count) duplicate \(s.orphans.count == 1 ? "upload" : "uploads")"
                alert = GalleryAlert(title: "Library re-scanned",
                                     message: "\(foundText)\(s.incomplete > 0 ? ", \(s.incomplete) incomplete (tap Retry on the Backup tab)" : "")\(dupText).")
            } catch { alert = GalleryAlert(title: "Couldn't re-scan", message: error.localizedDescription) }
        }
    }

    private func rename(_ c: LibraryService.ChannelChoice, to title: String) {
        Task {
            busy = "Renaming…"
            defer { busy = nil }
            do {
                if let drive = c.drive {
                    try await env.library.rename(drive: drive, to: title)
                } else if let cloud = c.cloud {
                    if cloud.kind == .dropbox, let p = env.dropboxProvider(folderId: cloud.folderId) {
                        try await p.rename(to: LibraryNames.plain(title))
                    } else if cloud.kind == .onedrive, let p = env.onedriveProvider(folderId: cloud.folderId) {
                        try await p.rename(to: LibraryNames.plain(title))
                    }
                } else {
                    try await env.library.rename(chatId: c.id, to: title)
                }
                Haptics.success()
                await load()
            } catch { alert = GalleryAlert(title: "Couldn't rename", message: error.localizedDescription) }
        }
    }

    private func switchTo(_ c: LibraryService.ChannelChoice, passphrase: String?, scannedKey: RecoveryKey? = nil) {
        guard !switchBusy else { return }
        switchBusy = true
        switchError = nil
        Task {
            defer { switchBusy = false }
            do {
                if let drive = c.drive {
                    try await env.switchLibrary(toDrive: drive, passphrase: passphrase)
                } else if let cloud = c.cloud {
                    try await env.switchLibrary(toCloud: cloud, passphrase: passphrase)
                } else {
                    try await env.switchLibrary(to: c.id, passphrase: passphrase)
                }
                if let scannedKey, KeychainStore.isCloudBackupAvailable, !env.library.hasCloudRecoveryKey {
                    _ = env.library.saveCloudRecoveryKey(scannedKey)
                }
                Haptics.success()
                switching = nil
                await load()
            } catch {
                // Keep the sheet open with an inline error so a passphrase typo can be fixed without reopening.
                Haptics.error()
                switchError = (error as? LocalizedError)?.errorDescription ?? "Couldn't open that library. Try again."
            }
        }
    }

    private func switchWithCloudKeychain(_ c: LibraryService.ChannelChoice) {
        guard !switchBusy else { return }
        switchError = nil
        Task {
            guard BiometricGate.canEvaluate else {
                switchError = "Set a device passcode or biometric lock in Settings before using your iCloud Keychain recovery key."
                return
            }
            do {
                try await BiometricGate.unlock(reason: "Unlock “\(c.title)” with iCloud Keychain")
            } catch BiometricGate.Failure.cancelled {
                return
            } catch {
                switchError = error.localizedDescription
                return
            }
            guard let key = env.library.cloudRecoveryKey(for: c.location.key) else {
                switchError = "Couldn't read the recovery key from iCloud Keychain. Enter your passphrase instead."
                return
            }
            switchTo(c, passphrase: key.text)
        }
    }

    private func create() {
        guard !createBusy else { return }
        let title = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        let passphrase = newPassphrase
        let saveToCloud = newSaveToCloud
        createBusy = true
        createError = nil
        Task {
            defer { createBusy = false }
            do {
                let key = try await env.createLibraryAndSwitch(title: title, passphrase: passphrase)
                newRecoverySavedToCloud = key.map { saveToCloud && env.library.saveCloudRecoveryKey($0) } ?? false
                Haptics.success()
                creating = false
                newRecoveryKey = key
                await load()
            } catch {
                Haptics.error()
                createError = (error as? LocalizedError)?.errorDescription ?? "Couldn't create the library. Try again."
            }
        }
    }
}

/// "Download a copy of your library": every backed-up item into a folder the user picks in Files
/// (iPhone, iCloud Drive, or an external drive), as Year/Month/filename. Encrypted items are decrypted.
/// Resumable: files already there with the right size are skipped.
struct ExportLibraryView: View {
    /// Only these items (Save all to Photos hands over the ones Photos wouldn't take); nil for the whole library.
    private let onlyIds: Set<String>?
    init(onlyIds: Set<String>? = nil) { self.onlyIds = onlyIds }
    @State private var picking = false
    @State private var running: Task<Void, Never>?
    @State private var done = 0
    @State private var skipped = 0
    @State private var failed: [String] = []
    @State private var total = 0
    @State private var current = ""
    @State private var currentProgress = 0.0
    @State private var waitMessage: String?
    @State private var stopReason: String?
    @State private var stopped = false
    @State private var finished = false
    private var env: AppEnvironment { AppEnvironment.shared }

    var body: some View {
        Form {
            Section {
                Label("Originals with their real names, plus edited versions, RAW files and Live Photo videos.", systemImage: "doc.on.doc")
                Label("Encrypted items are decrypted, so the copy opens anywhere.", systemImage: "lock.open")
                Label("Pick a folder on this \(Device.name), iCloud Drive, or a USB drive or SSD.", systemImage: "externaldrive")
                Label("Interrupted? Run it again: finished files are skipped.", systemImage: "arrow.clockwise")
            } footer: {
                Text("Make sure the destination has enough free space for your whole library.")
            }
            .font(.subheadline)

            Section {
                if running != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: min(Double(done + skipped + failed.count) + currentProgress, Double(max(total, 1))),
                                     total: Double(max(total, 1)))
                        Text("\(done + skipped + failed.count) of \(total)").font(.subheadline.monospacedDigit())
                        if let waitMessage {
                            Text(waitMessage).font(.caption).foregroundStyle(.orange)
                        } else if !current.isEmpty {
                            let pct = Int((currentProgress * 100).rounded())
                            Text(pct > 0 && pct < 100 ? "\(current) · \(pct)%" : current)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Button("Stop", role: .destructive) { running?.cancel() }
                } else {
                    Button { picking = true } label: { Label("Choose a folder and download", systemImage: "square.and.arrow.down.on.square") }
                }
                if finished {
                    if let stopReason {
                        Label("Paused: \(stopReason) (\(done) downloaded, \(skipped) already there)",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else if stopped {
                        Label("Stopped: \(done) downloaded, \(skipped) already there\(failed.isEmpty ? "" : ", \(failed.count) failed")",
                              systemImage: "pause.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        Label("\(done) downloaded, \(skipped) already there\(failed.isEmpty ? "" : ", \(failed.count) failed")",
                              systemImage: failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(failed.isEmpty ? .green : .orange)
                    }
                    ForEach(failed.prefix(20), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    if failed.count > 20 {
                        Text("…and \((failed.count - 20).formatted()) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(onlyIds == nil ? "Download a copy" : "Save to Files")
        .interactiveDismissDisabled(running != nil)
        #if os(iOS)
        .sheet(isPresented: $picking) {
            FolderPicker { url in start(url) }.ignoresSafeArea()
        }
        #else
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { start(url) }
        }
        #endif
        .onDisappear { running?.cancel() }
    }

    private func start(_ folder: URL) {
        finished = false
        stopped = false
        stopReason = nil
        waitMessage = nil
        currentProgress = 0
        done = 0; skipped = 0; failed = []
        running = Task {
            if !env.library.isUnlocked {
                stopReason = LibraryError.locked.localizedDescription
                finished = true
                running = nil
                return
            }
            // Reading every backed-up item is slow on a big library: off the main actor, so the screen stays responsive.
            // Locked Folder items (both synced and pending local locks) stay out of plaintext exports so biometric lock isn't bypassed.
            let only = onlyIds
            let pendingLocked = LockedFolderStore.shared.pendingLocalIds
            let items = await Task.detached(priority: .userInitiated) {
                ((try? AppEnvironment.shared.store.items(status: .backedUp)) ?? [])
                    .filter { item in
                        guard item.isViewableFromCloud, item.locked != true else { return false }
                        if let localId = item.localIdentifier, pendingLocked.contains(localId) { return false }
                        return only?.contains(item.id) ?? true
                    }
            }.value
            total = items.count
            #if os(iOS)
            IdleTimerHold.set("libraryExport", true)
            defer { IdleTimerHold.set("libraryExport", false) }
            #else
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Downloading a copy of the library")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            #endif
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            let calendar = Calendar(identifier: .gregorian)
            for item in items {
                if Task.isCancelled { stopped = true; break }
                let date = item.creationDate ?? Date(timeIntervalSince1970: 0)
                let c = calendar.dateComponents([.year, .month], from: date)
                let dir = folder.appendingPathComponent(String(format: "%04d/%02d", c.year ?? 1970, c.month ?? 1), isDirectory: true)
                current = item.filename
                currentProgress = 0
                waitMessage = nil
                var floodWaits = 0
                itemLoop: while true {
                    if Task.isCancelled { stopped = true; break itemLoop }
                    do {
                        var roles: [(String, String, Int64)] = [("o", item.filename, item.fileSize)]
                        if item.kind == .livePhoto, !item.parts("pv").isEmpty {
                            let pvSize = item.pairedVideoSize ?? item.parts("pv").reduce(0) { $0 + $1.size }
                            roles.append(("pv", item.pairedVideoFilename ?? "\((item.filename as NSString).deletingPathExtension).MOV", pvSize))
                        }
                        if item.kind != .video, !item.parts("ra").isEmpty {
                            let raSize = item.parts("ra").reduce(0) { $0 + $1.size }
                            roles.append(("ra", item.roleNames?["ra"] ?? "\((item.filename as NSString).deletingPathExtension).DNG", raSize))
                        }
                        if item.hasEdit == true, !item.parts("e").isEmpty {
                            let base = (item.filename as NSString).deletingPathExtension
                            let ext = ((item.editedFilename ?? item.filename) as NSString).pathExtension
                            let editedName = ext.isEmpty ? "\(base) (edited)" : "\(base) (edited).\(ext)"
                            let eSize = item.editedSize ?? item.parts("e").reduce(0) { $0 + $1.size }
                            roles.append(("e", editedName, eSize))
                            if item.kind == .livePhoto, !item.parts("epv").isEmpty {
                                let epvSize = item.parts("epv").reduce(0) { $0 + $1.size }
                                roles.append(("epv", "\(base) (edited).MOV", epvSize))
                            }
                        }
                        // Run directory creation, temp staging (on the destination volume so external drives don't fill
                        // internal flash) and atomic rename off the main actor.
                        let exportWork = Task.detached(priority: .userInitiated) {
                            let fm = FileManager.default
                            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                            var wrote = false
                            for (role, name, size) in roles {
                                try Task.checkCancellation()
                                let dest = Self.uniqueURL(dir.appendingPathComponent(name.sanitizedFilename), itemId: item.id, expectedSize: size)
                                if let existing = try? fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber, size > 0, existing.int64Value == size { continue }
                                let tmp = dir.appendingPathComponent(".lelvo-partial-\(UUID().uuidString)")
                                defer { try? fm.removeItem(at: tmp) }
                                try await AppEnvironment.shared.reader.download(item, role: role, to: tmp, evict: true, priority: 32) { frac in
                                    if role == "o" { Task { @MainActor in currentProgress = frac } }
                                }
                                if fm.fileExists(atPath: dest.path) {
                                    _ = try fm.replaceItemAt(dest, withItemAt: tmp)
                                } else {
                                    try fm.moveItem(at: tmp, to: dest)
                                }
                                if let realDate = item.creationDate {
                                    try? fm.setAttributes([.creationDate: realDate, .modificationDate: realDate], ofItemAtPath: dest.path)
                                }
                                wrote = true
                            }
                            return wrote
                        }
                        let wroteAny: Bool = try await withTaskCancellationHandler {
                            try await exportWork.value
                        } onCancel: {
                            exportWork.cancel()
                        }
                        if wroteAny { done += 1 } else { skipped += 1 }
                        break itemLoop
                    } catch is CancellationError {
                        stopped = true
                        break itemLoop
                    } catch {
                        if Task.isCancelled { stopped = true; break itemLoop }
                        if case .floodWait(let seconds)? = error.backupKind, floodWaits < 3 {
                            floodWaits += 1
                            let wait = max(1, seconds)
                            env.engine.holdForFlood(wait)
                            waitMessage = "Waiting \(wait) s for \(StorageWords.current.name)…"
                            do {
                                try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                            } catch {
                                stopped = true
                                break itemLoop
                            }
                            waitMessage = nil
                            continue itemLoop
                        }
                        let ns = error as NSError
                        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError
                            || ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) {
                            stopReason = "Not enough free space in the destination folder."
                            break itemLoop
                        }
                        if let urlErr = error as? URLError,
                           [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(urlErr.code) {
                            stopReason = "Lost connection to \(StorageWords.current.name)."
                            break itemLoop
                        }
                        if let se = error as? StorageError, case .networkUnavailable = se {
                            stopReason = "Lost connection to \(StorageWords.current.name)."
                            break itemLoop
                        }
                        failed.append("\(item.filename): \(error.localizedDescription)")
                        break itemLoop
                    }
                }
                if stopped || stopReason != nil { break }
            }
            appLog("Export finished: \(done) downloaded, \(skipped) skipped, \(failed.count) failed\(stopped ? ", stopped" : "")")
            waitMessage = nil
            currentProgress = 0
            finished = true
            running = nil
        }
    }

    /// Same name, different item (e.g. two IMG_0001.HEIC from different years in one month folder): add a suffix.
    private nonisolated static func uniqueURL(_ url: URL, itemId: String, expectedSize: Int64) -> URL {
        let fm = FileManager.default
        guard let existing = try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber,
              existing.int64Value != expectedSize else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(base)-\(itemId.prefix(6))")
            .appendingPathExtension(url.pathExtension)
    }
}

#if os(iOS)
/// Files folder picker (any location the user can write to, including external drives).
private struct FolderPicker: UIViewControllerRepresentable {
    let picked: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(picked: picked) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let picked: (URL) -> Void
        init(picked: @escaping (URL) -> Void) { self.picked = picked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { picked(url) }
        }
    }
}
#endif

/// What gets backed up, and when (moved off the main Settings page).
struct BackupOptionsView: View {
    @AppStorage(Prefs.Key.wifiOnly) private var wifiOnly = true
    @AppStorage(Prefs.Key.photosOnMobile) private var photosOnMobile = true
    @AppStorage(Prefs.Key.chargingOnly) private var chargingOnly = false
    @AppStorage(Prefs.Key.mediaFilter) private var mediaFilter = Prefs.MediaFilter.all.rawValue
    @AppStorage(Prefs.Key.includeScreenshots) private var includeScreenshots = true
    @AppStorage(Prefs.Key.skipScreenRecordings) private var skipScreenRecordings = false
    @AppStorage(Prefs.Key.skipMessagingFolders) private var skipMessagingFolders = false
    @AppStorage(Prefs.Key.quietHoursEnabled) private var quietHoursEnabled = false
    @AppStorage(Prefs.Key.quietHoursStartHour) private var quietHoursStartHour = 23
    @AppStorage(Prefs.Key.quietHoursEndHour) private var quietHoursEndHour = 7
    @AppStorage(Prefs.Key.notifyBackups) private var notifyBackups = false
    @AppStorage(Prefs.Key.autoBackup) private var autoBackup = false
    @ObservedObject private var plus = PlusStore.shared
    @State private var showPlusPaywall = false
    @State private var notificationsDenied = false

    // The few choices most people make sit on top; the rest is one tap away under More options, like Photos settings.
    var body: some View {
        Form {
            #if os(iOS)
            // Only with automatic backup on: "Working" next to a switch that's off read as a contradiction.
            if autoBackup {
                Section {
                    MinuteBackupRow()
                } footer: {
                    Text(AppEnvironment.shared.usesTelegram
                         ? "Keep Background App Refresh on and don't swipe Lelvo closed. Telegram finishes larger batches while Lelvo is open or charging overnight on Wi-Fi."
                         : "Keep Background App Refresh on and don't swipe Lelvo closed. Encrypted uploads continue automatically in the background.")
                }
            }
            #endif
            Section {
                Toggle("Wi-Fi only", isOn: $wifiOnly)
                if wifiOnly { Toggle("Photos on mobile data", isOn: $photosOnMobile) }
                Toggle("Only while charging", isOn: $chargingOnly)
            } header: { Text("When to upload") } footer: {
                Text(wifiOnly && photosOnMobile
                     ? "Photos also go up on mobile data, a few MB each. Videos wait for Wi-Fi. Nothing uploads in Low Data Mode."
                     : wifiOnly ? "Photos and videos wait for Wi-Fi. Nothing uploads in Low Data Mode." : "Photos and videos go up on Wi-Fi and mobile data.")
            }

            Section {
                Picker("Back up", selection: $mediaFilter) {
                    ForEach(Prefs.MediaFilter.allCases) { Text($0.title).tag($0.rawValue) }
                }
                NavigationLink("Albums") { AlbumPickerView() }
                Toggle("Screenshots", isOn: $includeScreenshots)
            } header: { Text("What to back up") } footer: {
                Text("Applies to both automatic backup and Back up now. Choose Photos only to skip videos.")
            }

            if PlusStore.offered && PlusReleaseFlags.selectiveBackup {
                Section {
                    Toggle("Skip screen recordings", isOn: Binding(
                        get: { skipScreenRecordings },
                        set: { on in
                            Haptics.selection()
                            if on && !plus.isPlus { showPlusPaywall = true } else { skipScreenRecordings = on }
                        }
                    ))
                    Toggle("Skip messaging folders", isOn: Binding(
                        get: { skipMessagingFolders },
                        set: { on in
                            Haptics.selection()
                            if on && !plus.isPlus { showPlusPaywall = true } else { skipMessagingFolders = on }
                        }
                    ))
                    Toggle("Quiet hours", isOn: Binding(
                        get: { quietHoursEnabled },
                        set: { on in
                            Haptics.selection()
                            if on && !plus.isPlus { showPlusPaywall = true } else { quietHoursEnabled = on }
                        }
                    ))
                    if quietHoursEnabled {
                        Picker("Pause from", selection: $quietHoursStartHour) {
                            ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                        }
                        Picker("Resume at", selection: $quietHoursEndHour) {
                            ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                        }
                        if quietHoursStartHour == quietHoursEndHour {
                            Text("Choose different pause and resume hours for quiet hours to take effect.")
                                .font(.caption)
                                .foregroundStyle(DS.ColorToken.attention)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("Selective rules & quiet hours")
                        if !plus.isPlus { PlusBadge() }
                    }
                } footer: {
                    Text("Skip WhatsApp, Telegram, Instagram, or screen recordings automatically, or pause automatic uploads during quiet hours. Manual backups always run.")
                }
            }

            #if os(iOS)
            Section {
                Toggle("Notifications", isOn: Binding(get: { notifyBackups }, set: { on in
                    if on {
                        Task {
                            let granted = await BackupNotifications.enable()
                            notifyBackups = granted
                            notificationsDenied = !granted
                        }
                    } else {
                        BackupNotifications.disable()
                        notifyBackups = false
                        notificationsDenied = false
                    }
                }))
                if notificationsDenied {
                    Button("Allow notifications in Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            } footer: {
                Text("A short note after a backup overnight, and a reminder if photos wait for days. Counts only, never photo names.")
            }
            #endif

            Section {
                NavigationLink("More options") { MoreBackupOptionsView() }
            } footer: {
                Text("Hidden photos, a start date and video playback.")
            }
        }
        .sheet(isPresented: $showPlusPaywall) {
            PlusPaywallView(context: .selectiveBackup)
        }
        .navigationTitle("Backup options")
    }
}

/// Choices few people change, kept off the main Backup options screen.
struct MoreBackupOptionsView: View {
    @AppStorage(Prefs.Key.includeHidden) private var includeHidden = false
    @AppStorage(Prefs.Key.dateFromEnabled) private var dateFromEnabled = false
    @AppStorage(Prefs.Key.dateFrom) private var dateFrom: Double = Date().addingTimeInterval(-365 * 86400).timeIntervalSince1970
    @State private var streamingCopies = Prefs.streamingCopies
    @AppStorage(Prefs.Key.videoQuality) private var videoQuality = VideoQualityPreference.automatic.rawValue
    @AppStorage(Prefs.Key.loopVideos) private var loopVideos = false

    var body: some View {
        Form {
            Section {
                Toggle("Hidden photos", isOn: $includeHidden)
                Toggle("Only photos taken after a date", isOn: $dateFromEnabled)
                    .onChange(of: dateFromEnabled) { _, enabled in
                        // @AppStorage doesn't write its default until changed; persist the shown date so Prefs.dateFrom sees it.
                        if enabled, UserDefaults.standard.double(forKey: Prefs.Key.dateFrom) <= 0 {
                            UserDefaults.standard.set(dateFrom, forKey: Prefs.Key.dateFrom)
                        }
                    }
                if dateFromEnabled {
                    DatePicker("From", selection: Binding(get: { Date(timeIntervalSince1970: dateFrom) },
                                                          set: { dateFrom = $0.timeIntervalSince1970 }),
                               displayedComponents: .date)
                }
            } header: { Text("What to back up") } footer: {
                Text("Hidden photos are never shown in Lelvo. If you save them back to Photos, they stay hidden.")
            }

            Section {
                Toggle("Make fast versions of videos", isOn: $streamingCopies)
                    .onChange(of: streamingCopies) { _, enabled in
                        Prefs.setStreamingCopies(enabled, for: StorageWords.current.kind)
                    }
                Picker("Play cloud videos", selection: $videoQuality) {
                    Text("Automatic").tag(VideoQualityPreference.automatic.rawValue)
                    Text("Original Quality").tag(VideoQualityPreference.original.rawValue)
                }
                Toggle("Loop videos", isOn: $loopVideos)
            } header: { Text("Videos") } footer: {
                Text("A fast version is a small copy made while a video is backed up, so it plays at once from \(StorageWords.current.yourLibrary). The original is always kept. Automatic plays the fast version when the connection is slow.")
            }
        }
        .navigationTitle("More options")
        .onAppear { streamingCopies = Prefs.streamingCopies }
    }
}

/// Cache sizes, cloud library breakdown, fast video copy controls, and clearing (shared by iOS and macOS).
struct StorageSettingsView: View {
    @AppStorage(Prefs.Key.cacheCapMB) private var cacheCapMB = 1000
    @AppStorage(Prefs.Key.thumbnailCacheMB) private var thumbnailCacheMB = 300
    @State private var streamingCopies = Prefs.streamingCopies
    @State private var secondaryStreamingCopies = true
    @State private var usage: CloudMediaService.CacheUsage?
    @ObservedObject private var models = SemanticModelManager.shared
    @ObservedObject private var plus = PlusStore.shared
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @State private var showSemanticPaywall = false
    @State private var aiModelBytes: Int64 = 0
    @State private var breakdown: CloudStorageBreakdown?
    @State private var clearing = false
    @State private var showFastCopyInfo = false
    @State private var confirmRemoveFastCopies = false
    @State private var confirmRemoveSecondaryFastCopies = false
    @State private var cleanupTask: Task<Void, Never>?
    @State private var cleanupProgress: BackupEngine.FastVideoCleanupProgress?
    @State private var cleanupResult: BackupEngine.FastVideoCleanupResult?
    @State private var secondaryCleanupTask: Task<Void, Never>?
    @State private var secondaryCleanupProgress: BackupEngine.FastVideoCleanupProgress?
    @State private var secondaryCleanupResult: BackupEngine.FastVideoCleanupResult?
    private var env: AppEnvironment { AppEnvironment.shared }

    private struct BreakdownRow: Identifiable {
        let id: String
        let title: String
        let detail: String
        let bytes: Int64
        let color: Color
    }

    private func sortedBreakdownRows(_ mb: CloudStorageBreakdown) -> [BreakdownRow] {
        var rows: [BreakdownRow] = []
        if mb.videoCount > 0 {
            rows.append(BreakdownRow(id: "videos", title: "Videos",
                                     detail: "\(mb.videoCount.formatted()) · \(Format.bytes(mb.videoBytes))",
                                     bytes: mb.videoBytes, color: DS.ColorToken.brand))
        }
        if mb.photoCount > 0 {
            rows.append(BreakdownRow(id: "photos", title: "Photos",
                                     detail: "\(mb.photoCount.formatted()) · \(Format.bytes(mb.photoBytes))",
                                     bytes: mb.photoBytes, color: .teal))
        }
        if mb.liveCount > 0 {
            rows.append(BreakdownRow(id: "live", title: "Live Photos",
                                     detail: "\(mb.liveCount.formatted()) · \(Format.bytes(mb.liveBytes))",
                                     bytes: mb.liveBytes, color: DS.ColorToken.attention))
        }
        if mb.fastVideoCount > 0 {
            rows.append(BreakdownRow(id: "fast", title: "Fast video copies",
                                     detail: "\(mb.fastVideoCount.formatted()) · \(Format.bytes(mb.fastVideoBytes))",
                                     bytes: mb.fastVideoBytes, color: .purple))
        }
        if mb.previewBytes > 0 {
            rows.append(BreakdownRow(id: "previews", title: "Thumbnails & previews",
                                     detail: Format.bytes(mb.previewBytes),
                                     bytes: mb.previewBytes, color: Color.secondary.opacity(0.5)))
        }
        return rows.sorted { $0.bytes > $1.bytes }
    }

    var body: some View {
        Form {
            if let mb = breakdown, (mb.photoCount + mb.videoCount + mb.liveCount) > 0 {
                let rows = sortedBreakdownRows(mb)
                let segments = rows.filter { $0.bytes > 0 }
                Section {
                    GeometryReader { geo in
                        let usable = max(geo.size.width - CGFloat(max(segments.count - 1, 0)) * 2, 1)
                        HStack(spacing: 2) {
                            ForEach(segments) { row in
                                Rectangle()
                                    .fill(row.color)
                                    .frame(width: max(4, usable * CGFloat(row.bytes) / CGFloat(mb.total)))
                            }
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 12)
                    .padding(.vertical, 4)

                    ForEach(rows) { row in
                        LabeledContent {
                            Text(row.detail).monospacedDigit().foregroundStyle(.secondary)
                        } label: {
                            HStack(spacing: 8) {
                                Circle().fill(row.color).frame(width: 9, height: 9)
                                Text(row.title)
                            }
                        }
                    }
                } header: { Text("Backed-up library breakdown") } footer: {
                    Text("Verified files in \(StorageWords.current.yourLibrary), sorted by space used. Original photos and videos are never compressed.")
                }

                Section {
                    Toggle(isOn: $streamingCopies) {
                        HStack(spacing: 6) {
                            Text("Fast video copies")
                            Button {
                                showFastCopyInfo = true
                            } label: {
                                Image(systemName: "info.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("About fast video copies")
                        }
                    }
                    .onChange(of: streamingCopies) { _, enabled in
                        Prefs.setStreamingCopies(enabled, for: StorageWords.current.kind)
                    }

                    if cleanupTask != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            let done = cleanupProgress?.done ?? 0
                            let total = max(cleanupProgress?.total ?? mb.fastVideoCount, 1)
                            ProgressView(value: Double(done), total: Double(total))
                            HStack {
                                Text("Removing \(done) of \(total)").font(.subheadline.monospacedDigit())
                                Spacer()
                                if let freed = cleanupProgress?.freedBytes, freed > 0 {
                                    Text("\(Format.bytes(freed)) freed").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            if let p = cleanupProgress, !p.phase.isEmpty {
                                Text(p.currentName.isEmpty ? p.phase : "\(p.phase) \(p.currentName)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Button("Stop", role: .destructive) { cleanupTask?.cancel() }
                    } else if mb.fastVideoCount > 0 {
                        Button(role: .destructive) {
                            confirmRemoveFastCopies = true
                        } label: {
                            Text("Remove fast video copies (free \(Format.bytes(mb.fastVideoBytes)))")
                        }
                    }

                    if let r = cleanupResult {
                        if let stopReason = r.stopReason {
                            Label(stopReason, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote).foregroundStyle(.orange)
                        } else if r.stopped {
                            Label("Stopped after removing \(r.removed) (\(Format.bytes(r.freedBytes)) freed). You can continue anytime.", systemImage: "pause.circle.fill")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if r.removed > 0 {
                            Label("Removed \(r.removed) fast \(r.removed == 1 ? "copy" : "copies") (\(Format.bytes(r.freedBytes)) freed). Your originals were not touched.", systemImage: "checkmark.circle.fill")
                                .font(.footnote).foregroundStyle(.green)
                        }
                    }
                } header: { Text("Video playback copies (\(StorageWords.current.name))") } footer: {
                    Text("Creates a small encrypted 720p copy (~3–5% extra space) for large videos so they start quickly on slow connections. Saved per storage—turn off anytime to upload originals only.")
                }

                if let secondary = multiCopy.secondaryDestination {
                    let secUsage = multiCopy.secondaryFastVideoUsage
                    Section {
                        Toggle(isOn: $secondaryStreamingCopies) {
                            HStack(spacing: 6) {
                                Text("Fast video copies")
                                Button {
                                    showFastCopyInfo = true
                                } label: {
                                    Image(systemName: "info.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("About fast video copies")
                            }
                        }
                        .onChange(of: secondaryStreamingCopies) { _, enabled in
                            Prefs.setStreamingCopies(enabled, for: secondary.location.kind)
                            multiCopy.refreshVerifiedCount()
                        }

                        if secondaryCleanupTask != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                let done = secondaryCleanupProgress?.done ?? 0
                                let total = max(secondaryCleanupProgress?.total ?? secUsage.count, 1)
                                ProgressView(value: Double(done), total: Double(total))
                                HStack {
                                    Text("Removing \(done) of \(total)").font(.subheadline.monospacedDigit())
                                    Spacer()
                                    if let freed = secondaryCleanupProgress?.freedBytes, freed > 0 {
                                        Text("\(Format.bytes(freed)) freed").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                            }
                            Button("Stop", role: .destructive) { secondaryCleanupTask?.cancel() }
                        } else if secUsage.count > 0 {
                            Button(role: .destructive) {
                                confirmRemoveSecondaryFastCopies = true
                            } label: {
                                Text("Remove fast copies from \(secondary.displayName) (free \(Format.bytes(secUsage.bytes)))")
                            }
                        }

                        if let r = secondaryCleanupResult {
                            if let stopReason = r.stopReason {
                                Label(stopReason, systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote).foregroundStyle(.orange)
                            } else if r.stopped {
                                Label("Stopped after removing \(r.removed) (\(Format.bytes(r.freedBytes)) freed). You can continue anytime.", systemImage: "pause.circle.fill")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else if r.removed > 0 {
                                Label("Removed \(r.removed) fast \(r.removed == 1 ? "copy" : "copies") from \(secondary.displayName) (\(Format.bytes(r.freedBytes)) freed). Originals were not touched.", systemImage: "checkmark.circle.fill")
                                    .font(.footnote).foregroundStyle(.green)
                            }
                        }
                    } header: { Text("Second copy playback (\(secondary.displayName))") } footer: {
                        Text("Turn off to mirror originals only to \(secondary.displayName) and save space there while keeping fast playback on \(StorageWords.current.name).")
                    }
                }
            }
            Section {
                LabeledContent("Thumbnails", value: usage.map { Format.bytes($0.thumbnails) } ?? "…")
                LabeledContent("Viewed photos", value: usage.map { Format.bytes($0.originals) } ?? "…")
                LabeledContent(StorageWords.current.cachedFilesLabel, value: usage.map { Format.bytes($0.telegram) } ?? "…")
                if let staging = usage?.staging, staging > 0 {
                    LabeledContent("Temporary upload files", value: Format.bytes(staging))
                }
                if aiModelBytes > 0 {
                    LabeledContent("On-device search models", value: Format.bytes(aiModelBytes))
                }
                Button(clearing ? "Clearing…" : "Clear", role: .destructive) {
                    clearing = true
                    Task {
                        await env.media.clearCaches()
                        refresh()
                        clearing = false
                        Haptics.success()
                        ToastCenter.shared.show(.success, "Cleared cached previews")
                    }
                }
                .disabled(clearing)
            } header: { Text("Used on this \(Device.name)") } footer: {
                Text("Previews of cloud items you've viewed, kept so they open instantly next time. Clearing never touches your photos or your backup.")
            }
            if PlusStore.offered && PlusReleaseFlags.smartSearch {
                let spec = SemanticModelManager.mobileCLIP2Apple
                let state = models.state(for: spec)
                Section {
                    switch state {
                    case .notInstalled:
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Enhanced Search Model")
                                Text("MobileCLIP2 · \(Format.bytes(spec.expectedBytes))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Download") {
                                if plus.isPlus {
                                    Haptics.selection()
                                    models.download(spec)
                                } else {
                                    showSemanticPaywall = true
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    case .downloading(let progress):
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Downloading model…")
                                Spacer()
                                Text("\(Int((progress * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: progress)
                            Button("Cancel", role: .destructive) {
                                models.cancelDownload(spec)
                            }
                            .font(.footnote)
                        }
                    case .verifying:
                        HStack(spacing: DS.Spacing.sm) {
                            ProgressView().controlSize(.small)
                            Text("Verifying checksum and unpacking…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    case .ready:
                        HStack {
                            Label("Ready on this \(Device.name)", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(DS.ColorToken.verified)
                            Spacer()
                            Button("Remove", role: .destructive) {
                                Haptics.selection()
                                models.deleteModel(spec)
                                refresh()
                            }
                            .font(.footnote)
                        }
                    case .failed(let message):
                        VStack(alignment: .leading, spacing: 8) {
                            Text(message)
                                .font(.footnote)
                                .foregroundStyle(DS.ColorToken.destructive)
                            Button("Try again") {
                                models.download(spec)
                            }
                            .font(.footnote.weight(.semibold))
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("On-device search model")
                        if !plus.isPlus { PlusBadge() }
                    }
                } footer: {
                    Text("Downloads once over Wi-Fi from GitHub Releases and verifies its SHA-256 checksum on this \(Device.name). Photos and queries never leave your device.")
                }
            }
            Section {
                Picker("Viewed photos & videos", selection: $cacheCapMB) {
                    ForEach([250, 500, 1000, 2000, 5000], id: \.self) { mb in Text(mb >= 1000 ? "\(mb / 1000) GB" : "\(mb) MB").tag(mb) }
                }
                Picker("Thumbnails", selection: $thumbnailCacheMB) {
                    ForEach([100, 300, 600, 1000], id: \.self) { mb in Text(mb >= 1000 ? "1 GB" : "\(mb) MB").tag(mb) }
                }
            } header: { Text("Limits") } footer: {
                Text("The oldest previews are removed automatically past these limits.")
            }
        }
        .navigationTitle("Storage")
        .task {
            streamingCopies = Prefs.streamingCopies
            if let secKind = multiCopy.secondaryDestination?.location.kind {
                secondaryStreamingCopies = Prefs.streamingCopies(for: secKind)
            }
            refresh()
        }
        .onDisappear {
            cleanupTask?.cancel()
            secondaryCleanupTask?.cancel()
        }
        .onChange(of: cacheCapMB) { _, _ in Task { await env.enforceCacheLimits(); refresh() } }
        .onChange(of: thumbnailCacheMB) { _, _ in Task { await env.enforceCacheLimits(); refresh() } }
        .onChange(of: models.states[SemanticModelManager.mobileCLIP2Apple.id]) { _, newState in
            if case .ready = newState {
                Haptics.success()
                refresh()
            }
        }
        .sheet(isPresented: $showSemanticPaywall) {
            PlusPaywallView(context: .smartSearch)
        }
        .sheet(isPresented: $showFastCopyInfo) {
            FastVideoCopiesInfoSheet()
        }
        .confirmationDialog("Remove fast video copies?", isPresented: $confirmRemoveFastCopies, titleVisibility: .visible) {
            Button("Remove and turn off", role: .destructive) {
                streamingCopies = false
                Prefs.setStreamingCopies(false, for: StorageWords.current.kind)
                startFastCopyCleanup()
            }
            Button("Remove only", role: .destructive) {
                startFastCopyCleanup()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees about \(Format.bytes(breakdown?.fastVideoBytes ?? 0)) in \(StorageWords.current.yourLibrary). Your original videos are never changed or deleted. Large 4K videos may take longer to start on slow connections.")
        }
        .confirmationDialog("Remove fast copies from \(multiCopy.secondaryProviderName)?", isPresented: $confirmRemoveSecondaryFastCopies, titleVisibility: .visible) {
            Button("Remove and turn off", role: .destructive) {
                if let secKind = multiCopy.secondaryDestination?.location.kind {
                    secondaryStreamingCopies = false
                    Prefs.setStreamingCopies(false, for: secKind)
                    multiCopy.refreshVerifiedCount()
                }
                startSecondaryFastCopyCleanup()
            }
            Button("Remove only", role: .destructive) {
                startSecondaryFastCopyCleanup()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees about \(Format.bytes(multiCopy.secondaryFastVideoUsage.bytes)) in \(multiCopy.secondaryProviderName). Your original videos in both clouds are never changed or deleted.")
        }
    }

    private func startSecondaryFastCopyCleanup() {
        secondaryCleanupResult = nil
        let total = multiCopy.secondaryFastVideoUsage.count
        secondaryCleanupProgress = BackupEngine.FastVideoCleanupProgress(done: 0, total: total, freedBytes: 0, currentName: "", phase: "Starting…")
        secondaryCleanupTask = Task {
            let outcome = await multiCopy.removeSecondaryFastVideoCopies { p in
                Task { @MainActor in secondaryCleanupProgress = p }
            }
            secondaryCleanupResult = outcome
            secondaryCleanupTask = nil
            secondaryCleanupProgress = nil
            if outcome.stopReason == nil && !outcome.stopped && outcome.failed == 0 {
                Haptics.success()
            }
        }
    }

    private func startFastCopyCleanup() {
        cleanupResult = nil
        let total = breakdown?.fastVideoCount ?? 0
        cleanupProgress = BackupEngine.FastVideoCleanupProgress(done: 0, total: total, freedBytes: 0, currentName: "", phase: "Starting…")
        cleanupTask = Task {
            #if os(iOS)
            IdleTimerHold.set("fastCopyCleanup", true)
            defer { IdleTimerHold.set("fastCopyCleanup", false) }
            #else
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Removing fast video copies")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            #endif
            let outcome = await Task.detached(priority: .utility) {
                await AppEnvironment.shared.engine.removeFastVideoCopies { p in
                    Task { @MainActor in cleanupProgress = p }
                }
            }.value
            cleanupResult = outcome
            cleanupTask = nil
            cleanupProgress = nil
            refresh()
            if outcome.stopReason == nil && !outcome.stopped && outcome.failed == 0 {
                Haptics.success()
            }
        }
    }

    private func refresh() {
        Task.detached {
            let u = AppEnvironment.shared.media.cacheUsage
            let modelBytes = SemanticModelManager.installedBytes()
            let items = (try? AppEnvironment.shared.store.items(status: .backedUp)) ?? []
            let computed = CloudStorageBreakdown.compute(from: items)
            await MainActor.run {
                usage = u
                aiModelBytes = modelBytes
                breakdown = computed
            }
        }
    }
}

/// Plain-English explanation of why fast video copies exist, how little space they use, and how to manage them across
/// Telegram, Google Drive, and other storage providers.
private struct FastVideoCopiesInfoSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Lelvo is end-to-end encrypted with no servers. Your storage provider only ever sees encrypted files, so no server can read your videos to transcode 480p or 720p streams on the fly.", systemImage: "lock.shield")
                    Label("Instead, Lelvo creates one compact encrypted 720p copy (~3–5% of a 4K video's size) on your device, giving you fast startup and smooth playback without giving up privacy.", systemImage: "bolt.fill")
                    Label("Your original video is always kept untouched. Saving, sharing, and restoring always use the full original file.", systemImage: "checkmark.shield")
                } header: { Text("Why Lelvo uses fast copies") }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Telegram").font(.headline)
                        Text("Recommended on. No per-GB storage bill, and helps large videos play smoothly.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Google Drive").font(.headline)
                        Text("Recommended on for 4K and large videos (~3–5% extra space) so playback doesn't stall on mobile data or slower connections. Turn off anytime to save Drive space.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Bring Your Own Storage (S3, R2, NAS, WebDAV)").font(.headline)
                        Text("Each storage remembers its own setting. Fast self-managed storage can stream 4K originals directly with this off, or keep it on for smooth 4G playback.").font(.subheadline).foregroundStyle(.secondary)
                    }
                } header: { Text("Per-storage control") }

                Section {
                    Text("Turning off Fast video copies stops Lelvo from creating new copies on future uploads for this storage. To reclaim space from older uploads, tap Remove fast video copies on the Storage screen. Every removal verifies that your original video is complete first.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } header: { Text("Turning off or removing copies") }
            }
            .navigationTitle("Fast video copies")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// One-tap maintenance screen: creates missing `d` screen copies for large/RAW photos (>= 5 MiB or RAW)
/// and removes redundant `d` copies on smaller photos (< 5 MiB non-RAW), without touching originals.
struct OptimizePhotosView: View {
    @State private var scanning = true
    @State private var needCopyCount = 0
    @State private var needVideoCount = 0
    @State private var redundantCount = 0
    @State private var running: Task<Void, Never>?
    @State private var progress: BackupEngine.LargePhotoOptimizationProgress?
    @State private var result: BackupEngine.LargePhotoOptimizationResult?
    private var env: AppEnvironment { AppEnvironment.shared }

    private var totalWork: Int { needCopyCount + needVideoCount + redundantCount }

    var body: some View {
        Form {
            Section {
                Label("Large and RAW photos (5 MB or larger) and large videos get a small copy so they open and play right away from \(StorageWords.current.yourLibrary).", systemImage: "bolt.fill")
                Label("Your original files are never changed or deleted.", systemImage: "checkmark.shield")
                Label("Needs Wi-Fi and keeps this \(Device.name) awake while running.", systemImage: "wifi")
            }
            .font(.subheadline)

            Section {
                if scanning {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Checking your library…").foregroundStyle(.secondary)
                    }
                } else if running != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        let done = progress?.done ?? 0
                        let total = max(progress?.total ?? totalWork, 1)
                        ProgressView(value: Double(done), total: Double(total))
                        Text("\(done) of \(total)").font(.subheadline.monospacedDigit())
                        if let p = progress, !p.phase.isEmpty {
                            Text(p.currentName.isEmpty ? p.phase : "\(p.phase) \(p.currentName)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Button("Stop", role: .destructive) { running?.cancel() }
                } else {
                    if totalWork == 0 {
                        Label("Your library is already optimized.", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        if needCopyCount > 0 {
                            LabeledContent("Large photos to optimize", value: "\(needCopyCount)")
                        }
                        if needVideoCount > 0 {
                            LabeledContent("Large videos to optimize", value: "\(needVideoCount)")
                        }
                        if redundantCount > 0 {
                            LabeledContent("Extra copies on small photos", value: "\(redundantCount)")
                        }
                        Button { start() } label: {
                            Label("Optimize now", systemImage: "wand.and.stars")
                        }
                    }
                }

                if let result {
                    if let stopReason = result.stopReason {
                        Label(stopReason, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else if result.stopped {
                        Label(summaryText(result, prefix: "Stopped: "), systemImage: "pause.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        Label(summaryText(result, prefix: ""), systemImage: result.failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(result.failed == 0 ? .green : .orange)
                    }
                }
            }
        }
        .navigationTitle("Optimize library")
        .interactiveDismissDisabled(running != nil)
        .task { await rescan() }
        .onDisappear { running?.cancel() }
    }

    private func rescan() async {
        scanning = true
        let scan = await Task.detached(priority: .userInitiated) {
            AppEnvironment.shared.engine.scanLargePhotosForOptimization()
        }.value
        needCopyCount = scan.needCopy.count
        needVideoCount = scan.needVideoCopy.count
        redundantCount = scan.redundantCopies.count
        scanning = false
    }

    private func start() {
        result = nil
        progress = BackupEngine.LargePhotoOptimizationProgress(done: 0, total: totalWork, currentName: "", phase: "Starting…")
        running = Task {
            #if os(iOS)
            IdleTimerHold.set("optimizePhotos", true)
            defer { IdleTimerHold.set("optimizePhotos", false) }
            #else
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Optimizing library")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            #endif
            let outcome = await Task.detached(priority: .utility) {
                await AppEnvironment.shared.engine.optimizeLargePhotos { p in
                    Task { @MainActor in progress = p }
                }
            }.value
            result = outcome
            running = nil
            progress = nil
            await rescan()
            if outcome.stopReason == nil && !outcome.stopped && outcome.failed == 0 {
                Haptics.success()
            }
        }
    }

    private func summaryText(_ r: BackupEngine.LargePhotoOptimizationResult, prefix: String) -> String {
        var parts: [String] = []
        if r.created > 0 { parts.append("\(r.created) \(r.created == 1 ? "photo" : "photos") optimized") }
        if r.videosCreated > 0 { parts.append("\(r.videosCreated) \(r.videosCreated == 1 ? "video" : "videos") optimized") }
        if r.removed > 0 { parts.append("\(r.removed) extra \(r.removed == 1 ? "copy" : "copies") removed") }
        if r.skipped > 0 { parts.append("\(r.skipped) skipped") }
        if r.failed > 0 { parts.append("\(r.failed) failed") }
        if parts.isEmpty { return "\(prefix)Nothing needed changes." }
        return "\(prefix)\(parts.joined(separator: ", "))."
    }
}
