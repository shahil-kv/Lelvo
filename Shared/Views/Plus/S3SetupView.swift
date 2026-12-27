import SwiftUI
import LelvoCore

/// Native Apple form for connecting an S3-compatible BYO cloud (Cloudflare R2, Backblaze B2, AWS S3, Wasabi, MinIO).
struct S3SetupView: View {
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
    @State private var verified = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Provider") {
                    Picker("Cloud preset", selection: $preset) {
                        ForEach(S3Preset.allCases) { p in
                            Text(p.title).tag(p)
                        }
                    }
                    .onChange(of: preset) { _, next in
                        region = next.defaultRegion
                        usePathStyle = next.defaultUsePathStyle
                        verified = false
                    }
                }

                Section {
                    TextField("Endpoint URL", text: $endpoint, prompt: Text(preset.endpointPlaceholder))
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                    TextField("Bucket name", text: $bucket)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("Region", text: $region, prompt: Text(preset.defaultRegion))
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("Folder prefix", text: $prefix)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    Toggle("Use path-style URLs", isOn: $usePathStyle)
                } header: {
                    Text("Bucket")
                } footer: {
                    Text("Every file is end-to-end encrypted on this \(Device.name) before upload. Your bucket only stores encrypted files.")
                }

                Section {
                    TextField("Access Key ID", text: $accessKeyId)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("Secret Access Key", text: $secretAccessKey)
                        .autocorrectionDisabled()
                } header: {
                    Text("Credentials")
                } footer: {
                    Text("Stored only in this \(Device.name)'s Keychain. Never sent to Lelvo.")
                }

                if let status = service.statusMessage {
                    Section {
                        Label(status, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(DS.ColorToken.verified)
                    }
                }
                if let error = service.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(DS.ColorToken.destructive)
                    }
                }

                Section {
                    Button {
                        let cfg = currentConfig
                        let creds = S3Credentials(accessKeyId: accessKeyId, secretAccessKey: secretAccessKey)
                        Task {
                            verified = await service.testConnection(config: cfg, credentials: creds)
                        }
                    } label: {
                        HStack {
                            Text(service.isTesting ? "Testing connection…" : "Test connection")
                            Spacer()
                            if service.isTesting { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(service.isTesting || !currentConfig.isValid || accessKeyId.isEmpty || secretAccessKey.isEmpty)

                    Button("Save S3 Storage") {
                        let cfg = currentConfig
                        let creds = S3Credentials(accessKeyId: accessKeyId, secretAccessKey: secretAccessKey)
                        service.save(config: cfg, credentials: creds)
                        dismiss()
                    }
                    .disabled(!verified || service.isTesting)
                }

                if service.savedConfig != nil {
                    Section {
                        Button("Remove saved S3 configuration", role: .destructive) {
                            service.clear()
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("S3-Compatible Cloud")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onChange(of: endpoint) { _, _ in verified = false }
            .onChange(of: bucket) { _, _ in verified = false }
            .onChange(of: region) { _, _ in verified = false }
            .onChange(of: prefix) { _, _ in verified = false }
            .onChange(of: usePathStyle) { _, _ in verified = false }
            .onChange(of: accessKeyId) { _, _ in verified = false }
            .onChange(of: secretAccessKey) { _, _ in verified = false }
            .onAppear {
                service.statusMessage = nil
                service.errorMessage = nil
                loadExisting()
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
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
