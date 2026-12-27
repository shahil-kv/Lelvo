import SwiftUI
import LelvoCore

/// Native Apple screen for managing active zero-knowledge encrypted share links (Step 7, Plus).
/// Revoking deletes the encrypted manifest and shared blobs from the user's Google Drive immediately.
struct ShareLinksView: View {
    @ObservedObject private var service = ShareLinkService.shared
    @ObservedObject private var plus = PlusStore.shared
    @State private var linkToRevoke: ActiveShareLink?
    @State private var copiedLinkId: String?
    @State private var showPaywall = false

    var body: some View {
        Form {
            if !plus.isPlus {
                Section {
                    Button { showPaywall = true } label: {
                        HStack(spacing: DS.Spacing.sm) {
                            Image(systemName: "link.badge.plus")
                                .foregroundStyle(DS.ColorToken.brand)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Encrypted share links").font(.subheadline.weight(.semibold))
                                Text(service.activeLinks.isEmpty
                                     ? "Share original-quality albums with Lelvo Plus."
                                     : "Renew Lelvo Plus to create new links. You can still revoke existing links anytime.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            PlusBadge()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if service.activeLinks.isEmpty {
                Section {
                    VStack(spacing: DS.Spacing.xs) {
                        Image(systemName: "lock.open.display")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No active share links")
                            .font(.subheadline.weight(.semibold))
                        Text("Open a photo and choose Create Encrypted Link to share privately through your Google Drive.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DS.Spacing.md)
                }
            } else {
                Section {
                    ForEach(service.activeLinks) { link in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(link.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text(link.isExpired ? "Expired" : "\(link.itemCount) \(link.itemCount == 1 ? "item" : "items")")
                                    .font(.caption)
                                    .foregroundStyle(link.isExpired ? DS.ColorToken.attention : .secondary)
                            }
                            Text(subtitle(for: link))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Button {
                                    copy(link)
                                } label: {
                                    Label(copiedLinkId == link.id ? "Copied" : "Copy",
                                          systemImage: copiedLinkId == link.id ? "checkmark" : "doc.on.doc")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                if let url = URL(string: link.urlString) {
                                    SwiftUI.ShareLink(item: url) {
                                        Label("Share", systemImage: "square.and.arrow.up")
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }

                                Button(role: .destructive) {
                                    linkToRevoke = link
                                } label: {
                                    Label("Revoke", systemImage: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(service.isWorking)
                            }
                            .padding(.top, 2)
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("Active links")
                }
            }

            if let error = service.errorMessage {
                Section {
                    Text(error).font(.footnote).foregroundStyle(DS.ColorToken.destructive)
                }
            }

            Section {
                Text("Encrypted share links are stored in your Google Drive, never Telegram. Each link keeps its decryption key in the link itself, so neither Google nor Lelvo can view your photos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Share Links")
        .onAppear { service.clearError() }
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: copiedLinkId)
        #endif
        .sheet(isPresented: $showPaywall) { PlusPaywallView(context: .encryptedSharing) }
        .confirmationDialog(
            "Revoke share link?",
            isPresented: Binding(get: { linkToRevoke != nil }, set: { if !$0 { linkToRevoke = nil } }),
            titleVisibility: .visible
        ) {
            Button("Revoke & delete shared files", role: .destructive) {
                if let link = linkToRevoke {
                    Task { await service.revoke(link) }
                }
                linkToRevoke = nil
            }
            Button("Cancel", role: .cancel) { linkToRevoke = nil }
        } message: {
            Text("The encrypted copies created for this link will be deleted from Google Drive. Your original library photos stay untouched.")
        }
    }

    private func subtitle(for link: ActiveShareLink) -> String {
        let download = link.allowDownload ? "Downloads on" : "View only"
        if link.isExpired {
            return "Expired · Revoke to delete encrypted copies from Drive"
        }
        if let expires = link.expiresAt {
            return "Expires \(expires.formatted(date: .abbreviated, time: .shortened)) · \(download)"
        }
        return "No expiry · \(download)"
    }

    private func copy(_ link: ActiveShareLink) {
        #if os(iOS)
        UIPasteboard.general.string = link.urlString
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.urlString, forType: .string)
        #endif
        copiedLinkId = link.id
    }
}
