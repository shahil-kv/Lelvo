import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(Prefs.Key.keepAwakeDuringBackup) private var keepAwake = true
    @State private var backupRunning = BackupActivity.shared.isRunning
    @State private var backupBusy = BackupActivity.shared.isRunning || BackupActivity.shared.isStarting
    @StateObject private var gallery = GalleryModel()
    @StateObject private var memories = MemoriesModel()
    @StateObject private var collections = CollectionsModel()
    @StateObject private var search = SearchModel()
    @AppStorage(Prefs.Key.communityNoteShown) private var communityNoteShown = false
    @AppStorage(Prefs.Key.howBackupWorksShown) private var howBackupWorksShown = false
    @State private var showingCommunityNote = false
    @State private var showingHowBackupWorks = false
    @State private var communityNoteHeight: CGFloat = 640
    /// Telegram was picked in the chooser; its sign-in opens once the chooser has gone.
    @State private var signInAfterChooser = false

    var body: some View {
        Group {
            // The whole app, with or without storage: with none yet, Photos shows this iPhone's photos under a
            // "Turn on backup" card and nothing signs in, uploads or syncs until a storage kind is chosen (D-008).
            if model.onboardingComplete || model.introDone {
                TabView(selection: $model.selectedTab) {
                    GalleryView()
                        .noBottomEdgeEffect()
                        .tabItem { Label("Photos", systemImage: "photo.on.rectangle") }
                        .tag(AppModel.Tab.gallery)
                    // Four tabs like Google Photos; Settings opens from the gear in Photos.
                    AlbumsView()
                        .noBottomEdgeEffect()
                        .tabItem { Label("Collections", systemImage: "rectangle.stack") }
                        .tag(AppModel.Tab.collections)
                    SearchView()
                        .noBottomEdgeEffect()
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }
                        .tag(AppModel.Tab.search)
                    Group {
                        if model.onboardingComplete { BackupDashboardView() } else { NoStorageBackupView() }
                    }
                        .noBottomEdgeEffect()
                        .tabItem { Label("Backup", systemImage: "icloud.and.arrow.up") }
                        .tag(AppModel.Tab.backup)
                }
                // Set here, not left to the asset catalog's global accent: on iOS 27 the tab bar and every `.tint` came up
                // in system blue without it.
                .tint(Color.brandAccent)
                .environmentObject(gallery)
                .environmentObject(memories)
                .environmentObject(collections)
                .environmentObject(search)
                .onChange(of: model.selectedTab, initial: true) { _, tab in
                    gallery.setTimelineVisible(tab != .backup && scenePhase == .active)
                    memories.setVisible(tab == .collections)
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    gallery.setTimelineVisible(model.selectedTab != .backup && phase == .active)
                    if phase == .background, model.selectedTab != .search { search.trimMemory() }
                }
                .onChange(of: backupBusy, initial: true) { _, busy in
                    gallery.setBackupActive(busy)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    if model.selectedTab != .search { search.trimMemory() }
                }
                .onChange(of: gallery.lockedRevision) { _, _ in
                    guard gallery.loaded else { return }
                    // Locked Folder removals must reach Search, Memories, and Collections immediately even
                    // while ordinary backup refreshes are deferred.
                    let entries = gallery.entries, rev = gallery.revision
                    search.update(entries: entries)
                    Task {
                        async let m: Void = memories.refresh(entries: entries, revision: rev)
                        async let c: Void = collections.refresh(entries: entries, revision: rev)
                        _ = await (m, c)
                    }
                }
                .task(id: DerivedRefreshKey(revision: gallery.revision, tab: model.selectedTab, backupActive: backupBusy)) {
                    guard gallery.loaded else { return }
                    let tab = model.selectedTab
                    let entries = gallery.entries, rev = gallery.revision
                    // Only build Search's inverted index on the Search tab, and Memories/Collections on the
                    // Collections tab. Skipping them on cold launch in Photos cuts launch CPU and RAM spikes.
                    if tab == .search { search.update(entries: entries) }
                    if tab == .collections {
                        async let m: Void = memories.refresh(entries: entries, revision: rev)
                        async let c: Void = collections.refresh(entries: entries, revision: rev)
                        _ = await (m, c)
                    }
                }
                .modifier(DemoBannerAbove(active: model.onboardingComplete && DemoMode.isActive))
                .toastHost(bottomPadding: 64)
                .fullScreenCover(isPresented: $model.needsSignIn) {
                    OnboardingView(signInOnly: true, forcedStorageKind: .telegram).environmentObject(model)
                }
                .fullScreenCover(isPresented: $model.turningOnBackup) {
                    OnboardingView(signInOnly: true, onLeave: { model.turningOnBackup = false }).environmentObject(model)
                }
                // Once, a moment after the photos first show: someone who just signed in sees their library working
                // before being asked anything. Marked seen only when closed, so a killed app shows it again.
                .task(id: gallery.loaded) {
                    var forced = false
                    #if DEBUG
                    // `-ShowCommunityNote`: shows it now, also in the demo library, to check how it looks.
                    forced = ProcessInfo.processInfo.arguments.contains("-ShowCommunityNote")
                    #endif
                    // Not in UI tests either: the sheet would cover the screens they tap.
                    guard gallery.loaded, model.onboardingComplete || forced, forced || (!communityNoteShown && !DemoMode.isActive && !UITestSupport.isRunning),
                          !model.needsSignIn else { return }
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled, !model.needsSignIn { showingCommunityNote = true }
                }
                .background {
                    Color.clear
                        .sheet(isPresented: $showingHowBackupWorks, onDismiss: { howBackupWorksShown = true }) {
                            HowBackupWorksSheet()
                                .presentationDetents([.large])
                        }
                }
                .task(id: model.onboardingComplete) {
                    guard model.onboardingComplete, !howBackupWorksShown, !DemoMode.isActive, !UITestSupport.isRunning, !model.needsSignIn else { return }
                    try? await Task.sleep(for: .seconds(1.2))
                    if !Task.isCancelled, !model.needsSignIn, !showingCommunityNote { showingHowBackupWorks = true }
                }
                .background {
                    Color.clear
                        .sheet(isPresented: $showingCommunityNote, onDismiss: { communityNoteShown = true }) {
                            CommunityNoteView(onClose: { showingCommunityNote = false }, onHeight: { communityNoteHeight = $0 })
                                .presentationDetents([.height(communityNoteHeight), .large])
                                // Solid: a part-height sheet is see-through glass on iOS 26, and the text over bright photos
                                // was hard to read.
                                .presentationBackground(Color(uiColor: .systemBackground))
                                .presentationDragIndicator(.visible)
                        }
                }
            } else {
                OnboardingView()
            }
        }
        .motion(Motion.standard, value: model.onboardingComplete)
        .motion(Motion.standard, value: model.introDone)
        // Attached directly to RootView (not inside TabView's `.background { Color.clear }`) so SwiftUI never loses the
        // sheet's UIKit presentation host after sign-out rebuilds RootView via `.id(model.sessionId)`.
        .sheet(isPresented: $model.showStorageChooser, onDismiss: {
            if signInAfterChooser { signInAfterChooser = false; model.turningOnBackup = true }
        }) {
            StorageChooserSheet { kind in
                model.chosenStorage = kind
                signInAfterChooser = kind != .lelvoCloud
                model.showStorageChooser = false
            }
        }
        // Separate container node from `showStorageChooser` so the two `.sheet` modifiers never collide in SwiftUI,
        // and outside `GalleryView`'s 7 stacked sheets so the Settings gear is always tappable from every tab.
        .overlay {
            Color.clear
                .allowsHitTesting(false)
                .sheet(isPresented: $model.showSettings) {
                    SettingsView().toastHost()
                }
        }

        // Keep the screen awake anywhere in the app while a backup is actively running; when paused or finished,
        // the iPhone returns to its normal auto-lock setting.
        .background(BackupActivityRootBridge(isRunning: $backupRunning, isBusy: $backupBusy))
        .onChange(of: backupRunning, initial: true) { _, running in IdleTimerHold.set("backup", running && keepAwake) }
        .onChange(of: keepAwake) { _, on in IdleTimerHold.set("backup", on && backupRunning) }
        .onChange(of: scenePhase) { _, phase in
            debugLog("App lifecycle: scenePhase=\(phase)")
            if phase == .active { IdleTimerHold.reapply() }
        }
        .onChange(of: model.selectedTab) { _, tab in
            debugLog("UI tap: tab=\(tab)")
            IdleTimerHold.reapply()
        }
    }
}

