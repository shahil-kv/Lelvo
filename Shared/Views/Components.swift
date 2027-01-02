import SwiftUI
#if os(iOS)
import UIKit
#endif
import LelvoCore

enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func date(_ date: Date?, style: DateFormatter.Style = .medium, time: DateFormatter.Style = .short) -> String {
        guard let date else { return "Unknown date" }
        return DateFormatter.localizedString(from: date, dateStyle: style, timeStyle: time)
    }

    /// "About 4 min left".
    static func timeLeft(_ seconds: Int) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .short
        f.maximumUnitCount = 1
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.includesApproximationPhrase = true
        return "\(f.string(from: TimeInterval(seconds)) ?? "") left"
    }

    static func relative(_ date: Date?) -> String {
        guard let date else { return "never" }
        return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
    }
}

/// Where a tile lives (phone, cloud, or both). Icons follow Google Photos: cloud-with-slash = not backed up,
/// spinning ring = uploading, red cloud = failed.
enum BackupBadge: Equatable, CaseIterable {
    case backedUp, phoneOnly, cloudOnly, waiting, uploading, failed, tooLarge, viewNeedsV2

    var symbol: String {
        switch self {
        case .backedUp: return "checkmark.icloud.fill"
        case .phoneOnly: return "icloud.slash.fill"
        case .cloudOnly: return "icloud.fill"
        case .waiting: return "clock.fill"
        case .uploading: return "arrow.triangle.2.circlepath"
        case .failed: return "exclamationmark.icloud.fill"
        case .tooLarge: return "exclamationmark.triangle.fill"
        case .viewNeedsV2: return "archivebox.fill"
        }
    }

    var label: String {
        switch self {
        case .backedUp: return "On \(Device.name) and in the cloud"
        case .phoneOnly: return "Only on this \(Device.name)"
        case .cloudOnly: return "Only in the cloud"
        case .waiting: return "Waiting to upload"
        case .uploading: return "Uploading now"
        case .failed: return "Backup failed"
        case .tooLarge: return "Too large to back up"
        case .viewNeedsV2: return "In the old 1.0 channel"
        }
    }

    /// One-line explanation for the legend.
    var explanation: String {
        switch self {
        case .backedUp: return "Safe: on this \(Device.name) and verified in \(StorageWords.current.yourLibrary)."
        case .phoneOnly: return "Not backed up. It isn't in your backup selection (Settings) or isn't queued yet."
        case .cloudOnly: return "Not on this \(Device.name) (deleted here or from another device). Opens from \(StorageWords.current.name)."
        case .waiting: return "Queued. It uploads on the next backup run."
        case .uploading: return "Being uploaded right now."
        case .failed: return "The upload didn't go through. Backup → Failed shows why; tap Retry."
        case .tooLarge: return "Larger than \(StorageWords.current.name) allows, so it stays on this \(Device.name) only."
        case .viewNeedsV2: return "Uploaded by the first 1.0 version (bot); it stays in the old channel."
        }
    }

    /// `tint` for use on the window background (white would vanish in light mode).
    var listTint: Color { self == .phoneOnly || self == .waiting ? .secondary : tint }

    var tint: Color {
        switch self {
        case .backedUp: return .green
        case .phoneOnly: return .white
        case .cloudOnly: return .cyan
        case .waiting: return .white
        // Uploads in progress use the accent (docs/DESIGN.md), not a second blue.
        case .uploading: return .accentColor
        case .failed: return .red
        case .tooLarge: return .orange
        case .viewNeedsV2: return .yellow
        }
    }
}

struct BadgeView: View {
    let badge: BackupBadge
    /// Tile side in points; the badge stays small (7–10 pt) and scales gently with the grid, like Google Photos.
    var tileSide: CGFloat? = nil

    private var pointSize: CGFloat {
        guard let side = tileSide else { return 11 }
        if side < 46 { return 5.5 }
        return min(10, max(6.5, side * 0.065))
    }

    var body: some View {
        icon
            .font(.system(size: pointSize, weight: .bold))
            .foregroundStyle(badge.tint)
            .padding(pointSize * (pointSize <= 6 ? 0.22 : 0.28))
            .background(.black.opacity(0.5), in: Circle())
            .accessibilityLabel(badge.label)
    }

    @ViewBuilder private var icon: some View {
        if badge == .uploading, #available(iOS 18.0, macOS 15.0, *) {
            Image(systemName: badge.symbol).symbolEffect(.rotate, options: .repeat(.continuous))
        } else {
            Image(systemName: badge.symbol)
        }
    }
}

/// What each tile icon means (Photos menu).
struct BadgeLegendView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(BackupBadge.allCases, id: \.self) { badge in
                HStack(alignment: .top, spacing: 14) {
                    BadgeView(badge: badge).scaleEffect(1.5).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(badge.label).font(.subheadline.weight(.semibold))
                        Text(badge.explanation).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            .navigationTitle("What the icons mean")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(DS.ColorToken.brandFill)
            }
        }
    }
}

#if os(iOS)
/// UIActivityViewController for sharing files.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)? = nil
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let onComplete {
            vc.completionWithItemsHandler = { _, _, _, _ in onComplete() }
        }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Presents `UIActivityViewController` directly from UIKit's topmost view controller so the iOS share sheet uses
/// its native spring slide-up instead of jumping inside a SwiftUI `.sheet` with competing `.presentationDetents`.
@MainActor
enum NativeSharePresenter {
    static func present(_ share: ShareItems) {
        guard !share.urls.isEmpty else { share.cleanup?(); return }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow),
              let root = window.rootViewController else {
            share.cleanup?()
            return
        }
        var presenter = root
        while let next = presenter.presentedViewController, !next.isBeingDismissed {
            presenter = next
        }
        let vc = UIActivityViewController(activityItems: share.urls, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in share.cleanup?() }
        if let pop = vc.popoverPresentationController {
            pop.sourceView = presenter.view
            pop.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY - 64, width: 1, height: 1)
            pop.permittedArrowDirections = [.down]
        }
        presenter.present(vc, animated: true)
    }
}
#endif

struct GalleryAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct ShareItems: Identifiable {
    let id = UUID()
    let urls: [URL]
    var cleanup: (() -> Void)? = nil
}

struct ErrorBanner: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Compact non-blocking banner shown at the top of the gallery while older channel pages finish restoring in the background.
struct RestoreLibraryBanner: View {
    @ObservedObject private var restore = RestoreActivity.shared

    var body: some View {
        if restore.isRestoring {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Restoring your library")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text("\(restore.found.formatted()) found")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(restore.found)))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Restoring your library, \(restore.found) files found")
        } else if restore.error != nil, AppEnvironment.shared.library.hasPendingRestore {
            HStack(spacing: 10) {
                Image(systemName: "arrow.clockwise.icloud")
                    .foregroundStyle(.orange)
                Text("Library restore paused")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Button("Resume") {
                    AppEnvironment.shared.library.resumeRestoreInBackground()
                }
                .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
