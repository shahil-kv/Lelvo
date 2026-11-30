import SwiftUI
import LelvoCore

/// Backup page in the style of System Settings (iCloud, Time Machine): solid grouped sections, the status and
/// its one action on top, live uploads, library numbers, options inline, then tools.
struct MacBackupView: View {
    @EnvironmentObject private var activity: BackupActivity
    @EnvironmentObject private var navigation: MacNavigation
    @EnvironmentObject private var index: MacLibraryIndex
    @StateObject private var stats = BackupStatsModel()
    @AppStorage(Prefs.Key.wifiOnly) private var wifiOnly = true
    @AppStorage(Prefs.Key.chargingOnly) private var chargingOnly = false
    @AppStorage(Prefs.Key.backupPaused) private var paused = false
    @AppStorage(Prefs.Key.autoBackup) private var autoBackup = false
    @State private var rescanning = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var debugPage: String?

    var body: some View {
        Form {
            Section { statusRow } footer: { statusFooter }

            if activity.isRunning && !activity.lanes.isEmpty {
                Section("Uploading Now") {
                    ForEach(activity.lanes.sorted(by: { $0.key < $1.key }), id: \.key) { _, lane in laneRow(lane) }
                }
            }

            Section {
                countRow("On This Mac", stats.onDevice, Device.symbol, .gray) { navigation.selection = .library }
                countRow("Backed Up", stats.backedUp, "checkmark.icloud.fill", .green) { navigation.selection = .library }
                countRow("Only in Cloud", stats.cloudOnly, "icloud.fill", .cyan) { navigation.selection = .cloudOnly }
                countRow("Not Backed Up", index.counts[.notBackedUp] ?? 0, "icloud.slash.fill", .orange) { navigation.selection = .notBackedUp }
                CloudSpaceRow()
                NavigationLink {
                    FailedItemsView()
                } label: {
                    iconLabel("Failed", "exclamationmark.icloud.fill", stats.failed > 0 ? .red : .gray, value: stats.failed)
                }
                if stats.skipped > 0 {
                    NavigationLink {
                        SkippedPhotosView()
                    } label: {
                        iconLabel("Skipped Photos", "eye.slash", .gray, value: stats.skipped)
                    }
                }
                if stats.removedFromBackup > 0 {
                    NavigationLink {
                        RemovedFromBackupView()
                    } label: {
                        iconLabel("Removed from Backup", "icloud.slash", .gray, value: stats.removedFromBackup)
                    }
                }
            } header: { Text("Library") } footer: {
                Button("What the icons on photos mean") { openWindow(id: MacNavigation.legendWindowId) }
                    .buttonStyle(.link)
            }

            Section {
                Toggle(isOn: $autoBackup) { iconLabel("Back Up Automatically", "arrow.triangle.2.circlepath", .accentColor) }
                    .accessibilityLabel("Back Up Automatically")
                Toggle(isOn: $wifiOnly) { iconLabel("Wi-Fi Only", "wifi", .accentColor) }
                    .accessibilityLabel("Wi-Fi Only")
                Toggle(isOn: $chargingOnly) { iconLabel("Only on Power Adapter", "powerplug.fill", .green) }
                    .accessibilityLabel("Only on Power Adapter")
            } header: { Text("Options") } footer: {
                Text(autoBackup ? "While Lelvo is open, even with its window closed, new photos are backed up about a minute after they reach Photos."
                                : "Nothing uploads on its own. Use Back Up Now, or select photos and choose Back Up.")
            }

            Section("Tools") {
                NavigationLink { FreeUpSpaceView() } label: { iconLabel("Free Up Space", "internaldrive.fill", .accentColor) }
                NavigationLink { SaveAllToPhotosView() } label: { iconLabel("Save All to Photos", "square.and.arrow.down.on.square.fill", .teal) }
                NavigationLink { TakeoutGuideView(source: .photos) } label: { iconLabel("Import from Google Photos", "photo.stack", .orange) }
                NavigationLink { TakeoutGuideView(source: .drive) } label: { iconLabel("Import from Google Drive", "folder", .accentColor) }
                if ProStore.offered {
                    NavigationLink { DuplicatesView() } label: { iconLabel("Smart Cleanup", "wand.and.stars", .purple) }
                }
                Button { rescan() } label: {
                    HStack {
                        iconLabel("Re-scan \(StorageWords.current.name) Library", "arrow.clockwise", .teal)
                        Spacer()
                        if rescanning { ProgressView().controlSize(.small) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(rescanning)
            }
        }
        .formStyle(.grouped)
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
        .animation(.snappy(duration: 0.25), value: activity.isRunning)
        .animation(.snappy(duration: 0.25), value: activity.lanes.count)
    }

    // MARK: - Status

    private enum Status { case running, stopped, complete, failures, notBackedUp }

    private var state: Status {
        if activity.isRunning { return .running }
        // A run that hit an error every file would hit (signed out, channel gone, disk full) says why, not "complete" (I9).
        if activity.lastSummary?.error != nil { return .stopped }
        if stats.left > 0 { return .notBackedUp }
        return stats.failed > 0 ? .failures : .complete
    }

    private var statusRow: some View {
        let left = activity.isRunning && activity.total > 0 ? activity.remaining : stats.left
        let (icon, tint, title): (String, Color, String) = {
            switch state {
            // Nothing in Photos at all: "complete" would claim photos are safe that don't exist.
            case .complete where stats.loaded && stats.onDevice == 0: return ("photo.on.rectangle", .secondary, "No Photos on This Mac")
            case .complete: return ("checkmark.icloud.fill", .green, "Backup Complete")
            case .stopped: return ("exclamationmark.icloud.fill", .orange, "Backup Stopped")
            case .failures:
                // Only lost their messages in Telegram: say so, not "couldn't be backed up" (D2).
                let words = stats.failureWords
                let title = words.missingFromCloud == stats.failed ? words.failedHeadline
                    : "\(stats.failed) Item\(stats.failed == 1 ? "" : "s") Couldn't Be Backed Up"
                return ("exclamationmark.icloud.fill", .orange, title)
            case .running: return ("icloud.and.arrow.up.fill", .accentColor, "Backing Up \(left.formatted()) Item\(left == 1 ? "" : "s")")
            case .notBackedUp: return (paused ? "pause.circle.fill" : "icloud.slash.fill", paused ? .orange : .gray,
                                       "\(left.formatted()) Item\(left == 1 ? "" : "s") Not Backed Up")
            }
        }()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                // The Lelvo mark catches each photo Telegram confirms; the small symbol carries the status.
                CatchingMark(status: state == .complete ? .complete : state == .running ? .working : (state == .failures || state == .stopped) ? .attention : .idle,
                             width: 76)
                    .overlay(alignment: .bottomTrailing) {
                        if state != .complete && state != .running {
                            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                                .background(Circle().fill(.background).padding(-2))
                                .offset(x: 6, y: 6)
                        }
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold)).contentTransition(.numericText()).motion(Motion.standard, value: title)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 12)
                action
            }
            if activity.isRunning && activity.total > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: Double(activity.done), total: Double(max(activity.total, 1)))
                    HStack {
                        Text("\(activity.done.formatted()) of \(activity.total.formatted())")
                        if activity.failed > 0 { Text("· \(activity.failed) failed").foregroundStyle(.red) }
                        Spacer()
                        Text("\(activity.remaining.formatted()) left")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .transition(.opacity)
            }
        }
        .padding(.vertical, 6)
    }

    private var subtitle: String {
        switch state {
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

    @ViewBuilder private var statusFooter: some View {
        if let last = UserDefaults.standard.object(forKey: Prefs.Key.lastBackupAt) as? Date {
            Text("Last upload \(Format.relative(last)).")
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
            HStack(spacing: 8) {
                switch cause {
                case .sessionEnded:
                    // Drive: sign in to Google again, never a reset (that would remove this library here).
                    Button(label) { if AppEnvironment.shared.usesTelegram { AppModel.shared.reset(keepingChoices: true) } else { GoogleReconnect.start() } }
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
            Button(paused ? "Resume" : "Back Up Now") { ContinuedBackup.start(everything: true) }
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

    // MARK: - Rows

    private func laneRow(_ lane: BackupActivity.LaneProgress) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(lane.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(lane.total > 0 ? "\(Format.bytes(lane.sent)) of \(Format.bytes(lane.total))" : "Preparing…")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: lane.total > 0 ? Double(lane.sent) : 0, total: Double(max(lane.total, 1)))
                .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    private func countRow(_ title: String, _ value: Int, _ symbol: String, _ tint: Color, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack {
                iconLabel(title, symbol, tint, value: value)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// System Settings row: white glyph on a coloured rounded square, title, optional trailing value.
    private func iconLabel(_ title: String, _ symbol: String, _ tint: Color, value: Int? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
            if let value {
                Spacer()
                Text(value.formatted()).monospacedDigit().foregroundStyle(.secondary).contentTransition(.numericText())
            }
        }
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