private struct DerivedRefreshKey: Equatable {
    let revision: Int
    let tab: AppModel.Tab
    let backupActive: Bool
}

/// Isolates high-frequency `BackupActivity` progress ticks (`lanes`, bytes sent) from `RootView` so the
/// root `TabView` and all 4 tabs do not re-render 10–20 times/sec during a large backup.
private struct BackupActivityRootBridge: View {
    @EnvironmentObject private var activity: BackupActivity
    @ObservedObject private var multiCopy = MultiCopyService.shared
    @Binding var isRunning: Bool
    @Binding var isBusy: Bool

    var body: some View {
        let running = activity.isRunning || multiCopy.isRepairing
        let busy = activity.isRunning || activity.isStarting || multiCopy.isRepairing || multiCopy.isStartingCopy
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: running, initial: true) { _, newValue in
                if isRunning != newValue { isRunning = newValue }
            }
            .onChange(of: busy, initial: true) { _, newValue in
                if isBusy != newValue { isBusy = newValue }
            }
    }
}

private extension View {
    /// Every tab ends like Photos: no edge effect behind the floating tab bar. On iOS 26 and later it darkens what is
    /// there to a solid black strip (#100, #102); the glass bar keeps itself readable.
    @ViewBuilder func noBottomEdgeEffect() -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .bottom) } else { self }
    }
}

/// Stacks the banner above the tabs. A top safe area inset on a TabView doesn't move each tab's navigation bar down,
/// so the banner covered the toolbar buttons.
private struct DemoBannerAbove: ViewModifier {
    /// Passed in, not read here: the demo starts inside the sign-in cover over a tab view that already exists, and a
    /// modifier with no inputs isn't drawn again, so the banner never showed (App Review must always see it).
    let active: Bool

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if active { DemoBanner() }
            content
        }
    }
}

/// Always visible in the App Review demo, so the sample library is never mistaken for a real one.
private struct DemoBanner: View {
    var body: some View {
        Label("Demo library: sample photos, nothing is uploaded", systemImage: "info.circle.fill")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemBackground).ignoresSafeArea(edges: .top))
            .accessibilityIdentifier("demoBanner")
    }
}
