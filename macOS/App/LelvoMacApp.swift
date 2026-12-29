import SwiftUI
import LelvoCore

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// macOS has no memory-warning callback; this is the same trim iPhone does in `applicationDidReceiveMemoryWarning`.
    private var memoryPressure: DispatchSourceMemoryPressure?

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = NetworkStatus.shared
        AppDiagnostics.install()
        appLog(AppMemory.deviceSummary())
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler {
            let before = AppMemory.footprintMB()
            AppEnvironment.shared.media.trimMemory()
            ThumbnailPipeline.shared.clearMemory()
            SemanticSearchService.shared.trimMemory()
            let after = AppMemory.footprintMB()
            AppLog.shared.warn("Memory pressure: footprint \(before) -> \(after) MB, thermal \(AppMemory.thermalStateName())")
        }
        pressure.resume()
        memoryPressure = pressure
        #if DEBUG
        DebugHooks.install()
        #endif
        BackgroundTasks.register()
        // Nothing talks to Telegram before a library is set up (D-008); sign-in starts TDLib itself.
        if Prefs.onboardingComplete {
            if AppEnvironment.shared.usesTelegram { AppEnvironment.shared.td.start() }
            BackgroundTasks.scheduleAll()
        }
        AppEnvironment.shared.secondCopy.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        LockedFolderStore.shared.noteBecameActive()
        if PlusStore.offered { PlusStore.shared.refreshEntitlement() }
        // Switching back to Lelvo from another app doesn't always change SwiftUI's scenePhase on macOS:
        // trigger the throttled delta catch-up and resume Drive foreground polling here too.
        guard AppModel.shared.onboardingComplete else { return }
        Task.detached(priority: .utility) {
            await TrashSync.shared.onOpen()
            await MetaSync.shared.send()
        }
        TrashSync.shared.startForegroundPolling()
    }

    func applicationDidResignActive(_ notification: Notification) {
        LockedFolderStore.shared.noteEnteredBackground()
        TrashSync.shared.stopForegroundPolling()
    }

    func applicationWillTerminate(_ notification: Notification) {
        appLog("App: willTerminate (footprint \(AppMemory.footprintMB()) MB, thermal \(AppMemory.thermalStateName()))")
        TrashSync.shared.stopForegroundPolling()
        let env = AppEnvironment.shared
        env.originalsCache.flush()
        env.thumbnailCache.flush()
    }

    /// Like Photos: closing the window keeps backups (and the menu bar status) running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct LelvoMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared
    @StateObject private var navigation = MacNavigation.shared
    @AppStorage(MacPrefs.showMenuBarExtra) private var showMenuBarExtra = true
    @Environment(\.scenePhase) private var scenePhase
    /// True for this process launch only: the opening plays once, not each time the window is reopened.
    @State private var launching = !UITestSupport.isRunning

    // Before anything reads the settings it may reset: AppModel copies them when first used.
    init() {
        UITestSupport.prepareIfNeeded()
    }

    var body: some Scene {
        Window("Lelvo", id: MacNavigation.mainWindowId) {
            Group {
                #if DEBUG
                // Debug only: the live Drive check (phase-3-drive.md, 3.4).
                if ProcessInfo.processInfo.arguments.contains("-driveConformance") { DriveConformanceView().frame(minWidth: 560, minHeight: 640) } else { MacRootView() }
                #else
                MacRootView()
                #endif
            }
                .id(model.sessionId)
                .environmentObject(model)
                .environmentObject(navigation)
                .environmentObject(BackupActivity.shared)
                .lockedFolderPrivacyCover()
                .launchOverlay(isLaunching: $launching)
        }
        .defaultSize(width: 1320, height: 860)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands { MacCommands(navigation: navigation, model: model) }
        .onChange(of: scenePhase) { _, phase in handle(phase) }

        Window("What the Icons Mean", id: MacNavigation.legendWindowId) {
            MacIconGuide()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        // Also under Backup → Tools; the File menu makes it easy to find (owner, 2026-12-01).
        Window("Save All to Photos", id: MacNavigation.saveAllWindowId) {
            NavigationStack { SaveAllToPhotosView() }
                .frame(minWidth: 460, minHeight: 420)
        }
        .defaultPosition(.center)

        Settings {
            MacSettingsView()
                .environmentObject(model)
                .environmentObject(BackupActivity.shared)
        }

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarStatusView()
                .environmentObject(model)
                .environmentObject(navigation)
                .environmentObject(BackupActivity.shared)
        } label: {
            MenuBarIcon().environmentObject(BackupActivity.shared)
        }
        .menuBarExtraStyle(.window)
    }

    private func handle(_ phase: ScenePhase) {
        let env = AppEnvironment.shared
        switch phase {
        case .active:
            LockedFolderStore.shared.noteBecameActive()
            // On-device search, places, documents, and memory scoring work offline even without backup connected.
            // Brief delay keeps cold-launch PhotoKit and cooperative threads clear for the initial timeline render.
            if PhotoLibraryService.hasAccess { env.search.indexInForeground(delay: 4) }
            // Files from a Copy before Lelvo last quit stay while they're on the clipboard: a paste still needs them.
            let onClipboard = Set((NSPasteboard.general.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? [])
            Task.detached(priority: .utility) { HandOffFiles.shared.clearLeftoversOnce(keeping: onClipboard) }
            guard model.onboardingComplete else { return }
            if env.usesTelegram { env.td.start() }
            Task { await env.enforceCacheLimits() }
            Task.detached(priority: .utility) {
                await TrashSync.shared.onOpen()
                // Also when that stopped early (offline, a FLOOD_WAIT): changes waiting from last time still go.
                await MetaSync.shared.send()
            }
            TrashSync.shared.startForegroundPolling()
            if env.library.hasPendingRestore {
                env.library.resumeRestoreInBackground()
            }
            Task.detached(priority: .utility) {
                guard env.library.needsRepairScan, (try? await env.waitForStorage(timeout: 30)) != nil else { return }
                _ = try? await env.library.scan(full: true)
            }
        case .inactive:
            // Don't lock on inactive — only real background + grace (Ente).
            TrashSync.shared.stopForegroundPolling()
        case .background:
            TrashSync.shared.stopForegroundPolling()
            LockedFolderStore.shared.noteEnteredBackground()
            SemanticSearchService.shared.stopIndexing()
            Task.detached(priority: .userInitiated) { await TrashSync.shared.send(); await MetaSync.shared.send() }
            env.originalsCache.flush()
            env.thumbnailCache.flush()
        default: break
        }
    }
}

