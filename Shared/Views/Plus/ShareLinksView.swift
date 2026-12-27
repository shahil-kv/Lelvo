import SwiftUI
import LelvoCore

/// Native Apple screen for managing active zero-knowledge encrypted share links (Step 7, Plus).
/// Revoking deletes the encrypted manifest and shared blobs from the user's Google Drive immediately.
struct ShareLinksView: View {
    @ObservedObject private var service = ShareLinkService.shared
    @ObservedObject private var plus = PlusStore.shared
    @State private var linkToRevoke: ActiveShareLink?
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
                                Text("Share original-quality albums with Lelvo Plus.")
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
                        Text("Select photos in your library to create a zero-knowledge link stored on your Google Drive.")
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
                                Text(link.title).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(link.isExpired ? "Expired" : "\(link.itemCount) \(link.itemCount == 1 ? "photo" : "photos")")
                                    .font(.caption)
                                    .foregroundStyle(link.isExpired ? DS.ColorToken.attention : .secondary)
                            }
                            if let expires = link.expiresAt {
                                Text("Expires \(expires.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("No expiry · \(link.allowDownload ? "Downloads on" : "View only")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 12) {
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
                Text("Encrypted share links live in your own Google Drive folder — never Telegram. Each link uses its own 256-bit key in the URL fragment, so neither Google nor Lelvo can open your photos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Share Links")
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
}
