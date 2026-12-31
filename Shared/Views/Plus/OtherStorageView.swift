import SwiftUI
import LelvoCore

/// Clean 2-option picker pushed from "Other cloud or server" inside the storage chooser sheet:
/// 1. Cloud Object Storage (S3) — Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, MinIO
/// 2. Personal Server or NAS (WebDAV) — Nextcloud, Synology NAS, Hetzner Storage Box, or any server URL / IP
struct OtherStoragePickerView: View {
    let onConnected: (StorageKind) -> Void

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    S3SetupView(embeddedInNavigation: true) {
                        onConnected(.s3)
                    }
                } label: {
                    optionRow(
                        kind: .s3,
                        title: "Cloud Storage (S3)",
                        subtitle: "Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, or MinIO"
                    )
                }

                NavigationLink {
                    WebDAVSetupView(embeddedInNavigation: true) {
                        onConnected(.webdav)
                    }
                } label: {
                    optionRow(
                        kind: .webdav,
                        title: "Personal Server or NAS (WebDAV)",
                        subtitle: "Nextcloud, Synology NAS, Hetzner Storage Box, or your own server IP"
                    )
                }
            } header: {
                Text("Choose server type")
            } footer: {
                Text("Every photo and video is end-to-end encrypted on this \(Device.name) before upload. Your server only stores encrypted files.")
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Other Cloud or Server")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func optionRow(kind: StorageKind, title: String, subtitle: String) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            StorageProviderIcon(kind: kind, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Native Apple form for connecting a personal server or NAS over standard WebDAV (RFC 4918).
struct WebDAVSetupView: View {
    var embeddedInNavigation = false
    var onConnected: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = WebDAVConnectionService.shared

    @State private var preset: WebDAVPreset = .nextcloud
    @State private var serverURL = ""
    @State private var folder = "Lelvo"
    @State private var username = ""
    @State private var password = ""
    @State private var showValidation = false
    @State private var confirmRemove = false

    private var serverURLError: String? {
        guard showValidation else { return nil }
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter your server URL or IP" }
        guard currentConfig.isValid else { return "Enter a valid https:// or http:// server address" }
        return nil
    }

    private var usernameError: String? {
        guard showValidation else { return nil }
        return username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Enter your username" : nil
    }

    private var passwordError: String? {
        guard showValidation else { return nil }
        return password.isEmpty ? "Enter your password or app password" : nil
    }

    private var connectLabel: String {
        let target = preset == .custom ? "Server" : preset.title
        return onConnected != nil ? "Connect to \(target)" : "Save \(target)"
    }

    private var currentConfig: WebDAVConfig {
        WebDAVConfig(preset: preset, serverURL: serverURL, folder: folder)
    }

    private var currentCredentials: WebDAVCredentials {
        WebDAVCredentials(username: username, password: password)
    }

    var body: some View {
        Group {
            if embeddedInNavigation {
                formContent
            } else {
                NavigationStack {
                    formContent
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { dismiss() }
                                    .disabled(service.isTesting)
                            }
                        }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
    }

    private var formContent: some View {
        Form {
            Section {
                Picker("Server type", selection: $preset) {
                    ForEach(WebDAVPreset.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }
                .disabled(service.isTesting)
                .onChange(of: preset) { _, _ in
                    Haptics.selection()
                    invalidateVerification()
                }
            } header: {
                Text("Server")
            } footer: {
                Text(preset.hint)
            }

            Section {
                validatedField(error: serverURLError) {
                    TextField("Server URL or IP", text: $serverURL, prompt: Text(preset.urlPlaceholder))
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                }
                TextField("Library folder", text: $folder, prompt: Text("Lelvo"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .disabled(service.isTesting)
            } header: {
                Text("Address")
            } footer: {
                if currentConfig.isPlainHTTP {
                    Text("Using plain HTTP (fine for a local home network or Tailscale). Photos are still end-to-end encrypted on this \(Device.name).")
                } else {
                    Text("Use https:// for internet servers, or http://192.168.x.x:port for a local NAS.")
                }
            }

            Section {
                validatedField(error: usernameError) {
                    TextField("Username", text: $username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                }
                validatedField(error: passwordError) {
                    SecureField("Password or App Password", text: $password)
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                }
            } header: {
                Text("Login")
            } footer: {
                Text("Stored only in this \(Device.name)'s Keychain. Never sent to Lelvo.")
            }

            if let error = service.errorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.ColorToken.destructive)
                }
            }

            if service.savedConfig != nil && onConnected == nil {
                Section {
                    Button("Remove saved server", role: .destructive) {
                        confirmRemove = true
                    }
                    .disabled(service.isTesting)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .scrollDismissesKeyboard(.interactively)
        .animation(Motion.tap, value: showValidation)
        .safeAreaInset(edge: .bottom) {
            connectFooter
        }
        .navigationTitle("Personal Server (WebDAV)")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .interactiveDismissDisabled(service.isTesting)
        .confirmationDialog(
            "Remove server configuration?",
            isPresented: $confirmRemove,
            titleVisibility: .visible
        ) {
            Button("Remove from this \(Device.name)", role: .destructive) {
                service.clear()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your server login will be removed from this \(Device.name)'s Keychain. Files already on your server stay untouched.")
        }
        .onChange(of: serverURL) { _, _ in invalidateVerification() }
        .onChange(of: folder) { _, _ in invalidateVerification() }
        .onChange(of: username) { _, _ in invalidateVerification() }
        .onChange(of: password) { _, _ in invalidateVerification() }
        .onAppear {
            service.statusMessage = nil
            service.errorMessage = nil
            loadExisting()
        }
    }

    private func validatedField<Content: View>(error: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                content()
                if error != nil {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(DS.ColorToken.destructive)
                        .accessibilityHidden(true)
                }
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(DS.ColorToken.destructive)
            }
        }
    }

    private var connectFooter: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                connectAndContinue()
            } label: {
                HStack(spacing: 8) {
                    if service.isTesting {
                        ProgressView().controlSize(.small).tint(.white)
                    }
                    Text(service.isTesting ? "Connecting…" : connectLabel)
                }
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
                .background(
                    Capsule()
                        .fill(service.isTesting ? DS.ColorToken.brandFill.opacity(0.65) : DS.ColorToken.brandFill)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(service.isTesting)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
        }
        #if os(iOS)
        .background(Color(.systemGroupedBackground))
        #else
        .background(.bar)
        #endif
    }

    private func connectAndContinue() {
        let cfg = currentConfig
        let creds = currentCredentials
        guard cfg.isValid && creds.isValid else {
            withAnimation(Motion.tap) { showValidation = true }
            Haptics.error()
            return
        }
        showValidation = false
        Task {
            let ok = await service.testConnection(config: cfg, credentials: creds)
            if ok {
                service.save(config: cfg, credentials: creds)
                Haptics.success()
                if let onConnected {
                    onConnected()
                } else {
                    dismiss()
                }
            } else {
                Haptics.error()
            }
        }
    }

    private func invalidateVerification() {
        service.statusMessage = nil
        service.errorMessage = nil
    }

    private func loadExisting() {
        if let cfg = service.savedConfig {
            preset = cfg.preset
            serverURL = cfg.serverURL
            folder = cfg.folder
        }
        if let creds = service.loadCredentials() {
            username = creds.username
            password = creds.password
        }
    }
}