enum MacPrefs {
    static let showMenuBarExtra = "macShowMenuBarExtra"
    static let tileSize = "macTileSize"
    static let squareTiles = "macSquareTiles"
}

/// Sidebar selection and app-wide requests (menu commands, menu bar extra) for the main window.
@MainActor
final class MacNavigation: ObservableObject {
    static let shared = MacNavigation()
    static let mainWindowId = "main"
    static let legendWindowId = "icon-guide"
    static let saveAllWindowId = "save-all-to-photos"

    @Published var selection: SidebarItem? = .library
    /// Commands from the menu bar, handled by whichever view is on screen.
    let commands = PassthroughCommands()
}

/// Lightweight fan-out for menu commands (zoom, info, select all…).
@MainActor
final class PassthroughCommands {
    enum Command { case zoomIn, zoomOut, toggleInfo, selectAll, find, refresh }
    private var handlers: [UUID: (Command) -> Bool] = [:]

    func subscribe(_ handler: @escaping (Command) -> Bool) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func unsubscribe(_ id: UUID) { handlers[id] = nil }

    func send(_ command: Command) {
        for handler in handlers.values where handler(command) { return }
    }
}

struct MacRootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            // The whole app, with or without storage: with none yet, the library shows this Mac's photos under a
            // "Turn on backup" card and nothing signs in, uploads or syncs until a storage kind is chosen (D-008).
            if (model.onboardingComplete || model.introDone) && !model.needsSignIn {
                MainWindowView()
                    .transition(.opacity)
            } else {
                // Each step sets its own size: the intro is a 640 × 760 window, sign-in steps at least 820 × 640.
                OnboardingView(signInOnly: model.needsSignIn, forcedStorageKind: model.needsSignIn ? .telegram : nil)
                    .toolbar(removing: .title)
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: model.onboardingComplete && !model.needsSignIn)
        // The intro is a small 640 × 760 window (spec, "macOS"); the library gets its usual size once it opens.
        .animation(.easeInOut(duration: 0.35), value: model.introDone)
        .onAppear {
            guard showsIntro else { return }
            DispatchQueue.main.async { Self.resizeMainWindow(to: CGSize(width: 640, height: 760), animate: false) }
        }
        .onChange(of: showsIntro) { _, intro in
            guard !intro else { return }
            Self.resizeMainWindow(to: CGSize(width: 1320, height: 860), animate: true)
        }
    }

    /// The welcome pages are up (not the photos, and not a sign-in that a session ending brought back).
    private var showsIntro: Bool { !model.onboardingComplete && !model.introDone }

    /// Resizes the main window around its centre, kept on screen.
    private static func resizeMainWindow(to size: CGSize, animate: Bool) {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(MacNavigation.mainWindowId) == true })
                ?? NSApp.keyWindow else { return }
        var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: size))
        frame.origin = CGPoint(x: window.frame.midX - frame.width / 2, y: window.frame.midY - frame.height / 2)
        window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true, animate: animate)
    }
}

