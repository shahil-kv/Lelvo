import SwiftUI
import LelvoCore

/// Native Apple UI for 3-tier encrypted Collaborative / Partner Albums (Google Drive / S3 only).
struct SharedAlbumsView: View {
    @ObservedObject private var service = SharedAlbumService.shared
    @ObservedObject private var plus = PlusStore.shared

    @State private var showCreateAlert = false
    @State private var newAlbumTitle = ""
    @State private var invitingAlbum: CollaborativeAlbum?
    @State private var partnerName = ""
    @State private var partnerKey = ""
    @State private var copiedKey = false
    @State private var showPaywall = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your partner public key (X25519)")
                        .font(.subheadline.weight(.medium))
                    Text(service.myPartnerPublicKeyBase64)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Button {
                        #if os(iOS)
                        UIPasteboard.general.string = service.myPartnerPublicKeyBase64
                        #else
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(service.myPartnerPublicKeyBase64, forType: .string)
                        #endif
                        copiedKey = true
                    } label: {
                        Label(copiedKey ? "Copied" : "Copy partner key", systemImage: copiedKey ? "checkmark" : "doc.on.doc")
                            .font(.subheadline)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Partner identity")
            } footer: {
                Text("Share your public key with a family member or partner so they can encrypt a shared album key exclusively for you. Your private key never leaves this device's Keychain.")
            }

            if let err = service.errorMessage {
                Section {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section("Collaborative albums") {
                if service.albums.isEmpty {
                    Text("No collaborative albums yet. Each shared album uses its own 256-bit key isolated from your main library.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(service.albums) { album in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(album.title)
                                    .font(.headline)
                                Spacer()
                                Text("\(album.partnerInvites.count) \(album.partnerInvites.count == 1 ? "partner" : "partners")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 12) {
                                Button("Invite partner", systemImage: "person.badge.plus") {
                                    partnerName = ""
                                    partnerKey = ""
                                    invitingAlbum = album
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                                Spacer()
                                Button("Delete", role: .destructive) {
                                    service.deleteAlbum(albumId: album.id)
                                }
                                .font(.caption)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle("Shared Albums")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if !plus.isPlus {
                        showPaywall = true
                    } else {
                        newAlbumTitle = ""
                        showCreateAlert = true
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New collaborative album")
            }
        }
        .alert("New collaborative album", isPresented: $showCreateAlert) {
            TextField("Album title", text: $newAlbumTitle)
            Button("Create") { _ = service.createAlbum(title: newAlbumTitle) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $invitingAlbum) { album in
            NavigationStack {
                Form {
                    Section("Partner details") {
                        TextField("Name (e.g. Alex)", text: $partnerName)
                        TextField("Partner X25519 public key (Base64)", text: $partnerKey)
                            .font(.caption.monospaced())
                    }
                    Section {
                        Button("Encrypt & invite partner") {
                            if service.invitePartner(
                                albumId: album.id,
                                partnerLabel: partnerName,
                                partnerPublicKeyBase64: partnerKey
                            ) != nil {
                                invitingAlbum = nil
                            }
                        }
                        .disabled(partnerKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .navigationTitle("Invite to \(album.title)")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { invitingAlbum = nil }
                    }
                }
            }
        }
        .sheet(isPresented: $showPaywall) {
            PlusPaywallView(context: .encryptedSharing)
        }
    }
}
