import SwiftUI
import LelvoCore

/// "Free in Google Drive": the space left in the cloud the library lives in (phase-3-drive.md, flow step 5). Shown only
/// for storage that has a quota (Telegram has none). Asked once when the row appears, off the main actor.
struct CloudSpaceRow: View {
    @State private var free: Int64?
    @State private var failed = false

    var body: some View {
        if !AppEnvironment.shared.usesTelegram {
            LabeledContent {
                if let free {
                    // Google Drive reports quotas in binary GiB/TiB (e.g. 15 GiB, 5 TiB); format with `.binary` to match Drive's UI.
                    let text = ByteCountFormatter.string(fromByteCount: free, countStyle: .binary)
                    if free < 1 << 30 {
                        StatusPill(text: "\(text) left", symbol: "exclamationmark.triangle.fill", tint: DS.ColorToken.attention)
                    } else {
                        Text(text)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } else if failed {
                    Text("Unknown").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            } label: {
                Label("Free in \(StorageWords.current.name)", systemImage: "externaldrive.fill.badge.icloud")
            }
            .accessibilityElement(children: .combine)
            .task {
                guard let storage = AppEnvironment.shared.storage else { failed = true; return }
                do {
                    let summary = try await storage.account()
                    if let bytes = summary.freeBytes { free = bytes } else { failed = true }
                } catch {
                    failed = true
                }
            }
        }
    }
}