struct MacCommands: Commands {
    @ObservedObject var navigation: MacNavigation
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        SidebarCommands()
        InspectorCommands()
        CommandGroup(replacing: .newItem) {}
        CommandGroup(after: .newItem) {
            Button("Back Up Now") { ContinuedBackup.start(everything: true) }
                .keyboardShortcut("b", modifiers: [.command])
                .disabled(!model.onboardingComplete)
            Button("Pause Backup") { AppEnvironment.shared.engine.pause() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(!model.onboardingComplete)
            Divider()
            Button("Refresh") {
                PhotoAvailability.recheckIfNeeded(force: true)
                Task {
                    if model.onboardingComplete {
                        await TrashSync.shared.onOpen(force: true)
                    }
                    navigation.commands.send(.refresh)
                }
            }
            .keyboardShortcut("r", modifiers: [.command])
            Divider()
            Button("Save All to Photos…") { openWindow(id: MacNavigation.saveAllWindowId) }
                .disabled(!model.onboardingComplete)
        }
        CommandGroup(before: .toolbar) {
            Button("Zoom In") { navigation.commands.send(.zoomIn) }.keyboardShortcut("+", modifiers: .command)
            Button("Zoom Out") { navigation.commands.send(.zoomOut) }.keyboardShortcut("-", modifiers: .command)
            Button("Show Info") { navigation.commands.send(.toggleInfo) }.keyboardShortcut("i", modifiers: .command)
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button("What the Icons Mean") { openWindow(id: MacNavigation.legendWindowId) }
        }
        CommandMenu("Go") {
            ForEach(SidebarItem.goMenu, id: \.self) { item in
                Button(item.title) {
                    openWindow(id: MacNavigation.mainWindowId)
                    navigation.selection = item
                }
                .keyboardShortcut(item.shortcut, modifiers: .command)
            }
        }
    }
}

/// Help → What the Icons Mean: every backup status badge with what it means (as on iPhone).
struct MacIconGuide: View {
    var body: some View {
        Form {
            Section {
                ForEach(BackupBadge.allCases, id: \.self) { badge in
                    HStack(alignment: .top, spacing: 14) {
                        BadgeView(badge: badge).scaleEffect(1.4).frame(width: 26, height: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(badge.label).font(.headline)
                            Text(badge.explanation).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 3)
                }
            } footer: {
                Text("The small badge in the top corner of each photo shows where it is.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
