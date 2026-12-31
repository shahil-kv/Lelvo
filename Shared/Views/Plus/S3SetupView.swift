import SwiftUI
import LelvoCore

/// Native Apple form for connecting an S3-compatible BYO cloud (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
struct S3SetupView: View {
    var embeddedInNavigation = false
    var onConnected: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var service = S3ConnectionService.shared

    @State private var preset: S3Preset = .cloudflareR2
    @State private var endpoint = ""
    @State private var region = "auto"
    @State private var bucket = ""
    @State private var prefix = "lelvo/"
    @State private var usePathStyle = true
    @State private var accessKeyId = ""
    @State private var secretAccessKey = ""
    @State private var showAdvanced = false
    @State private var showValidation = false
    @State private var confirmRemove = false
    @State private var pasteNote: String?

    private var endpointError: String? {
        guard showValidation else { return nil }
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter your endpoint URL" }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"), url.host != nil else {
            return "Enter a valid https:// or http:// URL"
        }
        return nil
    }

    private var bucketError: String? {
        guard showValidation else { return nil }
        return bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Enter your bucket name" : nil
    }

    private var regionError: String? {
        guard showValidation, preset != .cloudflareR2 else { return nil }
        return region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Enter a region" : nil
    }

    private var accessKeyError: String? {
        guard showValidation else { return nil }
        return accessKeyId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Enter your Access Key ID" : nil
    }

    private var secretKeyError: String? {
        guard showValidation else { return nil }
        return secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Enter your Secret Access Key" : nil
    }

    private var connectLabel: String {
        onConnected != nil ? "Connect to \(preset.title)" : "Save \(preset.title)"
    }

    private var hasNonHTTPSInput: Bool {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("http://")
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
                Picker("Cloud preset", selection: $preset) {
                    ForEach(S3Preset.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }
                .disabled(service.isTesting)
                .onChange(of: preset) { _, next in
                    Haptics.selection()
                    region = next.defaultRegion
                    usePathStyle = next.defaultUsePathStyle
                    invalidateVerification()
                }

                Button {
                    pasteFromClipboard()
                } label: {
                    Label("Paste keys from clipboard", systemImage: "doc.on.clipboard")
                        .foregroundStyle(DS.ColorToken.brand)
                }
                .disabled(service.isTesting)
            } header: {
                Text("Provider")
            } footer: {
                if let pasteNote {
                    Text(pasteNote)
                } else {
                    Text("Copy your endpoint or API keys from \(preset.title) and tap Paste to fill matching fields.")
                }
            }

            Section {
                validatedField(error: endpointError) {
                    TextField("Endpoint URL", text: $endpoint, prompt: Text(preset.endpointPlaceholder))
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                }
                validatedField(error: bucketError) {
                    TextField("Bucket name", text: $bucket)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                }
                if preset != .cloudflareR2 {
                    validatedField(error: regionError) {
                        TextField("Region", text: $region, prompt: Text(preset.defaultRegion))
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .disabled(service.isTesting)
                    }
                }
            } header: {
                Text("Bucket")
            } footer: {
                if hasNonHTTPSInput {
                    Text("Using plain HTTP. Files are still end-to-end encrypted on this \(Device.name), though HTTPS is recommended outside a local network.")
                } else {
                    Text("Every file is end-to-end encrypted on this \(Device.name) before upload. Your bucket only stores encrypted files.")
                }
            }

            Section {
                validatedField(error: accessKeyError) {
                    TextField("Access Key ID", text: $accessKeyId)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                }
                validatedField(error: secretKeyError) {
                    SecureField("Secret Access Key", text: $secretAccessKey)
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                }
            } header: {
                Text("Credentials")
            } footer: {
                Text("Stored only in this \(Device.name)'s Keychain. Never sent to Lelvo.")
            }

            Section {
                DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                    if preset == .cloudflareR2 {
                        TextField("Region", text: $region, prompt: Text(preset.defaultRegion))
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .disabled(service.isTesting)
                    }
                    TextField("Folder prefix", text: $prefix)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(service.isTesting)
                    Toggle("Use path-style URLs", isOn: $usePathStyle)
                        .disabled(service.isTesting)
                }
            }

            if let error = service.errorMessage {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.ColorToken.destructive)
                }
            }

            if service.savedConfig != nil && onConnected == nil {
                Section {
                    Button("Remove saved S3 configuration", role: .destructive) {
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
        .navigationTitle("Cloud Storage (S3)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .interactiveDismissDisabled(service.isTesting)
            .confirmationDialog(
                "Remove S3 configuration?",
                isPresented: $confirmRemove,
                titleVisibility: .visible
            ) {
                Button("Remove from this \(Device.name)", role: .destructive) {
                    service.clear()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your S3 credentials will be removed from this \(Device.name)'s Keychain. Files already in your bucket stay untouched.")
            }
            .onChange(of: endpoint) { _, _ in invalidateVerification() }
            .onChange(of: bucket) { _, _ in invalidateVerification() }
            .onChange(of: region) { _, _ in invalidateVerification() }
            .onChange(of: prefix) { _, _ in invalidateVerification() }
            .onChange(of: usePathStyle) { _, _ in invalidateVerification() }
            .onChange(of: accessKeyId) { _, _ in invalidateVerification() }
            .onChange(of: secretAccessKey) { _, _ in invalidateVerification() }
            .onAppear {
                service.statusMessage = nil
                service.errorMessage = nil
                loadExisting()
            }
    }

    private func pasteFromClipboard() {
        #if canImport(UIKit)
        let raw = UIPasteboard.general.string ?? ""
        #else
        let raw = NSPasteboard.general.string(forType: .string) ?? ""
        #endif
        let parsed = S3ClipboardParser.parse(raw)
        guard parsed.hasAnyField else {
            pasteNote = "Nothing S3-shaped found in your clipboard."
            Haptics.error()
            return
        }
        var filled: [String] = []
        if let p = parsed.preset { preset = p; region = p.defaultRegion; usePathStyle = p.defaultUsePathStyle }
        if let v = parsed.endpoint { endpoint = v; filled.append("endpoint") }
        if let v = parsed.bucket { bucket = v; filled.append("bucket") }
        if let v = parsed.region { region = v }
        if let v = parsed.accessKeyId { accessKeyId = v; filled.append("access key") }
        if let v = parsed.secretAccessKey { secretAccessKey = v; filled.append("secret key") }
        pasteNote = "Filled \(filled.joined(separator: ", "))."
        invalidateVerification()
        Haptics.success()
    }

    private var currentConfig: S3Config {
        S3Config(
            preset: preset,
            endpoint: endpoint,
            region: region,
            bucket: bucket,
            prefix: prefix,
            usePathStyle: usePathStyle
        )
    }

    private var currentCredentials: S3Credentials {
        S3Credentials(accessKeyId: accessKeyId, secretAccessKey: secretAccessKey)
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
            endpoint = cfg.endpoint
            region = cfg.region
            bucket = cfg.bucket
            prefix = cfg.prefix
            usePathStyle = cfg.usePathStyle
        }
        if let creds = service.loadCredentials() {
            accessKeyId = creds.accessKeyId
            secretAccessKey = creds.secretAccessKey
        }
    }
}
