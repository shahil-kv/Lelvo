import ImageIO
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
    @State private var isPreparing = false

    init(entries: [GalleryEntry], defaultTitle: String) {
        // Defense-in-depth: Locked Folder items are never shareable via public links.
        let safeEntries = entries.filter { !LockedFolderStore.shared.hidesFromTimeline($0) }
        self.entries = safeEntries
        self.defaultTitle = defaultTitle
        _title = State(initialValue: defaultTitle)
    }

    private var busy: Bool { isPreparing || service.isWorking }

    var body: some View {
        NavigationStack {
            Form {
                if let link = createdLink {
                    createdSection(link)
                } else {
                    configSection
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Encrypted Share Link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(createdLink == nil ? "Cancel" : "Done") { dismiss() }
                        .disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .onAppear { service.clearError() }
            .sheet(isPresented: $showPaywall) {
                PlusPaywallView(context: .encryptedSharing)
            }
            #if os(iOS)
            .sensoryFeedback(.success, trigger: createdLink?.id)
            .sensoryFeedback(.selection, trigger: copied)
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 340)
        #endif
    }

    @ViewBuilder
    private var configSection: some View {
        Section {
            TextField("Title", text: $title)
                .disabled(busy)
            Picker("Expires", selection: $expiry) {
                Text("24 hours").tag(ShareExpiry.hours24)
                Text("7 days").tag(ShareExpiry.days7)
                Text("30 days").tag(ShareExpiry.days30)
                Text("Never").tag(ShareExpiry.never)
            }
            .disabled(busy)
            Toggle("Allow downloads", isOn: $allowDownload)
                .disabled(busy)
        } header: {
            Text("Link options · \(entries.count) \(entries.count == 1 ? "item" : "items")")
        } footer: {
            Text("Photos are encrypted on this \(Device.name) with a unique key that stays inside the link and never reaches any server. Stored in your Google Drive, never Telegram.")
        }

        if let err = service.errorMessage {
            Section {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(DS.ColorToken.destructive)
            }
        }

        Section {
            if !plus.isPlus {
                Button {
                    showPaywall = true
                } label: {
                    HStack {
                        Label("Unlock with Lelvo Plus", systemImage: "sparkles")
                            .foregroundStyle(DS.ColorToken.brand)
                        Spacer()
                        PlusBadge()
                    }
                }
                .buttonStyle(.plain)
            } else if !GoogleSignIn.isSignedIn {
                Text("Sign in to Google Drive in Settings first. Encrypted share links use Google Drive, never Telegram.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    Task { await create() }
                } label: {
                    HStack {
                        if busy {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.trailing, 4)
                            if let p = service.progress {
                                Text("Encrypting \(p.done) of \(p.total)…")
                            } else {
                                Text("Preparing…")
                            }
                        } else {
                            Label("Create encrypted link", systemImage: "lock.open.display")
                        }
                    }
                }
                .disabled(busy || entries.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func createdSection(_ link: ActiveShareLink) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Link ready", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(DS.ColorToken.verified)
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
        guard !busy else { return }
        service.clearError()
        isPreparing = true
        defer { isPreparing = false }

        var inputs: [ShareLinkService.ShareInput] = []
        inputs.reserveCapacity(entries.count)
        for entry in entries {
            do {
                let url = try await GalleryActions.shareableFile(for: entry)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                if fileSize > ShareLink.maxItemBytes {
                    service.errorMessage = "Files over 100 MB can't be shared by encrypted link yet. Share the file directly instead."
                    return
                }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                    ?? (entry.isVideo ? "video/mp4" : "image/jpeg")
                let needsWebPreview = !entry.isVideo && !ShareLink.isWebDisplayableImage(mime: mime)
                let (data, previewData) = try await Task.detached(priority: .userInitiated) { () -> (Data, Data?) in
                    let raw = try Data(contentsOf: url)
                    let preview = needsWebPreview ? Self.makeJPEGPreview(from: url) : nil
                    return (raw, preview)
                }.value
                inputs.append(ShareLinkService.ShareInput(
                    id: entry.id,
                    name: url.lastPathComponent,
                    mime: mime,
                    width: entry.item?.pixelWidth ?? 0,
                    height: entry.item?.pixelHeight ?? 0,
                    data: data,
                    previewData: previewData
                ))
            } catch {
                service.errorMessage = (error as? LocalizedError)?.errorDescription ?? "Couldn't read the photo to share."
                return
            }
        }
        isPreparing = false
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        createdLink = await service.createLink(
            title: cleanTitle.isEmpty ? "Shared photos" : cleanTitle,
            items: inputs,
            expiry: expiry,
            allowDownload: allowDownload
        )
    }

    /// Generates an orientation-correct JPEG preview (up to 2048px) for HEIC/HEIF/RAW/TIFF photos so Chrome,
    /// Firefox, and Windows/Android browsers render the photo inline while Download keeps the original file.
    private nonisolated static func makeJPEGPreview(from sourceURL: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.88]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
