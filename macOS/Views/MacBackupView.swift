import SwiftUI
import LelvoCore

/// Desktop-first Backup workspace: hero status header with live progress, 4-up clickable library metrics,
/// and a two-column layout pairing automatic backup rules alongside library tools.
struct MacBackupView: View {
    @EnvironmentObject private var activity: BackupActivity
    @EnvironmentObject private var navigation: MacNavigation
    @EnvironmentObject private var index: MacLibraryIndex
    @ObservedObject private var plus = PlusStore.shared
    @StateObject private var stats = BackupStatsModel()
    @AppStorage(Prefs.Key.wifiOnly) private var wifiOnly = true
    @AppStorage(Prefs.Key.chargingOnly) private var chargingOnly = false
    @AppStorage(Prefs.Key.backupPaused) private var paused = false
    @AppStorage(Prefs.Key.autoBackup) private var autoBackup = false
    @State private var rescanning = false
    @State private var pinnedLaneKey: String?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var debugPage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.xl) {
                heroSection

                if activity.isRunning && !activity.lanes.isEmpty {
                    uploadingSection
                }

                librarySection

                if PlusStore.offered && PlusReleaseFlags.multiCopy {
                    MultiCopyDestinationsCard(backedUpCount: stats.backedUp)
                }

                HStack(alignment: .top, spacing: DS.Spacing.lg) {
                    rulesColumn
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    toolsColumn
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: 880, alignment: .leading)
            .padding(.horizontal, DS.Spacing.xl)
            .padding(.vertical, DS.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Backup")
        .navigationSubtitle("To \(StorageWords.current.yourLibrary)")
        .onAppear { stats.refresh() }
        #if DEBUG
        .navigationDestination(item: $debugPage) { page in
            switch page {
            case "failed": FailedItemsView()
            case "duplicates": DuplicatesView()
            default: FreeUpSpaceView()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .debugPush)) { debugPage = $0.object as? String }
        #endif
        .onChange(of: activity.isRunning) { _, _ in stats.refresh() }
        .motion(Motion.standard, value: activity.isRunning)
        .motion(Motion.standard, value: activity.lanes.count)
    }

    // MARK: - Hero Status

    private enum Status { case loading, running, stopped, complete, failures, notBackedUp }

    private var state: Status {
        if activity.isRunning { return .running }
        if !stats.loaded { return .loading }
        if paused && stats.left > 0 { return .notBackedUp }
        // A run that hit an error every file would hit (signed out, channel gone, disk full) says why, not "complete" (I9).
        if activity.lastSummary?.error != nil { return .stopped }
        if stats.left > 0 { return .notBackedUp }
        return stats.failed > 0 ? .failures : .complete
    }

    private var heroSection: some View {
        let left = activity.isRunning && activity.total > 0 ? activity.remaining : stats.left
        let (icon, tint, title, pillText): (String, Color, String, String) = {
            switch state {
            case .loading:
                return ("icloud", .secondary, "Checking Your Photos…", "Loading")
            case .complete where stats.loaded && stats.onDevice == 0:
                return ("photo.on.rectangle", .secondary, "No Photos on This Mac", "Empty")
            case .complete:
                return ("checkmark.icloud.fill", DS.ColorToken.verified, "Backup Complete", "Verified")
            case .stopped:
                return ("exclamationmark.icloud.fill", DS.ColorToken.attention, "Backup Stopped", "Attention")
            case .failures:
                let words = stats.failureWords
                let title = words.missingFromCloud == stats.failed ? words.failedHeadline(storage: StorageWords.current)
                    : "\(stats.failed) Item\(stats.failed == 1 ? "" : "s") Couldn't Be Backed Up"
                return ("exclamationmark.icloud.fill", DS.ColorToken.attention, title, "\(stats.failed) Failed")
            case .running:
                return ("icloud.and.arrow.up.fill", DS.ColorToken.brand, "Backing Up \(left.formatted()) Item\(left == 1 ? "" : "s")", "Uploading")
            case .notBackedUp:
                return (paused ? "pause.circle.fill" : "icloud.slash.fill",
                        paused ? DS.ColorToken.attention : .secondary,
                        "\(left.formatted()) Item\(left == 1 ? "" : "s") Not Backed Up",
                        paused ? "Paused" : "Waiting")
            }
        }()

        return SurfaceCard(padding: DS.Spacing.lg, radius: DS.Radius.xl) {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                HStack(alignment: .center, spacing: DS.Spacing.md) {
                    CatchingMark(
                        status: state == .complete ? .complete : state == .running ? .working : (state == .failures || state == .stopped) ? .attention : .idle,
                        width: 72
                    )

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: DS.Spacing.xs) {
                            Text(title)
                                .font(.title2.weight(.semibold))
                                .contentTransition(.numericText())
                                .motion(Motion.standard, value: title)
                            StatusPill(text: pillText, symbol: icon, tint: tint)
                        }
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if let last = UserDefaults.standard.object(forKey: Prefs.Key.lastBackupAt) as? Date, !activity.isRunning {
                            Text("Last upload \(Format.relative(last))")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer(minLength: DS.Spacing.md)
                    action
                }

                if activity.isRunning && activity.total > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(activity.done), total: Double(max(activity.total, 1)))
                            .tint(DS.ColorToken.brand)
                        HStack {
                            Text("\(activity.done.formatted()) of \(activity.total.formatted()) confirmed")
                            if activity.failed > 0 {
                                Text("· \(activity.failed.formatted()) failed")
                                    .foregroundStyle(DS.ColorToken.destructive)
                            }
                            Spacer()
                            if let eta = activity.overallTimeLeft {
                                Text("\(activity.remaining.formatted()) left · \(eta)")
                            } else if activity.isLongRun {
                                Text("\(activity.remaining.formatted()) left · \(activity.longRunLabel)")
                            } else if activity.isEstimatingTime {
                                Text("\(activity.remaining.formatted()) left · Estimating time…")
                            } else {
                                Text("\(activity.remaining.formatted()) left")
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                    .transition(.opacity)
                }
            }
        }
    }

    private var subtitle: String {
        switch state {
        case .loading: return "Checking your photo library…"
        case .running: return activity.notice ?? activity.message ?? "Uploading originals to \(StorageWords.current.yourLibrary)."
        case .stopped: return activity.lastSummary?.error ?? "Backup stopped."
        case .complete where stats.loaded && stats.onDevice == 0:
            return "Photos on this Mac has no photos or videos yet. New ones go to \(StorageWords.current.yourLibrary) as you add them."
        case .complete:
            return stats.removedFromBackup > 0
                ? "Everything else in Photos on this Mac is in \(StorageWords.current.yourLibrary). \(BackupDashboardView.removedLine(stats.removedFromBackup, device: "Mac"))"
                : "Everything in Photos on this Mac is in \(StorageWords.current.yourLibrary)."
        case .failures:
            return stats.missingFromCloud == stats.failed ? "Everything else is safe." : "Everything else is safe. Retry, or open Failed to see why."
        case .notBackedUp: return paused ? "Paused. Automatic backups wait until you resume." : "Back Up Now uploads them all."
        }
    }

    @ViewBuilder private var action: some View {
        if activity.isRunning {
            Button("Pause") {
                AppEnvironment.shared.engine.pause()
                ToastCenter.shared.show(.info, "Pausing the backup")
            }
            .controlSize(.large)
        } else if activity.isStarting {
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Starting…")
                }
            }
            .controlSize(.large)
            .disabled(true)
        } else if let cause = activity.lastSummary?.stopCause, let label = cause.actionLabel(for: StorageWords.current.kind) {
            HStack(spacing: DS.Spacing.xs) {
                switch cause {
                case .sessionEnded:
                    Button(label) {
                        switch AppEnvironment.shared.library.location?.kind {
                        case .drive: GoogleReconnect.start()
                        case .dropbox: DropboxReconnect.start()
                        case .onedrive: OneDriveReconnect.start()
                        default: AppModel.shared.reset(keepingChoices: true)
                        }
                    }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                case .channelUnavailable:
                    Button(label) { openSettings() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    if stats.left > 0 {
                        Button("Back Up Now") { ContinuedBackup.start(everything: true) }
                            .controlSize(.large)
                    }
                case .deviceStorageFull, .storageFull:
                    EmptyView()
                }
            }
        } else if stats.left > 0 {
            Button(paused ? "Resume" : "Back Up Now") { ContinuedBackup.start(everything: stats.pending == 0) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("b", modifiers: .command)
        } else if stats.retryable > 0 {
            Button(stats.missingFromCloud == stats.failed ? "Back Up Again" : "Retry") {
                ToastCenter.shared.show(.info, "Retrying \(stats.retryable) failed")
                Task {
                    await Task.detached { AppEnvironment.shared.engine.retryFailed() }.value
                    ContinuedBackup.start()
                }
            }
            .controlSize(.large)
        }
    }

    // MARK: - Live Upload Lanes

    private var uploadingSection: some View {
        let now = Date()
        let pinned: (key: String, value: BackupActivity.LaneProgress)? = pinnedLaneKey.flatMap { key in
            guard let lane = activity.lanes[key],
                  lane.total > 0, lane.sent > 0, lane.sent < lane.total,
                  now.timeIntervalSince(lane.updatedAt) <= 6 else { return nil }
            return (key, lane)
        }
        let lead = pinned ?? activity.lanes.sorted { a, b in
            let aActive = a.value.total > 0 && a.value.sent < a.value.total
            let bActive = b.value.total > 0 && b.value.sent < b.value.total
            if aActive != bActive { return aActive }
            let aMoving = a.value.sent > 0
            let bMoving = b.value.sent > 0
            if aMoving != bMoving { return aMoving }
            if a.value.updatedAt != b.value.updatedAt { return a.value.updatedAt > b.value.updatedAt }
            return a.key < b.key
        }.first
        let others = max(0, activity.lanes.count - 1)
        return VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            SectionHeading(title: "Uploading Now", detail: others > 0 ? "+\(others) more" : nil)
            if let lead {
                SurfaceCard(padding: DS.Spacing.md, radius: DS.Radius.lg) {
                    laneRow(lead.value)
                }
                .onChange(of: lead.key) { _, newKey in pinnedLaneKey = newKey }
                .onAppear { pinnedLaneKey = lead.key }
            }
        }
    }

    private func laneRow(_ lane: BackupActivity.LaneProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(lane.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(lane.total > 0 ? "\(Format.bytes(lane.sent)) of \(Format.bytes(lane.total))" : "Preparing…")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: lane.total > 0 ? Double(lane.sent) : 0, total: Double(max(lane.total, 1)))
                .controlSize(.small)
                .tint(DS.ColorToken.brand)
                .animation(.linear(duration: 0.25), value: lane.sent)
        }
    }

    // MARK: - Library Metrics

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack {
                SectionHeading(title: "Library")
                Spacer()
                Button("What the icons mean") { openWindow(id: MacNavigation.legendWindowId) }
                    .buttonStyle(.link)
                    .font(.caption)
            }

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: DS.Spacing.sm), count: 4),
                spacing: DS.Spacing.sm
            ) {
                MetricTile(title: "On This Mac", value: stats.onDevice, symbol: Device.symbol, tint: .secondary) {
                    navigation.selection = .library
                }
                MetricTile(title: "Backed Up", value: stats.backedUp, symbol: "checkmark.icloud.fill", tint: DS.ColorToken.verified) {
                    navigation.selection = .library
                }
                MetricTile(title: "Only in Cloud", value: stats.cloudOnly, symbol: "icloud.fill", tint: DS.ColorToken.brand) {
                    navigation.selection = .cloudOnly
                }
                MetricTile(title: "Not Backed Up", value: index.counts[.notBackedUp] ?? 0, symbol: "icloud.slash.fill", tint: DS.ColorToken.attention) {
                    navigation.selection = .notBackedUp
                }
            }

            SurfaceCard(padding: 0, radius: DS.Radius.md) {
                VStack(spacing: 0) {
                    CloudSpaceRow()
                        .padding(.horizontal, DS.Spacing.md)
                        .padding(.vertical, DS.Spacing.sm)

                    Divider().padding(.leading, DS.Spacing.md)

                    NavigationLink {
                        FailedItemsView()
                    } label: {
                        toolRow(
                            "Failed",
                            symbol: "exclamationmark.icloud.fill",
                            tint: stats.failed > 0 ? DS.ColorToken.destructive : .secondary,
                            trailingCount: stats.failed
                        )
                    }
                    .buttonStyle(.plain)

                    if stats.skipped > 0 {
                        Divider().padding(.leading, DS.Spacing.md)
                        NavigationLink {
                            SkippedPhotosView()
                        } label: {
                            toolRow("Skipped Photos", symbol: "eye.slash", tint: .secondary, trailingCount: stats.skipped)
                        }
                        .buttonStyle(.plain)
                    }

                    if stats.removedFromBackup > 0 {
                        Divider().padding(.leading, DS.Spacing.md)
                        NavigationLink {
                            RemovedFromBackupView()
                        } label: {
                            toolRow("Removed from Backup", symbol: "icloud.slash", tint: .secondary, trailingCount: stats.removedFromBackup)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Rules & Tools Columns

    private var rulesColumn: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            SectionHeading(title: "Options")
            SurfaceCard(padding: 0, radius: DS.Radius.lg) {
                VStack(spacing: 0) {
                    toggleRow("Back Up Automatically", symbol: "arrow.triangle.2.circlepath", tint: DS.ColorToken.brand, isOn: $autoBackup)
                    Divider().padding(.leading, DS.Spacing.md)
                    toggleRow("Wi-Fi Only", symbol: "wifi", tint: DS.ColorToken.brand, isOn: $wifiOnly)
                    Divider().padding(.leading, DS.Spacing.md)
                    toggleRow("Only on Power Adapter", symbol: "powerplug.fill", tint: DS.ColorToken.verified, isOn: $chargingOnly)
                }
            }
            Text(autoBackup ? "While Lelvo is open, even with its window closed, new photos are backed up about a minute after they reach Photos."
                            : "Nothing uploads on its own. Use Back Up Now, or select photos and choose Back Up.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Spacing.xxs)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var toolsColumn: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            SectionHeading(title: "Tools")
            SurfaceCard(padding: 0, radius: DS.Radius.lg) {
                VStack(spacing: 0) {
                    NavigationLink { FreeUpSpaceView() } label: {
                        HStack(spacing: DS.Spacing.sm) {
                            symbolBadge("internaldrive", tint: DS.ColorToken.brand)
                            Text("Free Up Space")
                                .font(.callout)
                                .foregroundStyle(.primary)
                            if PlusStore.offered && PlusReleaseFlags.freeUpSpace && !plus.isPlus { PlusBadge() }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, DS.Spacing.md)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Divider().padding(.leading, DS.Spacing.md)

                    NavigationLink { SaveAllToPhotosView() } label: {
                        toolRow("Save All to Photos", symbol: "square.and.arrow.down.on.square", tint: .teal)
                    }
                    .buttonStyle(.plain)

                    Divider().padding(.leading, DS.Spacing.md)

                    NavigationLink { ImportSourcesView() } label: {
                        toolRow("Import from a folder, drive or Google", symbol: "photo.stack", tint: DS.ColorToken.attention)
                    }
                    .buttonStyle(.plain)

                    if PlusStore.offered && PlusReleaseFlags.smartCleanup {
                        Divider().padding(.leading, DS.Spacing.md)
                        NavigationLink { DuplicatesView() } label: {
                            HStack(spacing: DS.Spacing.sm) {
                                symbolBadge("wand.and.stars", tint: DS.ColorToken.brand)
                                Text("Smart Cleanup")
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                if !plus.isPlus { PlusBadge() }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, DS.Spacing.md)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Divider().padding(.leading, DS.Spacing.md)

                    Button { rescan() } label: {
                        HStack(spacing: DS.Spacing.sm) {
                            symbolBadge("arrow.clockwise", tint: .teal)
                            Text("Re-scan \(StorageWords.current.name) Library")
                                .font(.callout)
                                .foregroundStyle(.primary)
                            Spacer()
                            if rescanning {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .padding(.horizontal, DS.Spacing.md)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(rescanning)
                }
            }
        }
    }

    // MARK: - Row Builders

    private func toggleRow(_ title: String, symbol: String, tint: Color, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: DS.Spacing.sm) {
                symbolBadge(symbol, tint: tint)
                Text(title).font(.callout)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityLabel(title)
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, 10)
    }

    private func toolRow(_ title: String, symbol: String, tint: Color, trailingCount: Int? = nil) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            symbolBadge(symbol, tint: tint)
            Text(title)
                .font(.callout)
                .foregroundStyle(.primary)
            Spacer()
            if let trailingCount {
                Text(trailingCount.formatted())
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentTransition(.numericText())
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func symbolBadge(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func rescan() {
        rescanning = true
        Task {
            await LibraryRescan.run()
            stats.refresh()
            rescanning = false
        }
    }
}
