import SwiftUI
import LelvoCore
import UniformTypeIdentifiers

/// Native sheet to create a zero-knowledge encrypted share link (`lelvo.app/s/<id>#<key>`) on Google Drive.
/// Strictly uses Google Drive — never Telegram (Telegram API terms).
struct CreateShareLinkSheet: View {
    let entries: [GalleryEntry]
    let defaultTitle: String

    @ObservedObject private var service = ShareLinkService.shared
    @ObservedObject private var plus = PlusStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var expiry: ShareExpiry = .days7
    @State private var allowDownload = true
    @State private var createdLink: ActiveShareLink?
    @State private var showPaywall = false
    @State private var copied = false

    init(entries: [GalleryEntry], defaultTitle: String) {
        self.entries = entries
        self.defaultTitle = defaultTitle
        _title = State(initialValue: defaultTitle)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let link = createdLink {
                    createdSection(link)
                } else {
                    configSection
                }
            }
            .navigationTitle("Encrypted Share Link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(createdLink == nil ? "Cancel" : "Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showPaywall) {
                PlusPaywallView(context: .encryptedSharing)
            }
        }
    }

    @ViewBuilder
    private var configSection: some View {
        Section {
            TextField("Title", text: $title)
            Picker("Expires", selection: $expiry) {
                Text("24 hours").tag(ShareExpiry.hours24)
                Text("7 days").tag(ShareExpiry.days7)
                Text("30 days").tag(ShareExpiry.days30)
                Text("Never").tag(ShareExpiry.never)
            }
            Toggle("Allow downloads", isOn: $allowDownload)
        } header: {
            Text("Link options")
        } footer: {
            Text("Photos are encrypted on this \(Device.name) with a unique key that stays inside the link and never reaches any server. Stored in your Google Drive, never Telegram.")
        }

        if let err = service.errorMessage {
            Section {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }

        Section {
            if !plus.isPlus {
                Button {
                    showPaywall = true
                } label: {
                    HStack {
                        Label("Unlock with Lelvo Plus", systemImage: "sparkles")
                        Spacer()
                        PlusBadge()
                    }
                }
            } else if !GoogleSignIn.isSignedIn {
                Text("Sign in to Google Drive in Settings first. Encrypted share links use Google Drive, never Telegram.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    Task { await create() }
                } label: {
                    HStack {
                        if service.isWorking {
                            ProgressView()
                                .padding(.trailing, 4)
                            if let p = service.progress {
                                Text("Encrypting \(p.done) of \(p.total)…")
                            } else {
                                Text("Creating link…")
                            }
                        } else {
                            Label("Create encrypted link", systemImage: "lock.open.display")
                        }
                    }
                }
                .disabled(service.isWorking || entries.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func createdSection(_ link: ActiveShareLink) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Link ready", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
                Text(link.urlString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            .padding(.vertical, 4)

            if let url = URL(string: link.urlString) {
                SwiftUI.ShareLink(item: url) {
                    Label("Share link", systemImage: "square.and.arrow.up")
                }
            }
            Button {
                #if os(iOS)
                UIPasteboard.general.string = link.urlString
                #else
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.urlString, forType: .string)
                #endif
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy link", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
        } footer: {
            Text("You can revoke this link anytime in Settings → Share links.")
        }
    }

    private func create() async {
        var inputs: [ShareLinkService.ShareInput] = []
        for entry in entries {
            do {
                let url = try await GalleryActions.shareableFile(for: entry)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/jpeg"
                inputs.append(ShareLinkService.ShareInput(
                    id: entry.id,
                    name: url.lastPathComponent,
                    mime: mime,
                    width: entry.item?.pixelWidth ?? 0,
                    height: entry.item?.pixelHeight ?? 0,
                    data: data
                ))
            } catch {
                service.errorMessage = error.localizedDescription
                return
            }
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        createdLink = await service.createLink(
            title: cleanTitle.isEmpty ? "Shared photos" : cleanTitle,
            items: inputs,
            expiry: expiry,
            allowDownload: allowDownload
        )
    }
}
